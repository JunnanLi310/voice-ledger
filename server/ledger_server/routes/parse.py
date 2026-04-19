"""POST /parse — 真实 LLM 驱动的语音记账解析。M5a：返回 entries 数组。

Debug 模式（M5d 调试用）：
- `POST /parse/debug` 同 body，返回 LLM 原始 JSON 不执行任何入库动作,便于排查 LLM 输出。
"""
import asyncio
import json
import logging
import os
import re
import sqlite3
import threading
import time
import uuid
from typing import Callable

logger = logging.getLogger("ledger_server")

# M10 防线: 用户原文看起来是 trade(买/卖 + 黄金/克/盎司/股/股票/ETF)
# 但 LLM 没输出 trades[] → 把生成的 entries 升 pending_review。
# 本地 8-bit 模型不可靠;光靠 prompt 不够,服务端兜底。
_TRADE_PATTERN = re.compile(
    # "买了 5 克 / 卖 3 克 / 买入 100 股" — 动词 + 任意非数字字符 + 数字 + 单位
    r"(?:买|卖|加仓|减仓|抛)[^0-9]{0,5}\d+(?:\.\d+)?\s*(?:克|盎司|股|手|份)"
    r"|(?:买|卖|加仓|减仓|抛)[^,。\s]{0,5}?(?:黄金|金|银|铂金|股票|基金|ETF|腾讯|茅台|苹果|纳指|沪深|AAPL|AU9999)"
)


def _looks_like_unrecognized_trade(raw_text: str | None) -> bool:
    if not raw_text:
        return False
    return bool(_TRADE_PATTERN.search(raw_text))


# 幂等缓存。key → (timestamp, ParsedBatch)。SSE 流中断客户端降级重试时防重复入库。
# 每个 key 一把锁串行化 check-run-store, 否则 SSE worker + fallback /parse 可能
# 同时命中空缓存并行跑 LLM → 重复 entry。锁不做 GC — 每个 UUID 用一次后 orphan,
# 单用户场景 lock dict 在 server 生命期内最多几千项,~KB 级,接受。
_IDEMPOTENCY_TTL = 300
_idempotency_cache: dict = {}
_idempotency_locks: dict[str, threading.Lock] = {}
_idempotency_locks_mutex = threading.Lock()


def _lock_for_key(key: str) -> threading.Lock:
    with _idempotency_locks_mutex:
        lock = _idempotency_locks.get(key)
        if lock is None:
            lock = threading.Lock()
            _idempotency_locks[key] = lock
        return lock


def _get_idempotent(key: str | None):
    if not key:
        return None
    now = int(time.time())
    expired = [k for k, (ts, _) in _idempotency_cache.items() if ts < now - _IDEMPOTENCY_TTL]
    for k in expired:
        _idempotency_cache.pop(k, None)
    entry = _idempotency_cache.get(key)
    if entry and entry[0] >= now - _IDEMPOTENCY_TTL:
        return entry[1]
    return None


def _store_idempotent(key: str | None, batch) -> None:
    if key:
        _idempotency_cache[key] = (int(time.time()), batch)

import anyio
from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import StreamingResponse

from ..auth import require_auth
from ..config import get_settings
from ..db import get_conn
from ..llm.service import LLMService, LLMServiceError
from ..models import (
    ParseIn, ParseOut, ParsedBatch, TradeIn, TradeResult,
    TRADE_PENDING_SUGGESTED_CATEGORY,
)
from ..validators import validate_parsed_entry
from ..llm.tools import ToolContext, ToolRegistry

router = APIRouter(dependencies=[Depends(require_auth)])


@router.post("/parse/debug")
def parse_debug(
    payload: ParseIn,
    request: Request,
    conn: sqlite3.Connection = Depends(get_conn),
):
    """M5d debug：把输入扔给 LLM,返回原始输出 + prompt,不执行任何入库动作。
    用于诊断 LLM 是否识别 symbol/market/quantity/price 等字段。
    """
    acc_rows = conn.execute(
        "SELECT name, type, currency FROM accounts WHERE is_archived = 0"
    ).fetchall()
    cat_rows = conn.execute(
        "SELECT name, kind, description FROM categories WHERE is_archived = 0"
    ).fetchall()
    holdings_rows = conn.execute(
        "SELECT h.symbol, h.quantity, h.avg_cost, h.currency, a.name AS account_name"
        " FROM holdings h JOIN accounts a ON a.id = h.account_id"
    ).fetchall()

    llm_service: LLMService = request.app.state.llm_service
    now_iso = time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(payload.now_ts))
    try:
        result = llm_service.parse(
            text=payload.text,
            now_iso=now_iso, tz=payload.tz,
            accounts=[(r["name"], r["type"], r["currency"]) for r in acc_rows],
            expense_categories=[(r["name"], r["description"]) for r in cat_rows if r["kind"] == "expense"],
            income_categories=[(r["name"], r["description"]) for r in cat_rows if r["kind"] == "income"],
            holdings=[(r["account_name"], r["symbol"], r["quantity"], r["avg_cost"], r["currency"]) for r in holdings_rows],
            tool_context=ToolContext(conn=conn),
            tool_registry=ToolRegistry(),
        )
        return {
            "text": payload.text,
            "parsed": result.parsed,
            "meta": result.meta,
        }
    except LLMServiceError as e:
        return {"text": payload.text, "error": str(e)}


def _parse_core(
    conn: sqlite3.Connection,
    payload: ParseIn,
    request: Request,
    *,
    event_sink: Callable[[dict], None] | None = None,
) -> ParsedBatch:
    """幂等壳:按 idempotency_key 串行化"查缓存 → 跑 LLM → 写缓存",防 SSE+fallback
    同时命中空缓存并行跑两遍。无 key 时直接走 inner。"""
    key = payload.idempotency_key
    if not key:
        return _parse_core_inner(conn, payload, request, event_sink=event_sink)
    lock = _lock_for_key(key)
    with lock:
        cached = _get_idempotent(key)
        if cached is not None:
            return cached
        return _parse_core_inner(conn, payload, request, event_sink=event_sink)


def _parse_core_inner(
    conn: sqlite3.Connection,
    payload: ParseIn,
    request: Request,
    *,
    event_sink: Callable[[dict], None] | None = None,
) -> ParsedBatch:
    """校验参数 → 调 LLMService → 写 entries/trades → 返回 ParsedBatch。
    两端点 (/parse 和 /parse/stream) 共用,差别只在是否 plumb event_sink。"""
    # 1. 从 DB 拉 accounts / categories
    acc_rows = conn.execute(
        "SELECT id, name, type, currency FROM accounts WHERE is_archived = 0"
    ).fetchall()
    accounts_by_name = {r["name"]: dict(r) for r in acc_rows}
    accounts_for_prompt = [(r["name"], r["type"], r["currency"]) for r in acc_rows]

    if not accounts_by_name:
        raise HTTPException(
            status_code=409,
            detail="no accounts configured; create an account before calling /parse",
        )

    cat_rows = conn.execute(
        "SELECT id, name, kind, description FROM categories WHERE is_archived = 0"
    ).fetchall()
    expense_cats_by_name = {r["name"]: dict(r) for r in cat_rows if r["kind"] == "expense"}
    income_cats_by_name = {r["name"]: dict(r) for r in cat_rows if r["kind"] == "income"}
    # M5c: prompt 带 description
    expense_list = [(r["name"], r["description"]) for r in cat_rows if r["kind"] == "expense"]
    income_list = [(r["name"], r["description"]) for r in cat_rows if r["kind"] == "income"]

    # M5d: 把当前持仓注入到 prompt 作为"记忆"
    holdings_rows = conn.execute(
        "SELECT h.account_id, h.symbol, h.quantity, h.avg_cost, h.currency, a.name AS account_name"
        " FROM holdings h JOIN accounts a ON a.id = h.account_id"
    ).fetchall()
    holdings_for_prompt = [
        (r["account_name"], r["symbol"], r["quantity"], r["avg_cost"], r["currency"])
        for r in holdings_rows
    ]

    # 2. 调 LLMService
    llm_service: LLMService = request.app.state.llm_service
    now_iso = time.strftime(
        "%Y-%m-%dT%H:%M:%S",
        time.localtime(payload.now_ts),
    )

    now_created = int(time.time())
    fallback_account_id = next(iter(accounts_by_name.values()), {}).get("id")

    llm_meta: dict = {}
    try:
        # M5e: 启用 tool loop。LLM 可以调 search_stock/get_price/list_holdings。
        result = llm_service.parse(
            text=payload.text,
            now_iso=now_iso,
            tz=payload.tz,
            accounts=accounts_for_prompt,
            expense_categories=expense_list,
            income_categories=income_list,
            holdings=holdings_for_prompt,
            tool_context=ToolContext(conn=conn),
            tool_registry=ToolRegistry(),
            event_sink=event_sink,
        )
        llm_meta = result.meta
    except LLMServiceError as e:
        # LLM 整体失败 → 插一条 status=failed 兜底 entry
        batch = ParsedBatch(entries=[_insert_failed_entry(
            conn, raw_text=payload.text,
            now_ts=payload.now_ts, created_at=now_created,
            fallback_account_id=fallback_account_id,
            error=str(e),
        )])
        _store_idempotent(payload.idempotency_key, batch)
        return batch

    # 3. 从 LLM 输出里拿 entries 和 trades 数组
    entries_raw = result.parsed.get("entries") if isinstance(result.parsed, dict) else None
    trades_raw_probe = result.parsed.get("trades") if isinstance(result.parsed, dict) else None
    has_entries = isinstance(entries_raw, list) and len(entries_raw) > 0
    has_trades = isinstance(trades_raw_probe, list) and len(trades_raw_probe) > 0

    # 只有两边都空/坏,才视为解析失败
    if not has_entries and not has_trades:
        batch = ParsedBatch(entries=[_insert_failed_entry(
            conn, raw_text=payload.text,
            now_ts=payload.now_ts, created_at=now_created,
            fallback_account_id=fallback_account_id,
            error="LLM returned empty or malformed output",
        )])
        _store_idempotent(payload.idempotency_key, batch)
        return batch

    if not isinstance(entries_raw, list):
        entries_raw = []

    # 防线: raw_text 像 trade 但 LLM 没出 trades[] → 该笔 entry 强制 pending_review
    force_pending = (not has_trades) and _looks_like_unrecognized_trade(payload.text)

    out_entries: list[ParseOut] = []
    for idx, raw_entry in enumerate(entries_raw):
        if force_pending and isinstance(raw_entry, dict):
            raw_entry = {**raw_entry, "_force_pending_trade": True}
        parsed = _validate_and_insert_one(
            conn,
            raw_entry=raw_entry,
            raw_text=payload.text,
            payload_now_ts=payload.now_ts,
            created_at=now_created,
            accounts_by_name=accounts_by_name,
            expense_cats_by_name=expense_cats_by_name,
            income_cats_by_name=income_cats_by_name,
            fallback_account_id=fallback_account_id,
            llm_meta={**llm_meta, "entry_index": idx, "entry_count": len(entries_raw)},
        )
        out_entries.append(parsed)

    trades_raw = result.parsed.get("trades") if isinstance(result.parsed, dict) else None
    out_trades: list[TradeResult] = []
    if isinstance(trades_raw, list):
        for raw_trade in trades_raw:
            tr = _execute_trade(
                conn,
                raw_trade=raw_trade,
                accounts_by_name=accounts_by_name,
                default_now_ts=payload.now_ts,
                raw_text=payload.text,
                created_at=now_created,
                fallback_account_id=fallback_account_id,
                llm_meta=llm_meta,
            )
            if isinstance(tr, ParseOut):
                # account 缺失或 LLM 指错 → pending_review entry;塞进 entries 数组让审批页看到
                out_entries.append(tr)
            elif tr is not None:
                out_trades.append(tr)

    batch = ParsedBatch(entries=out_entries, trades=out_trades)
    _store_idempotent(payload.idempotency_key, batch)
    return batch


@router.post("/parse", response_model=ParsedBatch)
def parse_endpoint(
    payload: ParseIn,
    request: Request,
    conn: sqlite3.Connection = Depends(get_conn),
) -> ParsedBatch:
    return _parse_core(conn, payload, request, event_sink=None)


# ---------------------------------------------------------------------------
# POST /parse/stream — SSE 版，流式推送 tool loop 进度事件
# ---------------------------------------------------------------------------

_DONE_SENTINEL = object()

# LEDGER_SSE_LOG=1 启用后会把 /parse/stream 的每个 SSE 事件打到 stdout,
# 方便真机排查 tool loop 卡在哪一步。
_SSE_LOG = os.environ.get("LEDGER_SSE_LOG") == "1"


def _classify_llm_error(e: LLMServiceError) -> str:
    msg = str(e).lower()
    if "exceeded max_rounds" in msg:
        return "tool_loop_exceeded"
    if "final json parse failed" in msg or "parse failed" in msg:
        return "parse_failed"
    if "runner failed" in msg:
        return "llm_service"
    return "llm_service"


@router.post("/parse/stream")
async def parse_stream(
    payload: ParseIn,
    request: Request,
):
    """SSE 版 /parse。流式推送 tool loop 进度事件,最后 done/error 终结。

    架构:
    - anyio.to_thread.run_sync 跑同步 _parse_core
    - _parse_core 的 event_sink 用 loop.call_soon_threadsafe 推到 asyncio.Queue
    - 当前协程 async for 消费 queue, 转成 SSE yield
    """
    queue: asyncio.Queue = asyncio.Queue()
    loop = asyncio.get_running_loop()

    def sink(ev: dict) -> None:
        if _SSE_LOG:
            print(f"[SSE] {json.dumps(ev, ensure_ascii=False)}", flush=True)
        loop.call_soon_threadsafe(queue.put_nowait, ev)

    async def runner():
        try:
            def work() -> ParsedBatch:
                # SQLite 线程绑定: to_thread 线程里必须自建 conn
                conn = sqlite3.connect(
                    get_settings().db_path, check_same_thread=False
                )
                conn.row_factory = sqlite3.Row
                conn.execute("PRAGMA foreign_keys = ON;")
                try:
                    return _parse_core(conn, payload, request, event_sink=sink)
                finally:
                    conn.commit()
                    conn.close()
            batch = await anyio.to_thread.run_sync(work)
            queue.put_nowait({"type": "done", "result": batch.model_dump()})
        except HTTPException as e:
            queue.put_nowait({
                "type": "error", "kind": "http",
                "message": str(e.detail), "status": e.status_code,
            })
        except LLMServiceError as e:
            queue.put_nowait({
                "type": "error",
                "kind": _classify_llm_error(e),
                "message": str(e),
            })
        except Exception as e:
            queue.put_nowait({
                "type": "error", "kind": "db_error", "message": str(e),
            })
        finally:
            queue.put_nowait(_DONE_SENTINEL)

    async def sse_gen():
        task = asyncio.create_task(runner())
        try:
            while True:
                ev = await queue.get()
                if ev is _DONE_SENTINEL:
                    return
                yield f"data: {json.dumps(ev, ensure_ascii=False)}\n\n"
                if ev.get("type") in ("done", "error"):
                    await task
                    return
        finally:
            if not task.done():
                task.cancel()

    return StreamingResponse(
        sse_gen(),
        media_type="text/event-stream",
        headers={
            "Cache-Control": "no-cache",
            "X-Accel-Buffering": "no",
        },
    )


def _execute_trade(
    conn: sqlite3.Connection,
    *,
    raw_trade: dict,
    accounts_by_name: dict,
    default_now_ts: int,
    raw_text: str = "",
    created_at: int = 0,
    fallback_account_id: str | None = None,
    llm_meta: dict | None = None,
) -> "TradeResult | ParseOut | None":
    """LLM trade dict → 调 holdings.buy/sell;缺账户 → 返回 ParseOut (pending_review entry)。"""
    if not isinstance(raw_trade, dict):
        return None
    action = raw_trade.get("action")
    if action not in ("buy", "sell"):
        return None

    symbol = str(raw_trade.get("symbol", "")).strip()
    try:
        qty = float(raw_trade.get("quantity", 0))
        price = float(raw_trade.get("price", 0))
    except (TypeError, ValueError):
        return None
    if not symbol or qty <= 0 or price <= 0:
        return None

    account_id = _resolve_trade_account(
        raw_trade=raw_trade, symbol=symbol, raw_text=raw_text,
        accounts_by_name=accounts_by_name,
    )

    if not account_id:
        return _insert_pending_trade_entry(
            conn, raw_trade=raw_trade, symbol=symbol, quantity=qty, price=price,
            action=action, raw_text=raw_text, now_ts=default_now_ts,
            created_at=created_at, fallback_account_id=fallback_account_id,
            llm_meta=llm_meta or {},
        )

    # 若 LLM 指了现金类账户(payment/bank/cash/credit)但这是 holding 交易 → 拆:
    # 把指定当 cash_account_id, holding 路由到 metal/investment。不然会出现
    # "黄金 holding 挂在支付宝下" 的 bug。找不到持仓账户则兜底走 pending_review
    # (M10 D 就是在修此路径上的静默错误路由)。
    acct_type = next(
        (a["type"] for a in accounts_by_name.values() if a["id"] == account_id),
        None,
    )

    holding_account_id = account_id
    cash_account_id: str | None = None
    if acct_type in ("payment", "bank", "cash", "credit"):
        resolved_holding = _resolve_pending_trade_account(
            conn, symbol=symbol, fallback_account_id=None,
        )
        if resolved_holding and resolved_holding != account_id:
            holding_account_id = resolved_holding
            cash_account_id = account_id
        else:
            return _insert_pending_trade_entry(
                conn, raw_trade=raw_trade, symbol=symbol, quantity=qty, price=price,
                action=action, raw_text=raw_text, now_ts=default_now_ts,
                created_at=created_at, fallback_account_id=fallback_account_id,
                llm_meta=llm_meta or {},
            )

    try:
        payload = TradeIn(
            account_id=holding_account_id,
            cash_account_id=cash_account_id,
            symbol=symbol,
            quantity=qty, price=price,
            currency=raw_trade.get("currency"),
            market=raw_trade.get("market"),
            occurred_at=default_now_ts,
        )
    except Exception:
        logger.exception("trade payload construction failed; dropping trade %r", raw_trade)
        return None

    # 复用 routes/holdings.py 的逻辑（避免 HTTP 内部调用）
    from .holdings import buy_holding, sell_holding
    try:
        if action == "buy":
            return buy_holding(payload, conn=conn)
        else:
            return sell_holding(payload, conn=conn)
    except HTTPException as e:
        # 业务校验失败 (超卖/账户不存在等) → 挂 pending_review 让用户在审批页修正,
        # 而不是静默丢弃导致用户的一句话没留痕迹。
        return _insert_pending_trade_entry(
            conn, raw_trade=raw_trade, symbol=symbol, quantity=qty, price=price,
            action=action, raw_text=raw_text, now_ts=default_now_ts,
            created_at=created_at, fallback_account_id=fallback_account_id,
            llm_meta=llm_meta or {},
            error_hint=str(e.detail),
        )
    except Exception:
        # 非 HTTPException 的 raise 大概率是程序 bug (sqlite IntegrityError 之类);
        # 别静默,给日志留个钩子,但 return None 让 voice flow 继续跑。
        logger.exception("trade execution raised non-HTTP error; dropping trade %r", raw_trade)
        return None


def _insert_pending_trade_entry(
    conn: sqlite3.Connection, *,
    raw_trade: dict, symbol: str, quantity: float, price: float, action: str,
    raw_text: str, now_ts: int, created_at: int,
    fallback_account_id: str | None, llm_meta: dict,
    error_hint: str | None = None,
) -> "ParseOut | None":
    """LLM trade 需要人工确认 → 插一条 pending_review 占位 entry。
    error_hint 有值时(如"超卖 5 超过持仓 3")说明业务校验失败,note 会写清原因;
    None 时说明 LLM 没指定账户,note 提示"待选账户"。llm_meta.pending_trade 带原字段 +
    可选 error_hint,审批页用来调真实 buy/sell。挂靠账户优先级(语义对齐,不污染现金账户):
    同 symbol 持仓 > metal (symbol 含"金") > investment > fallback。
    """
    placeholder_account_id = _resolve_pending_trade_account(
        conn, symbol=symbol, fallback_account_id=fallback_account_id,
    )
    if not placeholder_account_id:
        return None   # 真没账户可挂

    verb = "买入" if action == "buy" else "卖出"
    total = quantity * price
    currency = raw_trade.get("currency") or "CNY"
    market = raw_trade.get("market") or "cn"

    pending_trade_meta: dict = {
        "action": action,
        "symbol": symbol,
        "quantity": quantity,
        "price": price,
        "currency": currency,
        "market": market,
    }
    if error_hint:
        pending_trade_meta["error_hint"] = error_hint
    meta = {**llm_meta, "pending_trade": pending_trade_meta}

    trade_summary = f"{verb} {symbol} {quantity} 股 @ {price} {currency}"
    note = (
        f"⚠️ 交易需确认: {error_hint} — {trade_summary}"
        if error_hint
        else f"⚠️ 待选账户:{trade_summary}"
    )
    issue = error_hint if error_hint else "trade 缺少 account,已挂 pending_review"

    entry_id = str(uuid.uuid4())
    conn.execute(
        """
        INSERT INTO entries (
            id, type, amount, currency, account_id, counter_account_id, category_id,
            merchant, note, occurred_at, created_at,
            status, source, suggested_category, raw_text, llm_meta, fx_rate_to_base
        ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        """,
        (
            entry_id,
            "expense" if action == "buy" else "income",
            total, currency,
            placeholder_account_id, None, None,
            symbol,
            note,
            now_ts, created_at,
            "pending_review", "voice",
            TRADE_PENDING_SUGGESTED_CATEGORY, raw_text,
            json.dumps(meta, ensure_ascii=False),
            1.0 if currency == "CNY" else None,
        ),
    )
    row = conn.execute(
        "SELECT * FROM entries WHERE id = ?", (entry_id,)
    ).fetchone()
    return _row_to_parse_out(row, issues=[issue])


def _resolve_pending_trade_account(
    conn: sqlite3.Connection, *, symbol: str, fallback_account_id: str | None,
) -> str | None:
    """给 pending_trade entry 选挂靠账户。语义对齐:不污染现金账户。"""
    # 1. 已有同 symbol 持仓的账户
    row = conn.execute(
        "SELECT account_id FROM holdings WHERE symbol = ? LIMIT 1",
        (symbol,),
    ).fetchone()
    if row:
        return row["account_id"]
    # 2. metal 账户 (黄金 symbol 或含"金"字样)
    if symbol == "AU9999" or "金" in symbol:
        row = conn.execute(
            "SELECT id FROM accounts WHERE type = 'metal' AND is_archived = 0 LIMIT 1"
        ).fetchone()
        if row:
            return row["id"]
    # 3. investment 账户
    row = conn.execute(
        "SELECT id FROM accounts WHERE type = 'investment' AND is_archived = 0 LIMIT 1"
    ).fetchone()
    if row:
        return row["id"]
    # 4. 真没合适的 → 用全局 fallback (通常是首个 cash 账户)
    return fallback_account_id


def _resolve_account_id(name, accounts_by_name: dict) -> str | None:
    """LLM 输出账户 name，查 accounts_by_name 拿 id。

    Fallback（M5e）：8bit 本地模型有时把 account type（如 "investment"、"bank"）
    误当成 name 输出。此时如果该 type 只对应一个账户，自动匹配到那个账户。
    """
    if not isinstance(name, str):
        return None
    # 1. 完全匹配 name
    if name in accounts_by_name:
        return accounts_by_name[name]["id"]
    # 2. 类型 fallback：name 其实是个 type 字符串,找该 type 的所有账户
    matching = [a for a in accounts_by_name.values() if a.get("type") == name]
    if len(matching) == 1:
        return matching[0]["id"]
    return None


def _scan_account_in_raw_text(
    raw_text: str, accounts_by_name: dict, eligible_types: set[str],
) -> str | None:
    """LLM 漏填 trade.account 时兜底:扫 raw_text 里是否出现符合类型的已有账户名。
    最长名字优先,避免 "招行" 先命中把更具体的 "招行储蓄卡" 盖掉。
    """
    if not raw_text:
        return None
    candidates = [
        (name, info["id"]) for name, info in accounts_by_name.items()
        if name and info.get("type") in eligible_types
    ]
    candidates.sort(key=lambda x: len(x[0]), reverse=True)
    for name, acct_id in candidates:
        if name in raw_text:
            return acct_id
    return None


_CASH_TYPES: set[str] = {"payment", "bank", "cash", "credit"}


def _scan_cash_account_in_raw_text(
    raw_text: str, accounts_by_name: dict,
) -> str | None:
    """金属交易专用:扫 raw_text 找一个付钱账户 (payment/bank/cash/credit)。"""
    return _scan_account_in_raw_text(raw_text, accounts_by_name, _CASH_TYPES)


def _is_metal_symbol(symbol: str) -> bool:
    """AU9999 是上金所黄金代码;带"金" / 铂 / 银的 symbol 视为金属持仓 (挂 metal 账户)。"""
    return symbol == "AU9999" or any(k in symbol for k in ("金", "铂", "Pt", "Pd"))


def _resolve_trade_account(
    raw_trade: dict,
    symbol: str,
    raw_text: str,
    accounts_by_name: dict,
) -> str | None:
    """决定 trade 的 account_id,三层优先级:
    1. LLM 显式 trade.account → _resolve_account_id
    2. scan raw_text:
       - 金属交易 (AU9999/金/铂) → 只 scan 付钱账户 (后续 M10 D 拆分 metal/cash)
       - 股票交易 → scan 任何 cash/bank/payment/credit + investment 类账户
         (用户说"从国金证券买入 XX"应该直接命中)
    3. 股票交易兜底:只有一个 investment 账户 → 自动挂那个
       (用户的券商账户就是那个 investment,是合理默认;金属不做默认因为 metal
       需要外部 cash 账户付钱,没法单账户)
    """
    aid = _resolve_account_id(raw_trade.get("account"), accounts_by_name)
    if aid:
        return aid
    is_metal = _is_metal_symbol(symbol)
    if is_metal:
        return _scan_cash_account_in_raw_text(raw_text, accounts_by_name)
    stock_types = _CASH_TYPES | {"investment"}
    aid = _scan_account_in_raw_text(raw_text, accounts_by_name, stock_types)
    if aid:
        return aid
    invs = [a for a in accounts_by_name.values()
            if a.get("type") == "investment" and not a.get("is_archived")]
    if len(invs) == 1:
        return invs[0]["id"]
    return None


def _validate_and_insert_one(
    conn: sqlite3.Connection,
    *,
    raw_entry,
    raw_text: str,
    payload_now_ts: int,
    created_at: int,
    accounts_by_name: dict,
    expense_cats_by_name: dict,
    income_cats_by_name: dict,
    fallback_account_id: str | None,
    llm_meta: dict,
) -> ParseOut:
    """校验单笔 + FX 查询 + INSERT，返回对应 ParseOut。"""
    # 防线: _parse_core 检测到 raw_text 像 trade 但 LLM 没出 trades[] → 挂
    # _force_pending_trade=True,此时强制 pending_review + 改写 note 提示用户。
    force_pending_trade = isinstance(raw_entry, dict) and raw_entry.get("_force_pending_trade")

    val = validate_parsed_entry(
        raw_entry,
        accounts_by_name=accounts_by_name,
        categories_expense_by_name=expense_cats_by_name,
        categories_income_by_name=income_cats_by_name,
    )

    account_id = val.account_id or fallback_account_id

    # FX rate lookup（M4+）
    from ..fx.service import FXService
    from ..fx.repository import FXRepository
    entry_currency = val.currency or "CNY"
    entry_occurred_at = val.occurred_at or payload_now_ts
    try:
        fx_lookup = FXService(repo=FXRepository()).get_rate_for_entry(
            conn, currency=entry_currency, occurred_at=entry_occurred_at,
        )
    except sqlite3.Error as e:
        fx_lookup = None
        val.issues.append(f"fx lookup db error: {e}")
    if fx_lookup is None and entry_currency != "CNY":
        final_status = "pending_review"
        final_fx_rate = None
        val.issues.append(f"fx rate not available for {entry_currency}")
    else:
        final_status = val.status
        final_fx_rate = fx_lookup[0] if fx_lookup else val.fx_rate_to_base

    final_note = val.note
    final_suggested = val.suggested_category
    if force_pending_trade:
        final_status = "pending_review"
        final_suggested = TRADE_PENDING_SUGGESTED_CATEGORY
        final_note = f"⚠️ 像金/股票交易但 LLM 没识别成 trade,请去审批页改类型/账户。原文:{raw_text[:50]}"
        val.issues.append("text matched trade pattern but LLM produced expense/income; forced pending_review")

    entry_id = str(uuid.uuid4())
    conn.execute(
        """
        INSERT INTO entries (
            id, type, amount, currency, account_id, counter_account_id, category_id,
            merchant, note, occurred_at, created_at,
            status, source, suggested_category, raw_text, llm_meta, fx_rate_to_base
        ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        """,
        (
            entry_id,
            val.type or "expense",
            val.amount or 0.01,
            val.currency or "CNY",
            account_id,
            val.counter_account_id if val.type == "transfer" else None,
            val.category_id if val.type in ("expense", "income") else None,
            val.merchant,
            final_note,
            val.occurred_at or payload_now_ts,
            created_at,
            final_status,
            "voice",
            final_suggested,
            raw_text,
            json.dumps({**llm_meta, "issues": val.issues}),
            final_fx_rate,
        ),
    )

    row = conn.execute(
        "SELECT * FROM entries WHERE id = ?", (entry_id,)
    ).fetchone()
    return _row_to_parse_out(row, issues=val.issues)


def _insert_failed_entry(
    conn: sqlite3.Connection, *,
    raw_text: str, now_ts: int, created_at: int,
    fallback_account_id: str | None, error: str,
) -> ParseOut:
    """LLM 整体失败时的兜底：入一条 status=failed 的条目，保留 raw_text。"""
    assert fallback_account_id is not None, (
        "_insert_failed_entry called without fallback_account_id; "
        "caller must guard with 409 when no accounts exist"
    )

    entry_id = str(uuid.uuid4())
    conn.execute(
        """
        INSERT INTO entries (
            id, type, amount, currency, account_id, counter_account_id, category_id,
            merchant, note, occurred_at, created_at,
            status, source, suggested_category, raw_text, llm_meta, fx_rate_to_base
        ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        """,
        (
            entry_id,
            "expense",
            0.01,
            "CNY",
            fallback_account_id,
            None, None, None, None,
            now_ts, created_at,
            "failed", "voice",
            None,
            raw_text,
            json.dumps({"error": error}),
            1.0,
        ),
    )
    row = conn.execute(
        "SELECT * FROM entries WHERE id = ?", (entry_id,)
    ).fetchone()
    return _row_to_parse_out(row, issues=[f"LLM service error: {error}"])


def _row_to_parse_out(row: sqlite3.Row, issues: list[str] | None = None) -> ParseOut:
    keys = row.keys() if hasattr(row, "keys") else []
    holding_ref = row["holding_ref_id"] if "holding_ref_id" in keys else None
    return ParseOut(
        id=row["id"], type=row["type"], amount=row["amount"], currency=row["currency"],
        account_id=row["account_id"], counter_account_id=row["counter_account_id"],
        category_id=row["category_id"], merchant=row["merchant"], note=row["note"],
        occurred_at=row["occurred_at"], created_at=row["created_at"],
        status=row["status"], source=row["source"],
        suggested_category=row["suggested_category"], raw_text=row["raw_text"],
        llm_meta=row["llm_meta"], fx_rate_to_base=row["fx_rate_to_base"],
        holding_ref_id=holding_ref,
        issues=issues or [],
    )

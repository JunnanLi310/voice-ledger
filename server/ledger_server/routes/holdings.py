"""M5d: 股票持仓 API。

- POST /holdings/buy   : 原子 upsert holding + 生成 expense entry
- POST /holdings/sell  : 原子减持/清仓 holding + 生成 income entry
- GET  /holdings       : 列出持仓（可按 account 过滤）
- PATCH /holdings/{id} : 手动修正 quantity/avg_cost
- DELETE /holdings/{id}: 硬删 holding（纠错用，不动 entries）
"""
from __future__ import annotations

import sqlite3
import time
import uuid
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field

from ..auth import require_auth
from ..db import get_conn
from ..models import (
    Currency, HoldingOut, Market, TradeIn, TradeResult, EntryOut,
)

router = APIRouter(prefix="/holdings", dependencies=[Depends(require_auth)])


def _row_to_holding(row: sqlite3.Row) -> HoldingOut:
    # row 可能从老迁移前拿不到 name column,用 try/except 兜底
    try:
        name = row["name"]
    except (KeyError, IndexError):
        name = None
    return HoldingOut(
        id=row["id"], account_id=row["account_id"], symbol=row["symbol"],
        name=name,
        quantity=row["quantity"], avg_cost=row["avg_cost"],
        currency=row["currency"], market=row["market"],
        created_at=row["created_at"], updated_at=row["updated_at"],
    )


def _resolve_stock_name(symbol: str) -> str | None:
    """查股票中文名,失败返回 None(不阻塞交易)。"""
    try:
        from ..llm.tools import _sina_name
        return _sina_name(symbol)
    except Exception:
        return None


def _normalize_symbol(symbol: str, market: str) -> str:
    """规范化 symbol 到 Yahoo/Sina 统一格式 (stock_prices 表和 tools 用这个)。
    LLM 经常输出裸代码 (如 "513100" 而不是 "513100.SS"), 导致 holding.symbol
    与 stock_updater 抓的价格 symbol 对不上 → App 查不到持仓价格。
    规则:
    - A 股 6 位数字 + market=cn → .SZ (0/2/3 开头) 或 .SS (5/6/9 开头)
    - 港股 5 位数字 + market=hk → .HK
    - 已含 "." 或非纯数字 (AAPL, AU9999, 513100.SS 等) → 原样
    """
    if not symbol or "." in symbol:
        return symbol
    if not symbol.isdigit():
        return symbol
    if market == "cn" and len(symbol) == 6:
        return f"{symbol}.SZ" if symbol[0] in ("0", "2", "3") else f"{symbol}.SS"
    if market == "hk" and len(symbol) == 5:
        return f"{symbol}.HK"
    return symbol


def _display_name(holding_row, symbol: str) -> str:
    """优先用 holding 的 name(中文),否则回退 symbol。"""
    if holding_row is not None:
        try:
            n = holding_row["name"]
            if n:
                return n
        except (KeyError, IndexError):
            pass
    return symbol


def _entry_row_to_out(row: sqlite3.Row) -> EntryOut:
    keys = row.keys() if hasattr(row, "keys") else []
    holding_ref = row["holding_ref_id"] if "holding_ref_id" in keys else None
    return EntryOut(
        id=row["id"], type=row["type"], amount=row["amount"], currency=row["currency"],
        account_id=row["account_id"], counter_account_id=row["counter_account_id"],
        category_id=row["category_id"], merchant=row["merchant"], note=row["note"],
        occurred_at=row["occurred_at"], created_at=row["created_at"],
        status=row["status"], source=row["source"],
        suggested_category=row["suggested_category"], raw_text=row["raw_text"],
        llm_meta=row["llm_meta"], fx_rate_to_base=row["fx_rate_to_base"],
        holding_ref_id=holding_ref,
    )


def _find_category_id(conn: sqlite3.Connection, *, name: str, kind: str) -> Optional[str]:
    row = conn.execute(
        "SELECT id FROM categories WHERE name = ? AND kind = ? AND is_archived = 0",
        (name, kind),
    ).fetchone()
    return row["id"] if row else None


def _compute_fx_rate(conn: sqlite3.Connection, *, currency: str, occurred_at: int) -> float | None:
    """查 currency → CNY 的汇率。CNY 直接 1.0；否则走 FXService。查不到返回 None。"""
    if currency == "CNY":
        return 1.0
    from ..fx.service import FXService
    from ..fx.repository import FXRepository
    try:
        fx = FXService(repo=FXRepository()).get_rate_for_entry(
            conn, currency=currency, occurred_at=occurred_at,
        )
    except sqlite3.Error:
        return None
    return fx[0] if fx else None


def _cross_rate(conn: sqlite3.Connection, *, from_currency: str, to_currency: str,
                occurred_at: int) -> float | None:
    """任意币种到任意币种的汇率。通过 CNY 做桥接。
    HKD → CNY → USD: rate_hkd_cny / rate_usd_cny
    """
    if from_currency == to_currency:
        return 1.0
    from_to_cny = _compute_fx_rate(conn, currency=from_currency, occurred_at=occurred_at)
    to_to_cny = _compute_fx_rate(conn, currency=to_currency, occurred_at=occurred_at)
    if from_to_cny is None or to_to_cny is None or to_to_cny == 0:
        return None
    return from_to_cny / to_to_cny


# M8 ⑦ revised: 初始化持仓（用户已有的，不动现金 / 不创建 entry）
class HoldingInitIn(BaseModel):
    account_id: str
    symbol: str = Field(min_length=1, max_length=32)
    quantity: float = Field(gt=0)
    avg_cost: float = Field(gt=0)
    currency: Currency
    market: Market
    name: Optional[str] = None  # 可选中文名（不传时自动 resolve）


@router.post("/init", response_model=HoldingOut)
def init_holding(payload: HoldingInitIn, conn: sqlite3.Connection = Depends(get_conn)) -> HoldingOut:
    """初始化持仓——用户本来就持有的资产（如黄金已有 5 克）。
    与 /buy 区别：**不**创建 entry,**不**动账户现金。
    若该账户已有同 symbol 持仓 → 覆盖 quantity / avg_cost（重置）。
    """
    payload.symbol = _normalize_symbol(payload.symbol, payload.market)
    acct = conn.execute("SELECT * FROM accounts WHERE id = ?", (payload.account_id,)).fetchone()
    if not acct:
        raise HTTPException(404, detail="account not found")

    now = int(time.time())
    name = payload.name or _resolve_stock_name(payload.symbol)

    existing = conn.execute(
        "SELECT id FROM holdings WHERE account_id = ? AND symbol = ?",
        (payload.account_id, payload.symbol),
    ).fetchone()
    if existing:
        # init 覆盖 = 重置 init_qty/init_cost (用户想重新设定起点)。
        # 解链历史 buy/sell entries: 若不解,它们的 holding_delta_qty/unit_price 会继续
        # 参与 _reverse_holding_for_entry 的计算,删一笔老买入时 avg_cost 会算出胡话。
        # 现金流 entries 本身保留 (不影响用户的账目历史),只是不再和 holding 绑定。
        conn.execute(
            "UPDATE entries SET holding_ref_id = NULL,"
            " holding_delta_qty = NULL, holding_unit_price = NULL"
            " WHERE holding_ref_id = ?",
            (existing["id"],),
        )
        conn.execute(
            "UPDATE holdings SET quantity = ?, avg_cost = ?, name = ?, updated_at = ?,"
            " init_qty = ?, init_cost = ?"
            " WHERE id = ?",
            (payload.quantity, payload.avg_cost, name, now,
             payload.quantity, payload.avg_cost,
             existing["id"]),
        )
        hid = existing["id"]
    else:
        hid = str(uuid.uuid4())
        conn.execute(
            "INSERT INTO holdings (id, account_id, symbol, name, quantity, avg_cost, currency,"
            " market, created_at, updated_at, init_qty, init_cost)"
            " VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
            (hid, payload.account_id, payload.symbol, name, payload.quantity,
             payload.avg_cost, payload.currency, payload.market, now, now,
             payload.quantity, payload.avg_cost),
        )
    row = conn.execute("SELECT * FROM holdings WHERE id = ?", (hid,)).fetchone()
    return _row_to_holding(row)


@router.post("/buy", response_model=TradeResult)
def buy_holding(payload: TradeIn, conn: sqlite3.Connection = Depends(get_conn)) -> TradeResult:
    """买入：
    1. 若 holding 已存在：加仓（新平均成本 = (旧数量*旧成本 + 新数量*新价)/(旧数量+新数量)）
    2. 若不存在：新建 holding
    3. 同时生成 expense entry（category="投资买入"），金额 = quantity * price
    """
    payload.symbol = _normalize_symbol(payload.symbol, payload.market)
    # db.py uses autocommit — 所有校验必须在任何 UPDATE/INSERT 之前完成,
    # 否则失败时 holding 已落盘但 entry 没建,变幽灵持仓。
    acct = conn.execute("SELECT * FROM accounts WHERE id = ?", (payload.account_id,)).fetchone()
    if not acct:
        raise HTTPException(404, detail="account not found")

    cash_acct_id = payload.cash_account_id or payload.account_id
    # metal 账户只持克数,不能承载 CNY 现金流。必须显式指定不同的付款账户,
    # 否则 entry 会挂回 metal 账户造成 balance 污染 (用户直觉: "黄金账户只存克数")。
    if acct["type"] == "metal" and cash_acct_id == payload.account_id:
        raise HTTPException(
            422,
            detail="metal account requires a distinct cash_account_id (payment/bank/cash/credit)",
        )
    if cash_acct_id == payload.account_id:
        cash_acct = acct
    else:
        cash_acct = conn.execute(
            "SELECT * FROM accounts WHERE id = ?", (cash_acct_id,)
        ).fetchone()
        if not cash_acct:
            raise HTTPException(404, detail="cash_account not found")

    total_cost = payload.quantity * payload.price
    now = int(time.time())
    occurred = payload.occurred_at or now

    existing = conn.execute(
        "SELECT * FROM holdings WHERE account_id = ? AND symbol = ?",
        (payload.account_id, payload.symbol),
    ).fetchone()

    if existing:
        old_qty = existing["quantity"]
        old_cost = existing["avg_cost"]
        new_qty = old_qty + payload.quantity
        new_avg = (old_qty * old_cost + payload.quantity * payload.price) / new_qty
        try:
            existing_name = existing["name"]
        except (KeyError, IndexError):
            existing_name = None
        if not existing_name:
            existing_name = _resolve_stock_name(payload.symbol)
        conn.execute(
            "UPDATE holdings SET quantity = ?, avg_cost = ?, name = ?, updated_at = ? WHERE id = ?",
            (new_qty, new_avg, existing_name, now, existing["id"]),
        )
        hid = existing["id"]
    else:
        hid = str(uuid.uuid4())
        stock_name = _resolve_stock_name(payload.symbol)
        conn.execute(
            "INSERT INTO holdings (id, account_id, symbol, name, quantity, avg_cost, currency,"
            " market, created_at, updated_at) VALUES (?,?,?,?,?,?,?,?,?,?)",
            (hid, payload.account_id, payload.symbol, stock_name, payload.quantity,
             payload.price, payload.currency, payload.market, now, now),
        )

    holding_row = conn.execute("SELECT * FROM holdings WHERE id = ?", (hid,)).fetchone()
    display_name = _display_name(holding_row, payload.symbol)

    # 港股通/沪港通: 持仓原币计价, entry 折算到 cash 账户币种 (真实扣钱币种)
    entry_acct_currency = cash_acct["currency"]
    entry_currency = entry_acct_currency
    note_suffix = ""
    if payload.currency == entry_acct_currency:
        entry_amount = total_cost
        cross_rate = 1.0
    else:
        cross_rate = _cross_rate(
            conn, from_currency=payload.currency, to_currency=entry_acct_currency, occurred_at=occurred,
        )
        if cross_rate is None:
            entry_amount = total_cost
            entry_currency = payload.currency
            note_suffix = "(无法换算到账户币种,entry 用原币)"
        else:
            entry_amount = total_cost * cross_rate
            note_suffix = f" = {entry_amount:.2f} {entry_acct_currency} (汇率 {cross_rate:.4f})"

    cat_id = _find_category_id(conn, name="投资买入", kind="expense")
    fx_to_cny = _compute_fx_rate(conn, currency=entry_currency, occurred_at=occurred)
    status = "pending_review" if fx_to_cny is None and entry_currency != "CNY" else "confirmed"

    entry_id = str(uuid.uuid4())
    conn.execute(
        """
        INSERT INTO entries (
            id, type, amount, currency, account_id, counter_account_id, category_id,
            merchant, note, occurred_at, created_at, status, source,
            suggested_category, raw_text, llm_meta, fx_rate_to_base, holding_ref_id,
            holding_delta_qty, holding_unit_price
        ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        """,
        (
            entry_id, "expense", entry_amount, entry_currency,
            cash_acct_id, None, cat_id,
            display_name,
            f"买入 {display_name} {payload.quantity} 股 @ {payload.price} {payload.currency}{note_suffix}",
            occurred, now, status, "manual",
            None, None, None, fx_to_cny, hid,  # M8 ④: 关联到 holding
            payload.quantity, payload.price,   # M10 B: 精确反扣用
        ),
    )

    entry_row = conn.execute(
        "SELECT id, type, amount, currency, account_id, counter_account_id, category_id,"
        " merchant, note, occurred_at, created_at, status, source,"
        " suggested_category, raw_text, llm_meta, fx_rate_to_base, holding_ref_id"
        " FROM entries WHERE id = ?",
        (entry_id,),
    ).fetchone()

    return TradeResult(
        holding=_row_to_holding(holding_row),
        entry=_entry_row_to_out(entry_row),
    )


@router.post("/sell", response_model=TradeResult)
def sell_holding(payload: TradeIn, conn: sqlite3.Connection = Depends(get_conn)) -> TradeResult:
    """卖出：
    1. holding quantity 减；减到 0 删除
    2. 生成 income entry（category="投资卖出"），金额 = quantity * price
    """
    payload.symbol = _normalize_symbol(payload.symbol, payload.market)
    # db.py uses autocommit — 所有校验必须在任何 UPDATE 之前完成,否则
    # 失败时 holding qty 已被减但 entry 没建,用户看到幽灵减仓。
    acct = conn.execute("SELECT * FROM accounts WHERE id = ?", (payload.account_id,)).fetchone()
    if not acct:
        raise HTTPException(404, detail="account not found")

    existing = conn.execute(
        "SELECT * FROM holdings WHERE account_id = ? AND symbol = ?",
        (payload.account_id, payload.symbol),
    ).fetchone()
    if not existing:
        raise HTTPException(404, detail=f"no holding for {payload.symbol} in this account")
    if payload.quantity > existing["quantity"]:
        raise HTTPException(422, detail=f"卖出 {payload.quantity} 超过持仓 {existing['quantity']}")

    cash_acct_id = payload.cash_account_id or payload.account_id
    # metal 账户卖出的收入也必须进真实现金账户, 不能回流到 metal 账户本身。
    if acct["type"] == "metal" and cash_acct_id == payload.account_id:
        raise HTTPException(
            422,
            detail="metal account requires a distinct cash_account_id (payment/bank/cash/credit)",
        )
    if cash_acct_id == payload.account_id:
        cash_acct = acct
    else:
        cash_acct = conn.execute(
            "SELECT * FROM accounts WHERE id = ?", (cash_acct_id,)
        ).fetchone()
        if not cash_acct:
            raise HTTPException(404, detail="cash_account not found")

    total_revenue = payload.quantity * payload.price
    now = int(time.time())
    occurred = payload.occurred_at or now
    new_qty = existing["quantity"] - payload.quantity

    display_name = _display_name(existing, payload.symbol)

    # 即使 new_qty == 0 也保留 holding 行 (qty=0),让 delete sell entry 能对称恢复。
    # 真正删除由最后一条 linked entry 被删时的 _reverse_holding_for_entry 决定。
    conn.execute(
        "UPDATE holdings SET quantity = ?, updated_at = ? WHERE id = ?",
        (new_qty, now, existing["id"]),
    )
    holding_row = conn.execute("SELECT * FROM holdings WHERE id = ?", (existing["id"],)).fetchone()
    holding_out: Optional[HoldingOut] = _row_to_holding(holding_row) if new_qty >= 1e-9 else None

    # 卖出收入:原币计价 → 按汇率折算到收钱账户币种
    entry_acct_currency = cash_acct["currency"]
    entry_currency = entry_acct_currency
    note_suffix = ""
    if payload.currency == entry_acct_currency:
        entry_amount = total_revenue
    else:
        cross_rate = _cross_rate(
            conn, from_currency=payload.currency, to_currency=entry_acct_currency, occurred_at=occurred,
        )
        if cross_rate is None:
            entry_amount = total_revenue
            entry_currency = payload.currency
            note_suffix = "(无法换算到账户币种)"
        else:
            entry_amount = total_revenue * cross_rate
            note_suffix = f" = {entry_amount:.2f} {entry_acct_currency} (汇率 {cross_rate:.4f})"

    cat_id = _find_category_id(conn, name="投资卖出", kind="income")
    fx_to_cny = _compute_fx_rate(conn, currency=entry_currency, occurred_at=occurred)
    status = "pending_review" if fx_to_cny is None and entry_currency != "CNY" else "confirmed"

    entry_id = str(uuid.uuid4())
    # sell entry 也绑 holding_ref_id + delta_qty (负) + unit_price,让删 sell entry
    # 能对称恢复 holding 数量 + 重算 avg_cost。
    conn.execute(
        """
        INSERT INTO entries (
            id, type, amount, currency, account_id, counter_account_id, category_id,
            merchant, note, occurred_at, created_at, status, source,
            suggested_category, raw_text, llm_meta, fx_rate_to_base, holding_ref_id,
            holding_delta_qty, holding_unit_price
        ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        """,
        (
            entry_id, "income", entry_amount, entry_currency,
            cash_acct_id, None, cat_id,
            display_name,
            f"卖出 {display_name} {payload.quantity} 股 @ {payload.price} {payload.currency}{note_suffix}",
            occurred, now, status, "manual",
            None, None, None, fx_to_cny, existing["id"],
            -payload.quantity, payload.price,   # delta 负数 → 删 entry 时恢复 (加回)
        ),
    )

    entry_row = conn.execute(
        "SELECT id, type, amount, currency, account_id, counter_account_id, category_id,"
        " merchant, note, occurred_at, created_at, status, source,"
        " suggested_category, raw_text, llm_meta, fx_rate_to_base, holding_ref_id"
        " FROM entries WHERE id = ?",
        (entry_id,),
    ).fetchone()

    return TradeResult(holding=holding_out, entry=_entry_row_to_out(entry_row))


@router.get("", response_model=list[HoldingOut])
def list_holdings(
    account_id: Optional[str] = None,
    conn: sqlite3.Connection = Depends(get_conn),
) -> list[HoldingOut]:
    if account_id:
        cur = conn.execute(
            "SELECT * FROM holdings WHERE account_id = ? ORDER BY symbol",
            (account_id,),
        )
    else:
        cur = conn.execute("SELECT * FROM holdings ORDER BY account_id, symbol")
    return [_row_to_holding(r) for r in cur.fetchall()]


class _HoldingPatch(BaseModel):
    quantity: Optional[float] = Field(default=None, gt=0)
    avg_cost: Optional[float] = Field(default=None, gt=0)


@router.patch("/{holding_id}", response_model=HoldingOut)
def patch_holding(
    holding_id: str,
    payload: _HoldingPatch,
    conn: sqlite3.Connection = Depends(get_conn),
) -> HoldingOut:
    row = conn.execute("SELECT * FROM holdings WHERE id = ?", (holding_id,)).fetchone()
    if not row:
        raise HTTPException(404, detail="holding not found")

    fields, values = [], []
    for k in ("quantity", "avg_cost"):
        v = getattr(payload, k)
        if v is not None:
            fields.append(f"{k} = ?")
            values.append(v)
    if not fields:
        return _row_to_holding(row)
    fields.append("updated_at = ?")
    values.append(int(time.time()))
    values.append(holding_id)
    conn.execute(f"UPDATE holdings SET {', '.join(fields)} WHERE id = ?", values)
    updated = conn.execute("SELECT * FROM holdings WHERE id = ?", (holding_id,)).fetchone()
    return _row_to_holding(updated)


@router.delete("/{holding_id}", status_code=204)
def delete_holding(holding_id: str, conn: sqlite3.Connection = Depends(get_conn)):
    cur = conn.execute("DELETE FROM holdings WHERE id = ?", (holding_id,))
    if cur.rowcount == 0:
        raise HTTPException(404, detail="holding not found")
    from fastapi import Response
    return Response(status_code=204)

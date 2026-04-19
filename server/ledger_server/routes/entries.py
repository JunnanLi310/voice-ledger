import sqlite3
import time
import uuid
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Response
from pydantic import BaseModel, Field

from ..auth import require_auth
from ..db import get_conn
from ..models import Currency, EntryManualIn, EntryOut, EntryStatus

router = APIRouter(prefix="/entries", dependencies=[Depends(require_auth)])


_ENTRY_COLUMNS = (
    "id, type, amount, currency, account_id, counter_account_id, category_id,"
    " merchant, note, occurred_at, created_at, status, source,"
    " suggested_category, raw_text, llm_meta, fx_rate_to_base, holding_ref_id"
)


def _row_to_entry(row: sqlite3.Row) -> EntryOut:
    # M8 ④: holding_ref_id 列在老 DB 上由 migration 007 加,row 里可能没有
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


def _account_exists(conn: sqlite3.Connection, aid: str) -> bool:
    cur = conn.execute("SELECT 1 FROM accounts WHERE id = ?", (aid,))
    return cur.fetchone() is not None


def _category_exists(conn: sqlite3.Connection, cid: str) -> bool:
    cur = conn.execute("SELECT 1 FROM categories WHERE id = ?", (cid,))
    return cur.fetchone() is not None


@router.post("/manual", response_model=EntryOut)
def create_manual(payload: EntryManualIn, conn: sqlite3.Connection = Depends(get_conn)) -> EntryOut:
    if not _account_exists(conn, payload.account_id):
        raise HTTPException(404, detail=f"account not found: {payload.account_id}")
    if payload.counter_account_id and not _account_exists(conn, payload.counter_account_id):
        raise HTTPException(404, detail=f"counter_account not found: {payload.counter_account_id}")
    if payload.category_id and not _category_exists(conn, payload.category_id):
        raise HTTPException(404, detail=f"category not found: {payload.category_id}")

    # FX rate lookup (M4+)
    from ..fx.service import FXService
    from ..fx.repository import FXRepository
    try:
        fx = FXService(repo=FXRepository()).get_rate_for_entry(
            conn, currency=payload.currency, occurred_at=payload.occurred_at
        )
    except sqlite3.Error:
        # Degrade gracefully if FX table is unreachable; entry goes pending_review.
        fx = None
    if fx is None and payload.currency != "CNY":
        # 拿不到汇率 → pending_review,fx_rate_to_base 留空
        fx_rate = None
        entry_status = "pending_review"
    else:
        fx_rate = fx[0] if fx else 1.0
        entry_status = "confirmed"

    eid = str(uuid.uuid4())
    now = int(time.time())
    conn.execute(
        f"INSERT INTO entries ({_ENTRY_COLUMNS})"
        f" VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        (eid, payload.type, payload.amount, payload.currency,
         payload.account_id, payload.counter_account_id, payload.category_id,
         payload.merchant, payload.note, payload.occurred_at, now,
         entry_status, "manual",
         None, payload.raw_text, None,
         fx_rate, None),
    )
    cur = conn.execute(f"SELECT {_ENTRY_COLUMNS} FROM entries WHERE id = ?", (eid,))
    return _row_to_entry(cur.fetchone())


@router.get("", response_model=list[EntryOut])
def list_entries(
    since: int = 0,
    limit: int = 500,
    conn: sqlite3.Connection = Depends(get_conn),
) -> list[EntryOut]:
    limit = max(1, min(limit, 1000))
    cur = conn.execute(
        f"SELECT {_ENTRY_COLUMNS} FROM entries"
        f" WHERE created_at >= ? ORDER BY created_at ASC LIMIT ?",
        (since, limit),
    )
    return [_row_to_entry(r) for r in cur.fetchall()]


class _EntryPatch(BaseModel):
    amount: Optional[float] = Field(default=None, gt=0)
    currency: Optional[Currency] = None
    account_id: Optional[str] = None
    category_id: Optional[str] = None
    merchant: Optional[str] = None
    note: Optional[str] = None
    occurred_at: Optional[int] = None
    status: Optional[EntryStatus] = None


@router.patch("/{entry_id}", response_model=EntryOut)
def patch_entry(
    entry_id: str,
    payload: _EntryPatch,
    conn: sqlite3.Connection = Depends(get_conn),
) -> EntryOut:
    cur = conn.execute(f"SELECT {_ENTRY_COLUMNS} FROM entries WHERE id = ?", (entry_id,))
    row = cur.fetchone()
    if row is None:
        raise HTTPException(404, detail="entry not found")

    # Trade-linked entry (holding_ref_id + holding_delta_qty) 禁止改 amount/currency/account_id:
    # 这些字段和 holding.avg_cost / quantity 联动,改了会让 holding 状态和 entry 历史对不齐。
    # 要改"交易事实" → 删 entry 重新 buy/sell。分类 / 商家 / 备注 / 时间 / 状态仍可改。
    delta_col = "holding_delta_qty"
    entry_delta = row[delta_col] if delta_col in row.keys() else None
    entry_hid = row["holding_ref_id"] if "holding_ref_id" in row.keys() else None
    is_trade_linked = entry_hid is not None and entry_delta is not None
    if is_trade_linked:
        blocked = [
            name for name, val in (("amount", payload.amount),
                                   ("currency", payload.currency),
                                   ("account_id", payload.account_id))
            if val is not None
        ]
        if blocked:
            raise HTTPException(
                422,
                detail=(
                    f"trade-linked entry cannot patch {', '.join(blocked)};"
                    " delete the entry and re-execute buy/sell instead"
                ),
            )

    if payload.account_id and not _account_exists(conn, payload.account_id):
        raise HTTPException(404, detail=f"account not found: {payload.account_id}")
    if payload.category_id and not _category_exists(conn, payload.category_id):
        raise HTTPException(404, detail=f"category not found: {payload.category_id}")

    # M5d: 投资账户允许跨币种 entry(持有不同市场股票会产生 HKD/USD/CNY 等 entry,
    # 这些由 fx_rate_to_base 折算,不需要强制和账户币种一致)。
    effective_account_id = payload.account_id or row["account_id"]
    effective_currency = payload.currency or row["currency"]
    acct_row = conn.execute(
        "SELECT currency, type FROM accounts WHERE id = ?", (effective_account_id,)
    ).fetchone()
    if (
        acct_row
        and acct_row["currency"] != effective_currency
        and acct_row["type"] != "investment"
    ):
        raise HTTPException(
            422,
            detail=f"currency {effective_currency} does not match account currency {acct_row['currency']}; update account_id together",
        )

    fields, values = [], []
    for k in ("amount", "currency", "account_id", "category_id", "merchant", "note", "occurred_at", "status"):
        v = getattr(payload, k)
        if v is not None:
            fields.append(f"{k} = ?")
            values.append(v)

    if payload.currency is not None:
        from ..fx.service import FXService
        from ..fx.repository import FXRepository
        effective_occurred_at = payload.occurred_at if payload.occurred_at is not None else row["occurred_at"]
        try:
            fx = FXService(repo=FXRepository()).get_rate_for_entry(
                conn, currency=payload.currency, occurred_at=effective_occurred_at
            )
        except sqlite3.Error:
            # Degrade gracefully if FX table is unreachable.
            fx = None
        if fx is None and payload.currency != "CNY":
            # Currency has no FX data yet; explicitly NULL the rate so caller knows it's pending
            fields.append("fx_rate_to_base = ?")
            values.append(None)
        else:
            fields.append("fx_rate_to_base = ?")
            values.append(fx[0] if fx else 1.0)

    if fields:
        values.append(entry_id)
        conn.execute(f"UPDATE entries SET {', '.join(fields)} WHERE id = ?", values)
    cur = conn.execute(f"SELECT {_ENTRY_COLUMNS} FROM entries WHERE id = ?", (entry_id,))
    return _row_to_entry(cur.fetchone())


@router.delete("/{entry_id}", status_code=204)
def delete_entry(entry_id: str, conn: sqlite3.Connection = Depends(get_conn)) -> Response:
    """精确反扣 holding.quantity + 重算 avg_cost。

    - 无 holding_ref_id:纯记账,直接删 entry
    - 有 holding_ref_id + 有 delta_qty:精确反扣
    - 有 holding_ref_id + 无 delta_qty (老数据 backfill 未覆盖):兜底——唯一关联才删 holding
    """
    row = conn.execute(
        "SELECT holding_ref_id, holding_delta_qty, holding_unit_price"
        " FROM entries WHERE id = ?", (entry_id,),
    ).fetchone()
    if row is None:
        raise HTTPException(404, detail="entry not found")

    holding_ref = row["holding_ref_id"]
    delta = row["holding_delta_qty"] if "holding_delta_qty" in row.keys() else None

    if holding_ref and delta is not None:
        _reverse_holding_for_entry(conn, holding_id=holding_ref, entry_id=entry_id,
                                   delta_qty=delta)
    elif holding_ref:
        # Backfill 覆盖不到的老数据: 唯一关联才删 holding
        other = conn.execute(
            "SELECT 1 FROM entries WHERE holding_ref_id = ? AND id != ? LIMIT 1",
            (holding_ref, entry_id),
        ).fetchone()
        if other is None:
            conn.execute("DELETE FROM holdings WHERE id = ?", (holding_ref,))

    cur = conn.execute("DELETE FROM entries WHERE id = ?", (entry_id,))
    if cur.rowcount == 0:
        raise HTTPException(404, detail="entry not found")
    return Response(status_code=204)


def _reverse_holding_for_entry(
    conn: sqlite3.Connection, *, holding_id: str, entry_id: str, delta_qty: float,
) -> None:
    """精确反扣 holding.quantity,并按需重算 avg_cost。

    qty 恢复: new_qty = holding.quantity - delta_qty。
    avg_cost 规则:
        - 删 sell entry (delta < 0): 保留原 avg_cost (avg-cost 会计下 sell 不改 avg)
        - 删 buy entry (delta > 0) 且剩余 linked 里含 sell: 保留原 avg_cost
          (公式 init*init_cost + Σ(delta*unit_price) 对夹着 sell 的场景会把卖价
          当成本冲掉,给出荒谬值;需要 FIFO lots 才能真正重算,此处保守保留)
        - 删 buy entry 且剩余只有 buy/init: 用公式重算
    若 new_qty ≈ 0 且 init_qty ≈ 0 且删完没其他 linked entries → 删 holding。
    """
    h = conn.execute(
        "SELECT id, quantity, init_qty, init_cost, avg_cost FROM holdings WHERE id = ?",
        (holding_id,),
    ).fetchone()
    if h is None:
        return
    new_qty = h["quantity"] - delta_qty

    agg = conn.execute(
        """
        SELECT COALESCE(SUM(holding_delta_qty * holding_unit_price), 0) AS sum_cost,
               COUNT(*) AS cnt,
               COUNT(*) FILTER (WHERE holding_delta_qty < 0) AS sell_cnt
          FROM entries
         WHERE holding_ref_id = ? AND id != ?
               AND holding_delta_qty IS NOT NULL
        """,
        (holding_id, entry_id),
    ).fetchone()
    other_cost = agg["sum_cost"] or 0.0
    other_cnt = agg["cnt"] or 0
    other_has_sell = (agg["sell_cnt"] or 0) > 0

    init_qty = h["init_qty"] or 0.0
    init_cost = h["init_cost"] or 0.0

    if new_qty <= 1e-9 and abs(init_qty) < 1e-9 and other_cnt == 0:
        conn.execute("DELETE FROM holdings WHERE id = ?", (holding_id,))
        return

    preserve_avg = delta_qty < 0 or (delta_qty > 0 and other_has_sell)
    if preserve_avg:
        new_avg_cost = h["avg_cost"]
    elif new_qty > 1e-9:
        new_avg_cost = (init_qty * init_cost + other_cost) / new_qty
    else:
        new_avg_cost = init_cost if init_cost else h["avg_cost"]

    now = int(time.time())
    conn.execute(
        "UPDATE holdings SET quantity = ?, avg_cost = ?, updated_at = ? WHERE id = ?",
        (max(new_qty, 0.0), new_avg_cost, now, holding_id),
    )

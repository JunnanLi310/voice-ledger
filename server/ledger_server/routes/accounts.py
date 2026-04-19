import datetime as _dt
import sqlite3
import time
import uuid
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Response
from pydantic import BaseModel, Field

from ..auth import require_auth
from ..db import get_conn
from ..models import AccountIn, AccountOut, AccountType, Currency, EntryOut, EntryType

router = APIRouter(prefix="/accounts", dependencies=[Depends(require_auth)])


def _row_to_account(row: sqlite3.Row) -> AccountOut:
    return AccountOut(
        id=row["id"],
        name=row["name"],
        type=row["type"],
        currency=row["currency"],
        initial_balance=row["initial_balance"],
        is_archived=bool(row["is_archived"]),
        created_at=row["created_at"],
        updated_at=row["updated_at"],
    )


# ---------------------------------------------------------------
# 余额计算 (M11 balance-adjust feature): 公式和 iOS LedgerStore.balance 对齐。
# 排除 status='failed' 和 suggested_category='trade_pending' 的 entry。
#
#   balance = initial_balance
#           - Σ(expense)  + Σ(income)
#           - Σ(transfer where account_id = X)       # 转出
#           + Σ(transfer where counter_account_id = X) # 转入
# ---------------------------------------------------------------
def _compute_cash_balance(conn: sqlite3.Connection, account_id: str) -> float:
    cur = conn.execute("SELECT initial_balance FROM accounts WHERE id = ?", (account_id,))
    row = cur.fetchone()
    if row is None:
        return 0.0
    initial = float(row["initial_balance"] or 0)

    exclude_sql = (
        " AND status != 'failed'"
        " AND COALESCE(suggested_category, '') != 'trade_pending'"
    )

    expense = conn.execute(
        f"SELECT COALESCE(SUM(amount), 0) FROM entries"
        f" WHERE type = 'expense' AND account_id = ?{exclude_sql}",
        (account_id,),
    ).fetchone()[0]
    income = conn.execute(
        f"SELECT COALESCE(SUM(amount), 0) FROM entries"
        f" WHERE type = 'income' AND account_id = ?{exclude_sql}",
        (account_id,),
    ).fetchone()[0]
    transfer_out = conn.execute(
        f"SELECT COALESCE(SUM(amount), 0) FROM entries"
        f" WHERE type = 'transfer' AND account_id = ?{exclude_sql}",
        (account_id,),
    ).fetchone()[0]
    transfer_in = conn.execute(
        f"SELECT COALESCE(SUM(amount), 0) FROM entries"
        f" WHERE type = 'transfer' AND counter_account_id = ?{exclude_sql}",
        (account_id,),
    ).fetchone()[0]

    return initial - float(expense) + float(income) - float(transfer_out) + float(transfer_in)


class _AccountPatch(BaseModel):
    name: Optional[str] = Field(default=None, min_length=1, max_length=64)
    type: Optional[AccountType] = None
    currency: Optional[Currency] = None
    initial_balance: Optional[float] = None
    is_archived: Optional[bool] = None


class _AdjustBalanceRequest(BaseModel):
    target_balance: float
    note: Optional[str] = Field(default=None, max_length=200)


class _AdjustBalanceResponse(BaseModel):
    account: AccountOut
    entry_created: Optional[EntryOut] = None


@router.post("", response_model=AccountOut)
def create_account(payload: AccountIn, conn: sqlite3.Connection = Depends(get_conn)) -> AccountOut:
    # metal 账户是纯持仓容器,价值由 holdings.quantity × 最新金价计算,
    # 不承载任何 CNY 现金流。禁止 initial_balance 非零,避免污染账户余额展示。
    if payload.type == "metal" and (payload.initial_balance or 0) != 0:
        raise HTTPException(
            422, detail="metal account initial_balance must be 0 (use /holdings/init for existing grams)"
        )
    now = int(time.time())
    aid = str(uuid.uuid4())
    try:
        conn.execute(
            "INSERT INTO accounts (id, name, type, currency, initial_balance, is_archived, created_at, updated_at)"
            " VALUES (?,?,?,?,?,?,?,?)",
            (aid, payload.name, payload.type, payload.currency,
             payload.initial_balance, int(payload.is_archived), now, now),
        )
    except sqlite3.IntegrityError as e:
        if "UNIQUE" in str(e).upper():
            raise HTTPException(409, detail=f"account name exists: {payload.name}")
        raise
    return AccountOut(
        id=aid, name=payload.name, type=payload.type, currency=payload.currency,
        initial_balance=payload.initial_balance, is_archived=payload.is_archived,
        created_at=now, updated_at=now,
    )


@router.get("", response_model=list[AccountOut])
def list_accounts(conn: sqlite3.Connection = Depends(get_conn)) -> list[AccountOut]:
    cur = conn.execute("SELECT * FROM accounts ORDER BY created_at ASC")
    return [_row_to_account(r) for r in cur.fetchall()]


@router.patch("/{account_id}", response_model=AccountOut)
def update_account(
    account_id: str,
    payload: _AccountPatch,
    conn: sqlite3.Connection = Depends(get_conn),
) -> AccountOut:
    cur = conn.execute("SELECT * FROM accounts WHERE id = ?", (account_id,))
    row = cur.fetchone()
    if row is None:
        raise HTTPException(404, detail="account not found")

    # metal 账户禁止 PATCH 出非零 initial_balance (无论原类型是什么,新类型变成 metal 也算)。
    effective_type = payload.type if payload.type is not None else row["type"]
    effective_initial = (
        payload.initial_balance if payload.initial_balance is not None else row["initial_balance"]
    )
    if effective_type == "metal" and (effective_initial or 0) != 0:
        raise HTTPException(
            422, detail="metal account initial_balance must be 0",
        )

    fields: list[str] = []
    values: list = []
    for k in ("name", "type", "currency", "initial_balance", "is_archived"):
        v = getattr(payload, k)
        if v is not None:
            if k == "is_archived":
                v = int(v)
            fields.append(f"{k} = ?")
            values.append(v)
    if not fields:
        return _row_to_account(row)

    now = int(time.time())
    fields.append("updated_at = ?")
    values.append(now)
    values.append(account_id)
    try:
        conn.execute(f"UPDATE accounts SET {', '.join(fields)} WHERE id = ?", values)
    except sqlite3.IntegrityError as e:
        if "UNIQUE" in str(e).upper():
            raise HTTPException(409, detail="account name conflict")
        raise
    cur = conn.execute("SELECT * FROM accounts WHERE id = ?", (account_id,))
    return _row_to_account(cur.fetchone())


@router.post("/{account_id}/adjust-balance", response_model=_AdjustBalanceResponse)
def adjust_balance(
    account_id: str,
    payload: _AdjustBalanceRequest,
    conn: sqlite3.Connection = Depends(get_conn),
) -> _AdjustBalanceResponse:
    """对账：把账户现金余额直接设到 target_balance，自动插入一条 '余额调整' entry。

    - 支持 cash/bank/payment/credit/investment；metal 硬拒 (cashBalance 恒 0)。
    - diff == 0 时不插 entry，返回 entry_created=null。
    - note 为空时用 '对账 YYYY-MM-DD HH:mm' (Asia/Shanghai) 作为默认值。
    """
    row = conn.execute("SELECT * FROM accounts WHERE id = ?", (account_id,)).fetchone()
    if row is None:
        raise HTTPException(404, detail="account not found")

    if row["type"] == "metal":
        raise HTTPException(422, detail="cannot adjust metal account balance")

    account = _row_to_account(row)
    currency: str = row["currency"]

    current = _compute_cash_balance(conn, account_id)
    diff = payload.target_balance - current

    if abs(diff) < 1e-9:
        return _AdjustBalanceResponse(account=account, entry_created=None)

    entry_type: EntryType = "income" if diff > 0 else "expense"
    cat_row = conn.execute(
        "SELECT id FROM categories WHERE name = ? AND kind = ?",
        ("余额调整", entry_type),
    ).fetchone()
    if cat_row is None:
        raise HTTPException(
            422,
            detail="category '余额调整' not seeded; POST /categories/seed_defaults first",
        )
    category_id = cat_row["id"]

    eid = str(uuid.uuid4())
    now = int(time.time())
    if payload.note and payload.note.strip():
        note = payload.note.strip()
    else:
        try:
            tz = _dt.timezone(_dt.timedelta(hours=8))
            ts = _dt.datetime.fromtimestamp(now, tz=tz)
            note = f"对账 {ts.strftime('%Y-%m-%d %H:%M')}"
        except Exception:
            note = f"对账 {now}"

    amount = abs(diff)
    fx_rate = 1.0 if currency == "CNY" else None
    conn.execute(
        "INSERT INTO entries ("
        " id, type, amount, currency, account_id, counter_account_id, category_id,"
        " merchant, note, occurred_at, created_at, status, source,"
        " suggested_category, raw_text, llm_meta, fx_rate_to_base, holding_ref_id"
        ") VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        (
            eid, entry_type, amount, currency, account_id, None, category_id,
            None, note, now, now, "confirmed", "manual",
            None, None, '{"source":"balance_adjust"}', fx_rate, None,
        ),
    )

    from .entries import _row_to_entry, _ENTRY_COLUMNS
    entry_row = conn.execute(
        f"SELECT {_ENTRY_COLUMNS} FROM entries WHERE id = ?", (eid,)
    ).fetchone()
    new_entry = _row_to_entry(entry_row)

    conn.execute("UPDATE accounts SET updated_at = ? WHERE id = ?", (now, account_id))
    updated_row = conn.execute("SELECT * FROM accounts WHERE id = ?", (account_id,)).fetchone()
    updated_account = _row_to_account(updated_row)

    return _AdjustBalanceResponse(account=updated_account, entry_created=new_entry)


@router.delete("/{account_id}", status_code=204)
def delete_account(account_id: str, conn: sqlite3.Connection = Depends(get_conn)) -> Response:
    """级联硬删：先删所有引用该账户的 entries（作为 account_id 或 counter_account_id），再删账户本身。

    对 trade-linked entries (holding_ref_id + holding_delta_qty) 逐条调 _reverse_holding_for_entry
    先反扣 holding qty + 重算 avg_cost,避免 M10 D 之后删"现金账户"时对端持仓账户的 holding 状态漂移。
    若 holding 恰好在被删账户里,FK ON DELETE CASCADE 会顺带清掉 — 先反扣无害(对被即将 cascade
    的 holding 做 UPDATE 只是多写一次)。
    """
    cur = conn.execute("SELECT 1 FROM accounts WHERE id = ?", (account_id,))
    if cur.fetchone() is None:
        raise HTTPException(404, detail="account not found")

    from .entries import _reverse_holding_for_entry

    to_delete = conn.execute(
        "SELECT id, holding_ref_id, holding_delta_qty FROM entries"
        " WHERE account_id = ? OR counter_account_id = ?",
        (account_id, account_id),
    ).fetchall()
    for e in to_delete:
        hid = e["holding_ref_id"]
        delta = e["holding_delta_qty"]
        if hid and delta is not None:
            _reverse_holding_for_entry(
                conn, holding_id=hid, entry_id=e["id"], delta_qty=delta,
            )
        conn.execute("DELETE FROM entries WHERE id = ?", (e["id"],))

    conn.execute("DELETE FROM accounts WHERE id = ?", (account_id,))
    return Response(status_code=204)

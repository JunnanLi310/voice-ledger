"""M10 B: 一次性 backfill 历史 buy/sell entries 的 holding_delta_qty / holding_unit_price,
并给 holdings 表补 init_qty / init_cost。

调用场景:init_db 跑完 schema migration 后立即调用。idempotent:已经有 delta_qty 的行跳过。

解析规则:buy_holding / sell_holding 写的 note 格式固定
  "买入 {name} {qty} 股 @ {price} {currency}..."
  "卖出 {name} {qty} 股 @ {price} {currency}..."

解析不到的行 (人工编辑过、或老 schema) 跳过并 warn;不 backfill 的 entries 删除时会走老
"整体删 holding" 路径 (M8 ④ 逻辑)。
"""
from __future__ import annotations

import re
import sqlite3
from typing import Optional


_BUY_NOTE = re.compile(r"^买入\s+\S+\s+([0-9]+(?:\.[0-9]+)?)\s+股\s+@\s+([0-9]+(?:\.[0-9]+)?)")
_SELL_NOTE = re.compile(r"^卖出\s+\S+\s+([0-9]+(?:\.[0-9]+)?)\s+股\s+@\s+([0-9]+(?:\.[0-9]+)?)")


def _parse_note(note: Optional[str]) -> tuple[Optional[float], Optional[float], Optional[str]]:
    """返回 (quantity, unit_price, action) 或 (None, None, None) 如果解析失败。
    action ∈ {'buy', 'sell'}。"""
    if not note:
        return None, None, None
    m = _BUY_NOTE.match(note)
    if m:
        return float(m.group(1)), float(m.group(2)), "buy"
    m = _SELL_NOTE.match(note)
    if m:
        return float(m.group(1)), float(m.group(2)), "sell"
    return None, None, None


def backfill_entries(conn: sqlite3.Connection) -> int:
    """给所有 holding_ref_id 非空且 delta_qty 为 null 的 entries,从 note 解析 qty/price。
    返回 backfilled 行数。"""
    rows = conn.execute(
        """
        SELECT id, note, type, holding_ref_id, holding_delta_qty
          FROM entries
         WHERE holding_ref_id IS NOT NULL
           AND holding_delta_qty IS NULL
        """
    ).fetchall()
    n = 0
    for r in rows:
        qty, price, action = _parse_note(r["note"])
        if qty is None or price is None:
            continue
        # buy entry = type expense + buy note; sell entry = type income + sell note
        # sign by action:buy 正,sell 负
        delta = qty if action == "buy" else -qty
        conn.execute(
            "UPDATE entries SET holding_delta_qty = ?, holding_unit_price = ? WHERE id = ?",
            (delta, price, r["id"]),
        )
        n += 1
    return n


def backfill_holdings_init(conn: sqlite3.Connection) -> int:
    """给每个 holding 计算 init_qty / init_cost:
      init_qty  = current.quantity - Σ(linked entries.delta_qty) (已 backfill 过)
      init_cost = (current.quantity*current.avg_cost - Σ(delta*unit_price)) / init_qty
                  若 init_qty ≈ 0,写 init_cost = NULL
    仅对 init_qty 为 NULL 的 holdings 做 (idempotent)。
    返回处理行数。"""
    rows = conn.execute(
        "SELECT id, quantity, avg_cost, init_qty FROM holdings WHERE init_qty IS NULL"
    ).fetchall()
    n = 0
    for h in rows:
        linked = conn.execute(
            """
            SELECT COALESCE(SUM(holding_delta_qty), 0) AS sum_delta,
                   COALESCE(SUM(holding_delta_qty * holding_unit_price), 0) AS sum_cost
              FROM entries
             WHERE holding_ref_id = ?
               AND holding_delta_qty IS NOT NULL
            """,
            (h["id"],),
        ).fetchone()
        init_qty = h["quantity"] - linked["sum_delta"]
        if abs(init_qty) < 1e-9:
            init_cost = None
            init_qty = 0.0
        else:
            init_cost_total = h["quantity"] * h["avg_cost"] - linked["sum_cost"]
            init_cost = init_cost_total / init_qty if init_qty > 0 else None
            # 数值稳定:负成本不可能,钳回 avg_cost
            if init_cost is not None and init_cost < 0:
                init_cost = h["avg_cost"]
        conn.execute(
            "UPDATE holdings SET init_qty = ?, init_cost = ? WHERE id = ?",
            (init_qty, init_cost, h["id"]),
        )
        n += 1
    return n


def run_backfill(db_path: str) -> dict:
    """init_db 调一次。返回 {'entries_filled': N, 'holdings_init_filled': M}。"""
    from .db import connect
    conn = connect(db_path)
    try:
        e = backfill_entries(conn)
        h = backfill_holdings_init(conn)
        return {"entries_filled": e, "holdings_init_filled": h}
    finally:
        conn.close()

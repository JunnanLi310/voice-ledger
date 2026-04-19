"""CSV 导出。GET /export/csv 返回所有 entries（按发生时间倒序）。

字段：id / occurred_at (ISO8601) / type / account / counter_account / category /
amount / currency / fx_rate / amount_cny (折算后) / merchant / note / status / source。

可选时间筛选 since / until（unix epoch 秒）。auth 同其他路由。
"""
from __future__ import annotations

import csv
import io
import sqlite3
from datetime import datetime, timezone, timedelta
from typing import Optional

from fastapi import APIRouter, Depends, Response

from ..auth import require_auth
from ..db import get_conn

router = APIRouter(prefix="/export", dependencies=[Depends(require_auth)])

_HEADERS = [
    "id", "occurred_at", "type", "account", "counter_account", "category",
    "amount", "currency", "fx_rate", "amount_cny", "merchant", "note",
    "status", "source",
]

# 上海时区,导出后 Excel 打开符合作者直觉
_SH_TZ = timezone(timedelta(hours=8))


@router.get("/csv")
def export_csv(
    since: int = 0,
    until: Optional[int] = None,
    conn: sqlite3.Connection = Depends(get_conn),
) -> Response:
    until_clause = ""
    params: tuple = (since,)
    if until is not None:
        until_clause = " AND e.occurred_at <= ?"
        params = (since, until)

    rows = conn.execute(
        f"""
        SELECT e.id, e.type, e.amount, e.currency, e.fx_rate_to_base,
               e.merchant, e.note, e.occurred_at, e.status, e.source,
               a.name  AS account_name,
               ca.name AS counter_account_name,
               c.name  AS category_name
        FROM entries e
        LEFT JOIN accounts   a  ON e.account_id          = a.id
        LEFT JOIN accounts   ca ON e.counter_account_id  = ca.id
        LEFT JOIN categories c  ON e.category_id         = c.id
        WHERE e.occurred_at >= ?{until_clause}
        ORDER BY e.occurred_at DESC
        """,
        params,
    ).fetchall()

    buf = io.StringIO()
    # \ufeff BOM 让 Excel 正确识别 UTF-8 中文
    buf.write("\ufeff")
    w = csv.writer(buf)
    w.writerow(_HEADERS)
    for r in rows:
        fx = r["fx_rate_to_base"]
        amt_cny = r["amount"] * (fx if fx is not None else 1.0)
        iso = datetime.fromtimestamp(r["occurred_at"], tz=_SH_TZ).isoformat()
        w.writerow([
            r["id"],
            iso,
            r["type"],
            r["account_name"] or "",
            r["counter_account_name"] or "",
            r["category_name"] or "",
            f"{r['amount']:.2f}",
            r["currency"],
            f"{fx:.6f}" if fx is not None else "",
            f"{amt_cny:.2f}",
            r["merchant"] or "",
            r["note"] or "",
            r["status"],
            r["source"],
        ])

    body = buf.getvalue()
    fname = f"voice-ledger-{datetime.now(tz=_SH_TZ).strftime('%Y%m%d-%H%M%S')}.csv"
    return Response(
        content=body,
        media_type="text/csv; charset=utf-8",
        headers={"Content-Disposition": f'attachment; filename="{fname}"'},
    )

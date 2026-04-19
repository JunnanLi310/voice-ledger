"""M5d: 股票行情 API。

- GET /stock-prices?symbols=AAPL,00700.HK → 最新价（每个 symbol 取最新一条）
- POST /stock-prices/refresh → 手动触发 stock_updater
"""
from __future__ import annotations

import sqlite3
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException

from ..auth import require_auth
from ..db import get_conn
from ..models import StockPriceOut

router = APIRouter(prefix="/stock-prices", dependencies=[Depends(require_auth)])


def _row_to_price(row: sqlite3.Row) -> StockPriceOut:
    return StockPriceOut(
        symbol=row["symbol"], price=row["price"], currency=row["currency"],
        change_pct=row["change_pct"], fetched_at=row["fetched_at"],
        source=row["source"],
    )


@router.get("", response_model=list[StockPriceOut])
def latest_prices(
    symbols: Optional[str] = None,
    conn: sqlite3.Connection = Depends(get_conn),
) -> list[StockPriceOut]:
    """按 symbol 取每个的最新一条。symbols 逗号分隔；不传则返回所有 symbol 的最新价。"""
    if symbols:
        symbol_list = [s.strip() for s in symbols.split(",") if s.strip()]
        if not symbol_list:
            return []
        placeholders = ",".join(["?"] * len(symbol_list))
        rows = conn.execute(
            f"""
            SELECT s.* FROM stock_prices s
            WHERE s.symbol IN ({placeholders})
              AND s.fetched_at = (
                  SELECT MAX(fetched_at) FROM stock_prices
                  WHERE symbol = s.symbol
              )
            ORDER BY s.symbol
            """,
            tuple(symbol_list),
        ).fetchall()
    else:
        rows = conn.execute(
            """
            SELECT s.* FROM stock_prices s
            WHERE s.fetched_at = (
                SELECT MAX(fetched_at) FROM stock_prices WHERE symbol = s.symbol
            )
            ORDER BY s.symbol
            """
        ).fetchall()
    return [_row_to_price(r) for r in rows]


@router.post("/refresh")
def refresh_prices(conn: sqlite3.Connection = Depends(get_conn)) -> dict:
    """手动触发一次股价更新：对 holdings 表里所有 symbol 拉最新价。
    测试时如果 stock_updater 不可用，返回 {"updated": 0, "error": "..."}。
    """
    from ..stock_updater import update_prices_for_holdings
    try:
        count = update_prices_for_holdings(conn)
        return {"updated": count}
    except Exception as e:
        return {"updated": 0, "error": str(e)}

"""FX 查询业务逻辑。处理 CNY 快路径 + 就近回落。"""
from __future__ import annotations

import sqlite3

from .repository import FXRepository

SUPPORTED_QUOTES = {"USD", "HKD", "SGD", "JPY", "KRW", "EUR"}
BASE_CURRENCY = "CNY"


class FXService:
    def __init__(self, repo: FXRepository) -> None:
        self._repo = repo

    def get_rate_for_entry(
        self,
        conn: sqlite3.Connection,
        *,
        currency: str,
        occurred_at: int,
    ) -> tuple[float, int] | None:
        """
        返回 (rate, rate_fetched_at) 或 None。
        rate 语义："1 unit `currency` = rate 单位 CNY"。
        """
        if currency == BASE_CURRENCY:
            return (1.0, occurred_at)
        if currency not in SUPPORTED_QUOTES:
            return None

        # 1. 首选：≤ occurred_at 的最新
        at_or_before = self._repo.rate_at_or_before(conn, BASE_CURRENCY, currency, occurred_at)
        if at_or_before is not None:
            return at_or_before

        # 2. 回落：库里最新一条（就算它在 occurred_at 之后）
        latest_map = self._repo.latest_rates(conn, base=BASE_CURRENCY, quotes=[currency])
        return latest_map.get(currency)

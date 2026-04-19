"""fx_rates 表读写。不包含任何 HTTP / 业务规则,只有 SQL。"""
from __future__ import annotations

import sqlite3


class FXRepository:
    def upsert_rates(
        self,
        conn: sqlite3.Connection,
        *,
        base: str,
        rates: dict[str, float],
        fetched_at: int,
        source: str,
    ) -> None:
        rows = [(base, q, r, fetched_at, source) for q, r in rates.items()]
        conn.executemany(
            "INSERT OR REPLACE INTO fx_rates (base, quote, rate, fetched_at, source) "
            "VALUES (?,?,?,?,?)",
            rows,
        )

    def latest_rates(
        self,
        conn: sqlite3.Connection,
        *,
        base: str,
        quotes: list[str],
    ) -> dict[str, tuple[float, int] | None]:
        out: dict[str, tuple[float, int] | None] = {}
        for q in quotes:
            row = conn.execute(
                "SELECT rate, fetched_at FROM fx_rates "
                "WHERE base = ? AND quote = ? "
                "ORDER BY fetched_at DESC LIMIT 1",
                (base, q),
            ).fetchone()
            out[q] = (row["rate"], row["fetched_at"]) if row else None
        return out

    def rate_at_or_before(
        self,
        conn: sqlite3.Connection,
        base: str,
        quote: str,
        ts: int,
    ) -> tuple[float, int] | None:
        """返回 fetched_at <= ts 的最新一条。"""
        row = conn.execute(
            "SELECT rate, fetched_at FROM fx_rates "
            "WHERE base = ? AND quote = ? AND fetched_at <= ? "
            "ORDER BY fetched_at DESC LIMIT 1",
            (base, quote, ts),
        ).fetchone()
        return (row["rate"], row["fetched_at"]) if row else None

    def trend(
        self,
        conn: sqlite3.Connection,
        *,
        base: str,
        quote: str,
        since_ts: int,
        limit: int,
    ) -> list[tuple[float, int]]:
        cur = conn.execute(
            "SELECT rate, fetched_at FROM fx_rates "
            "WHERE base = ? AND quote = ? AND fetched_at >= ? "
            "ORDER BY fetched_at DESC LIMIT ?",
            (base, quote, since_ts, limit),
        )
        return [(r["rate"], r["fetched_at"]) for r in cur.fetchall()]

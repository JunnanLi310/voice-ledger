"""独立 CLI 入口：`python -m ledger_server.fx_updater`。

由 launchd（或 cron）每天触发一次,拉最新 5 个币种的汇率写入本地 SQLite。
"""
from __future__ import annotations

import argparse
import logging
import sys
import time
from typing import Any

from .config import get_settings
from .db import connect, init_db
from .fx.client import FrankfurterClient
from .fx.repository import FXRepository


SUPPORTED_QUOTES = ["USD", "HKD", "SGD", "JPY", "KRW", "EUR"]


def run_update(
    *,
    db_path: str,
    transport: Any = None,
    now_ts: int | None = None,
) -> int:
    """抓一次 + 写库。返回写入的 quote 数。"""
    init_db(db_path)
    with FrankfurterClient(transport=transport) as client:
        rates = client.fetch_latest(base="CNY", quotes=SUPPORTED_QUOTES)
    fetched_at = now_ts if now_ts is not None else int(time.time())

    conn = connect(db_path)
    try:
        repo = FXRepository()
        # explicit BEGIN/COMMIT so executemany is atomic under autocommit
        conn.execute("BEGIN")
        try:
            repo.upsert_rates(conn, base="CNY", rates=rates, fetched_at=fetched_at,
                              source="frankfurter")
            conn.execute("COMMIT")
        except Exception:
            conn.execute("ROLLBACK")
            raise
    finally:
        conn.close()
    return len(rates)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="voice-ledger FX rates updater")
    parser.add_argument("--db", default=None, help="overrides LEDGER_DB_PATH env")
    args = parser.parse_args(argv)

    logging.basicConfig(level=logging.INFO,
                        format="%(asctime)s %(levelname)s %(message)s")
    log = logging.getLogger("fx_updater")

    db_path = args.db or get_settings().db_path
    log.info("Updating FX rates in %s", db_path)
    try:
        n = run_update(db_path=db_path)
    except Exception as e:
        log.error("FX update failed: %s", e)
        return 1
    log.info("Wrote %d rates.", n)
    return 0


if __name__ == "__main__":
    sys.exit(main())

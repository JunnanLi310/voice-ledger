import sqlite3
import time

from fastapi import APIRouter, Depends, Query

from ..auth import require_auth
from ..db import get_conn
from ..fx.repository import FXRepository
from ..fx.service import SUPPORTED_QUOTES, BASE_CURRENCY

router = APIRouter(dependencies=[Depends(require_auth)])
_repo = FXRepository()


@router.get("/fx-rates/latest")
def fx_latest(conn: sqlite3.Connection = Depends(get_conn)) -> dict:
    quotes = sorted(SUPPORTED_QUOTES)
    latest = _repo.latest_rates(conn, base=BASE_CURRENCY, quotes=quotes)
    return {
        "base": BASE_CURRENCY,
        "rates": [
            {
                "quote": q,
                "rate": latest[q][0] if latest[q] else None,
                "fetched_at": latest[q][1] if latest[q] else None,
            }
            for q in quotes
        ],
    }


@router.post("/fx-rates/refresh")
def fx_refresh() -> dict:
    """手动触发一次 Frankfurter 抓取并写库。返回 {updated: N} 或 {updated: 0, error: "..."}。
    替代 launchd 定时任务：用户在 App 下滑刷新时调一次。
    """
    from ..config import get_settings
    from ..fx_updater import run_update
    try:
        n = run_update(db_path=get_settings().db_path)
        return {"updated": n}
    except Exception as e:
        return {"updated": 0, "error": str(e)}


@router.get("/fx-rates")
def fx_trend(
    quote: str = Query(..., description="目标币种 USD/SGD/JPY/KRW/EUR"),
    days: int = Query(7, ge=1, le=365),
    conn: sqlite3.Connection = Depends(get_conn),
) -> dict:
    since = int(time.time()) - days * 86400
    samples = _repo.trend(conn, base=BASE_CURRENCY, quote=quote,
                          since_ts=since, limit=days * 2)
    return {
        "base": BASE_CURRENCY,
        "quote": quote,
        "samples": [{"rate": r, "fetched_at": t} for r, t in samples],
    }

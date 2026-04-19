import pytest
from ledger_server.db import init_db, connect
from ledger_server.fx.repository import FXRepository


@pytest.fixture
def conn(tmp_path):
    db = str(tmp_path / "t.db")
    init_db(db)
    c = connect(db)
    yield c
    c.close()


def test_upsert_and_latest(conn):
    repo = FXRepository()
    repo.upsert_rates(conn, base="CNY",
                      rates={"USD": 7.2, "EUR": 7.8},
                      fetched_at=1_000_000, source="frankfurter")
    # 更晚的一条覆盖不了（PK 含 fetched_at,追加）
    repo.upsert_rates(conn, base="CNY",
                      rates={"USD": 7.25},
                      fetched_at=1_000_100, source="frankfurter")

    latest = repo.latest_rates(conn, base="CNY", quotes=["USD", "EUR"])
    assert latest["USD"] == (7.25, 1_000_100)
    assert latest["EUR"] == (7.8, 1_000_000)


def test_latest_missing_quote_returns_none(conn):
    repo = FXRepository()
    repo.upsert_rates(conn, base="CNY", rates={"USD": 7.2},
                      fetched_at=1_000_000, source="frankfurter")
    latest = repo.latest_rates(conn, base="CNY", quotes=["USD", "JPY"])
    assert latest["USD"] == (7.2, 1_000_000)
    assert latest["JPY"] is None


def test_rate_at_or_before_picks_closest_prior(conn):
    repo = FXRepository()
    for ts, r in [(1000, 7.0), (2000, 7.1), (3000, 7.2)]:
        repo.upsert_rates(conn, base="CNY", rates={"USD": r},
                          fetched_at=ts, source="frankfurter")

    assert repo.rate_at_or_before(conn, "CNY", "USD", 500) is None
    assert repo.rate_at_or_before(conn, "CNY", "USD", 1500) == (7.0, 1000)
    assert repo.rate_at_or_before(conn, "CNY", "USD", 2500) == (7.1, 2000)
    assert repo.rate_at_or_before(conn, "CNY", "USD", 9999) == (7.2, 3000)


def test_trend_returns_desc_by_time(conn):
    repo = FXRepository()
    for ts, r in [(1000, 7.0), (2000, 7.1), (3000, 7.2), (4000, 7.3)]:
        repo.upsert_rates(conn, base="CNY", rates={"USD": r},
                          fetched_at=ts, source="frankfurter")
    trend = repo.trend(conn, base="CNY", quote="USD", since_ts=0, limit=10)
    assert [t[0] for t in trend] == [7.3, 7.2, 7.1, 7.0]
    # since_ts 过滤
    trend2 = repo.trend(conn, base="CNY", quote="USD", since_ts=2500, limit=10)
    assert [t[0] for t in trend2] == [7.3, 7.2]

import pytest
from ledger_server.db import init_db, connect
from ledger_server.fx.repository import FXRepository
from ledger_server.fx.service import FXService


@pytest.fixture
def conn(tmp_path):
    db = str(tmp_path / "t.db")
    init_db(db)
    c = connect(db)
    yield c


def test_cny_returns_one(conn):
    svc = FXService(repo=FXRepository())
    rate, ts = svc.get_rate_for_entry(conn, currency="CNY", occurred_at=1234567890)
    assert rate == 1.0
    assert ts == 1234567890


def test_non_cny_picks_at_or_before(conn):
    repo = FXRepository()
    repo.upsert_rates(conn, base="CNY", rates={"USD": 7.0},
                      fetched_at=1_000_000, source="frankfurter")
    repo.upsert_rates(conn, base="CNY", rates={"USD": 7.5},
                      fetched_at=2_000_000, source="frankfurter")
    svc = FXService(repo=repo)
    rate, ts = svc.get_rate_for_entry(conn, currency="USD", occurred_at=1_500_000)
    assert rate == 7.0
    assert ts == 1_000_000


def test_non_cny_falls_back_to_most_recent_if_older_unavailable(conn):
    repo = FXRepository()
    repo.upsert_rates(conn, base="CNY", rates={"USD": 7.2},
                      fetched_at=2_000_000, source="frankfurter")
    svc = FXService(repo=repo)
    # occurred_at 比所有 fetched_at 早
    result = svc.get_rate_for_entry(conn, currency="USD", occurred_at=1_000_000)
    assert result is not None
    rate, _ts = result
    assert rate == 7.2


def test_non_cny_returns_none_if_no_rates_at_all(conn):
    svc = FXService(repo=FXRepository())
    assert svc.get_rate_for_entry(conn, currency="USD", occurred_at=1_000_000) is None


def test_unsupported_currency_returns_none(conn):
    svc = FXService(repo=FXRepository())
    assert svc.get_rate_for_entry(conn, currency="BTC", occurred_at=1_000_000) is None

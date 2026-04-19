import pytest
import httpx
from ledger_server.db import init_db, connect
from ledger_server.fx.repository import FXRepository
from ledger_server.fx_updater import run_update


def _mock_transport(rates_body: dict, status: int = 200):
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(status, json=rates_body)
    return httpx.MockTransport(handler)


def test_run_update_writes_all_supported_currencies(tmp_path):
    db = str(tmp_path / "t.db")
    init_db(db)
    transport = _mock_transport({
        "amount": 1.0, "base": "CNY", "date": "2026-04-16",
        "rates": {"USD": 0.139, "HKD": 1.085, "SGD": 0.186, "JPY": 20.5, "KRW": 192.0, "EUR": 0.128},
    })
    written = run_update(db_path=db, transport=transport, now_ts=1_776_000_000)
    assert written == 6  # M5d+M5e: USD/HKD/SGD/JPY/KRW/EUR

    conn = connect(db)
    repo = FXRepository()
    latest = repo.latest_rates(conn, base="CNY", quotes=["USD", "HKD", "SGD", "JPY", "KRW", "EUR"])
    assert all(v is not None for v in latest.values())
    assert abs(latest["USD"][0] - 7.194) < 0.01
    assert latest["USD"][1] == 1_776_000_000


def test_run_update_raises_on_http_error(tmp_path):
    db = str(tmp_path / "t.db")
    init_db(db)
    transport = _mock_transport({}, status=500)
    with pytest.raises(Exception):
        run_update(db_path=db, transport=transport, now_ts=0)


def test_run_update_rolls_back_on_repo_failure(tmp_path, monkeypatch):
    """If upsert_rates dies mid-batch, no partial state survives."""
    from ledger_server import fx_updater
    from ledger_server.fx.repository import FXRepository

    db = str(tmp_path / "t.db")
    init_db(db)
    transport = _mock_transport({
        "amount": 1.0, "base": "CNY", "date": "x",
        "rates": {"USD": 0.139, "HKD": 1.085, "SGD": 0.186, "JPY": 20.5, "KRW": 192.0, "EUR": 0.128},
    })

    # Patch FXRepository.upsert_rates to fail
    original = FXRepository.upsert_rates
    def boom(self, conn, **kw):
        # Issue one row successfully, then fail (simulating partial-row disk error)
        conn.execute(
            "INSERT OR REPLACE INTO fx_rates (base, quote, rate, fetched_at, source) VALUES (?,?,?,?,?)",
            ("CNY", "USD", 7.2, 123, "frankfurter"),
        )
        raise RuntimeError("simulated disk failure mid-batch")
    monkeypatch.setattr(FXRepository, "upsert_rates", boom)

    try:
        with pytest.raises(RuntimeError):
            fx_updater.run_update(db_path=db, transport=transport, now_ts=123)
    finally:
        monkeypatch.setattr(FXRepository, "upsert_rates", original)

    # Verify no rows committed (rollback worked)
    conn = connect(db)
    count = conn.execute("SELECT COUNT(*) FROM fx_rates").fetchone()[0]
    conn.close()
    assert count == 0, f"expected rollback, found {count} rows"

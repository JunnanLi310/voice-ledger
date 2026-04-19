from fastapi.testclient import TestClient

from ledger_server.fx.repository import FXRepository


def _client(env_setup, auth_token):
    from ledger_server.app import create_app
    c = TestClient(create_app())
    c.headers.update({"X-Auth-Token": auth_token})
    return c


def _seed_rates(env_setup):
    """直接往 DB 写一批；端点测试不走 Frankfurter。

    Note: timestamps are kept "recent" (within the last day) so the trend
    endpoint's `since = now - days*86400` window catches them.
    """
    import time
    from ledger_server.config import get_settings
    from ledger_server.db import connect, init_db
    init_db(get_settings().db_path)
    conn = connect(get_settings().db_path)
    repo = FXRepository()
    base_ts = int(time.time()) - 3600  # 1 hour ago
    repo.upsert_rates(conn, base="CNY",
                      rates={"USD": 7.0, "EUR": 7.8, "JPY": 0.049},
                      fetched_at=base_ts, source="frankfurter")
    repo.upsert_rates(conn, base="CNY",
                      rates={"USD": 7.2},
                      fetched_at=base_ts + 60, source="frankfurter")
    conn.close()
    return base_ts


def test_fx_latest_returns_all_quotes(env_setup, auth_token):
    base_ts = _seed_rates(env_setup)
    c = _client(env_setup, auth_token)
    r = c.get("/fx-rates/latest")
    assert r.status_code == 200
    body = r.json()
    assert body["base"] == "CNY"
    rates = {e["quote"]: e for e in body["rates"]}
    assert rates["USD"]["rate"] == 7.2
    assert rates["USD"]["fetched_at"] == base_ts + 60
    assert rates["EUR"]["rate"] == 7.8
    # 没数据的币种返回 null
    assert rates["SGD"]["rate"] is None


def test_fx_trend_respects_days(env_setup, auth_token):
    _seed_rates(env_setup)
    c = _client(env_setup, auth_token)
    # 查 USD 趋势,过去 100 万秒（since = 1_100_000 - 1_000_000 = 100_000；两条样本都算在内）
    r = c.get("/fx-rates?quote=USD&days=365")
    assert r.status_code == 200
    body = r.json()
    assert body["base"] == "CNY"
    assert body["quote"] == "USD"
    assert len(body["samples"]) == 2
    assert body["samples"][0]["rate"] == 7.2


def test_fx_trend_missing_quote_returns_422(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    r = c.get("/fx-rates")
    assert r.status_code == 422


def test_fx_latest_without_auth_rejected(env_setup):
    from ledger_server.app import create_app
    c = TestClient(create_app())
    r = c.get("/fx-rates/latest")
    assert r.status_code == 401


def test_fx_refresh_calls_run_update(env_setup, auth_token, monkeypatch):
    """POST /fx-rates/refresh 触发 fx_updater.run_update,返回写入条数。"""
    calls = {"n": 0}

    def fake_run_update(*, db_path):
        calls["n"] += 1
        return 6

    monkeypatch.setattr("ledger_server.fx_updater.run_update", fake_run_update)
    c = _client(env_setup, auth_token)
    r = c.post("/fx-rates/refresh")
    assert r.status_code == 200
    assert r.json() == {"updated": 6}
    assert calls["n"] == 1


def test_fx_refresh_swallows_network_errors(env_setup, auth_token, monkeypatch):
    """Frankfurter 挂掉/无网时 endpoint 返回 200 + error,不抛 500。"""
    def boom(*, db_path):
        raise RuntimeError("network down")

    monkeypatch.setattr("ledger_server.fx_updater.run_update", boom)
    c = _client(env_setup, auth_token)
    r = c.post("/fx-rates/refresh")
    assert r.status_code == 200
    body = r.json()
    assert body["updated"] == 0
    assert "network down" in body["error"]


def test_fx_refresh_without_auth_rejected(env_setup):
    from ledger_server.app import create_app
    c = TestClient(create_app())
    r = c.post("/fx-rates/refresh")
    assert r.status_code == 401

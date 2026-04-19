"""M5d: stock_updater 测试。用注入式 fetcher，不真连网。"""
from ledger_server.db import connect, init_db
from ledger_server.stock_updater import update_prices_for_holdings, PriceQuote


def test_update_prices_writes_stock_prices_row(env_setup, auth_token):
    # 准备 holding
    from fastapi.testclient import TestClient
    from ledger_server.app import create_app
    c = TestClient(create_app())
    c.headers.update({"X-Auth-Token": auth_token})
    acct = c.post("/accounts", json={"name": "IBKR", "type": "investment", "currency": "USD"}).json()["id"]
    c.post("/categories/seed_defaults")
    c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL",
        "quantity": 10, "price": 200, "currency": "USD", "market": "us",
    })

    # 注入 fake fetcher
    def fake_fetcher(symbol, market):
        return PriceQuote(
            symbol=symbol, price=215.0, currency="USD",
            change_pct=7.5, source="fake",
        )

    from ledger_server.config import get_settings
    conn = connect(get_settings().db_path)
    try:
        count = update_prices_for_holdings(conn, fetcher=fake_fetcher)
    finally:
        conn.close()
    assert count == 1

    # 验证 stock_prices 表被写入
    rows = c.get("/stock-prices").json()
    assert len(rows) == 1
    assert rows[0]["symbol"] == "AAPL"
    assert rows[0]["price"] == 215.0
    assert rows[0]["change_pct"] == 7.5


def test_update_prices_skips_failed_symbols(env_setup, auth_token):
    from fastapi.testclient import TestClient
    from ledger_server.app import create_app
    c = TestClient(create_app())
    c.headers.update({"X-Auth-Token": auth_token})
    acct = c.post("/accounts", json={"name": "IBKR", "type": "investment", "currency": "USD"}).json()["id"]
    c.post("/categories/seed_defaults")
    c.post("/holdings/buy", json={"account_id": acct, "symbol": "AAPL", "quantity": 10, "price": 200, "currency": "USD", "market": "us"})
    c.post("/holdings/buy", json={"account_id": acct, "symbol": "UNKNOWN", "quantity": 5, "price": 50, "currency": "USD", "market": "us"})

    def fake_fetcher(symbol, market):
        if symbol == "UNKNOWN":
            raise RuntimeError("no data")
        return PriceQuote(symbol=symbol, price=210.0, currency="USD", change_pct=5.0, source="fake")

    from ledger_server.config import get_settings
    conn = connect(get_settings().db_path)
    try:
        count = update_prices_for_holdings(conn, fetcher=fake_fetcher)
    finally:
        conn.close()
    assert count == 1  # 只有 AAPL 成功


def test_sge_gold_fetcher_parses_sina_response(monkeypatch):
    """M8 ⑦: AU9999 走 SGE 现货 fetcher,解析 sina gds_AU9999 响应。"""
    from ledger_server import stock_updater

    class FakeResp:
        @property
        def content(self):
            # gbk 编码: var hq_str_gds_AU9999="1060.50,0,1060.50,1070.00,1070.00,1051.00,21:43:40,1053.00,..."
            text = ('var hq_str_gds_AU9999="1060.50,0,1060.50,1070.00,1070.00,1051.00,'
                    '21:43:40,1053.00,1055.00,1784,20.00,24.00,2026-04-17,沪金99";')
            return text.encode("gbk")

    def fake_get(url, **kw):
        assert "gds_AU9999" in url
        return FakeResp()

    # requests is imported lazily inside _fetch_sge_gold; patch the module attribute
    import requests
    monkeypatch.setattr(requests, "get", fake_get)

    quote = stock_updater._fetch_sge_gold("AU9999")
    assert quote is not None
    assert quote.symbol == "AU9999"
    assert quote.currency == "CNY"
    assert quote.source == "sina-sge"
    assert abs(quote.price - 1060.50) < 0.01
    # 涨跌 = (1060.50 - 1053.00) / 1053.00 ≈ 0.71%
    assert quote.change_pct is not None
    assert abs(quote.change_pct - 0.7122) < 0.01


def test_default_fetcher_routes_au9999_to_sge(monkeypatch):
    """default_fetcher 看到 symbol=AU9999 直接路由到 _fetch_sge_gold,不走标准 sina 路径。"""
    from ledger_server import stock_updater
    called = {"sge": False, "sina": False}

    def fake_sge(sym):
        called["sge"] = True
        return stock_updater.PriceQuote(
            symbol=sym, price=1066.0, currency="CNY",
            change_pct=0.5, source="sina-sge",
        )

    def fake_sina(sym, market):
        called["sina"] = True
        return None

    monkeypatch.setattr(stock_updater, "_fetch_sge_gold", fake_sge)
    monkeypatch.setattr(stock_updater, "_fetch_with_sina", fake_sina)

    q = stock_updater.default_fetcher("AU9999", "cn")
    assert q is not None
    assert q.symbol == "AU9999"
    assert called["sge"] is True
    assert called["sina"] is False


def test_refresh_endpoint_handles_missing_deps(env_setup, auth_token):
    """如果 yfinance 没装,refresh endpoint 应返回 error 字段而非 500。"""
    from fastapi.testclient import TestClient
    from ledger_server.app import create_app
    c = TestClient(create_app())
    c.headers.update({"X-Auth-Token": auth_token})
    acct = c.post("/accounts", json={"name": "IBKR", "type": "investment", "currency": "USD"}).json()["id"]
    c.post("/categories/seed_defaults")
    c.post("/holdings/buy", json={"account_id": acct, "symbol": "AAPL", "quantity": 10, "price": 200, "currency": "USD", "market": "us"})

    # 这个 test 不 mock,可能 yfinance 装了也可能没装;只要 endpoint 返回 200 不崩就行
    r = c.post("/stock-prices/refresh")
    assert r.status_code == 200
    body = r.json()
    assert "updated" in body

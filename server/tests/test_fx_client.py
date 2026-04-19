import pytest
import httpx
from ledger_server.fx.client import FrankfurterClient, FXClientError


def _mock_response(json_body: dict, status: int = 200):
    """Return an httpx.MockTransport handler that always returns the given JSON."""
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(status, json=json_body)
    return httpx.MockTransport(handler)


def test_fetch_latest_parses_rates_and_inverts_to_quote_per_base():
    # Frankfurter: 1 CNY = 0.139 USD → 我们存 "1 USD = 7.194 CNY"
    transport = _mock_response({
        "amount": 1.0,
        "base": "CNY",
        "date": "2026-04-16",
        "rates": {"USD": 0.139, "SGD": 0.186, "JPY": 20.5, "KRW": 192.0, "EUR": 0.128},
    })
    client = FrankfurterClient(transport=transport)
    rates = client.fetch_latest(base="CNY", quotes=["USD", "SGD", "JPY", "KRW", "EUR"])
    assert set(rates.keys()) == {"USD", "SGD", "JPY", "KRW", "EUR"}
    assert abs(rates["USD"] - 1/0.139) < 0.001
    assert abs(rates["JPY"] - 1/20.5) < 0.001


def test_fetch_latest_raises_on_non_2xx():
    transport = _mock_response({"error": "bad"}, status=500)
    client = FrankfurterClient(transport=transport)
    with pytest.raises(FXClientError):
        client.fetch_latest(base="CNY", quotes=["USD"])


def test_fetch_latest_raises_on_missing_quote():
    transport = _mock_response({
        "amount": 1.0, "base": "CNY", "date": "x",
        "rates": {"USD": 0.1}  # 缺 SGD
    })
    client = FrankfurterClient(transport=transport)
    with pytest.raises(FXClientError):
        client.fetch_latest(base="CNY", quotes=["USD", "SGD"])


def test_fetch_latest_handles_zero_rate_defensively():
    # Frankfurter 理论上不会返回 0,但防御性检查
    transport = _mock_response({
        "amount": 1.0, "base": "CNY", "date": "x",
        "rates": {"USD": 0.0}
    })
    client = FrankfurterClient(transport=transport)
    with pytest.raises(FXClientError):
        client.fetch_latest(base="CNY", quotes=["USD"])


def _mock_raw_response(raw_text: str, status: int = 200):
    """Return a MockTransport that emits a raw text body (allows NaN/Inf in JSON)."""
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            status,
            content=raw_text.encode("utf-8"),
            headers={"content-type": "application/json"},
        )
    return httpx.MockTransport(handler)


def test_fetch_latest_rejects_nan():
    # Python's json module accepts non-strict NaN by default on decode
    transport = _mock_raw_response(
        '{"amount":1.0,"base":"CNY","date":"x","rates":{"USD":NaN}}'
    )
    client = FrankfurterClient(transport=transport)
    with pytest.raises(FXClientError):
        client.fetch_latest(base="CNY", quotes=["USD"])


def test_fetch_latest_rejects_inf():
    transport = _mock_raw_response(
        '{"amount":1.0,"base":"CNY","date":"x","rates":{"USD":Infinity}}'
    )
    client = FrankfurterClient(transport=transport)
    with pytest.raises(FXClientError):
        client.fetch_latest(base="CNY", quotes=["USD"])

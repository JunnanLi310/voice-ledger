import pytest
from fastapi.testclient import TestClient
from ledger_server.db import connect
from ledger_server.fx.repository import FXRepository


def _client(env_setup, auth_token):
    from ledger_server.app import create_app
    c = TestClient(create_app())
    c.headers.update({"X-Auth-Token": auth_token})
    return c


def _seed_usd_rate(env_setup, rate: float = 7.2, fetched_at: int = 1_000_000):
    from ledger_server.config import get_settings
    conn = connect(get_settings().db_path)
    FXRepository().upsert_rates(conn, base="CNY", rates={"USD": rate},
                                 fetched_at=fetched_at, source="frankfurter")
    conn.close()


def _seed(c):
    a = c.post("/accounts", json={"name": "IBKR", "type": "investment", "currency": "USD"}).json()["id"]
    cat = c.post("/categories", json={"name": "投资", "kind": "expense"}).json()["id"]
    return a, cat


def test_manual_entry_usd_attaches_fx_rate(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    # seed AFTER create_app so init_db has run
    _seed_usd_rate(env_setup, rate=7.2, fetched_at=1_700_000_000)
    a, cat = _seed(c)
    r = c.post("/entries/manual", json={
        "type": "expense", "amount": 100.0, "currency": "USD",
        "account_id": a, "category_id": cat,
        "occurred_at": 1_800_000_000,
    })
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["amount"] == 100.0
    assert body["currency"] == "USD"
    assert body["fx_rate_to_base"] == 7.2
    assert body["status"] == "confirmed"


def test_manual_entry_usd_without_any_rate_goes_pending_review(env_setup, auth_token):
    # 无 FX 数据
    c = _client(env_setup, auth_token)
    a, cat = _seed(c)
    r = c.post("/entries/manual", json={
        "type": "expense", "amount": 100.0, "currency": "USD",
        "account_id": a, "category_id": cat,
        "occurred_at": 1_800_000_000,
    })
    assert r.status_code == 200
    body = r.json()
    assert body["status"] == "pending_review"
    assert body["fx_rate_to_base"] is None


def test_patch_currency_recomputes_fx_rate(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    _seed_usd_rate(env_setup, rate=7.5, fetched_at=1_500_000_000)

    # Create a CNY entry on a CNY account
    a_cny = c.post("/accounts", json={"name": "招行", "type": "bank", "currency": "CNY"}).json()["id"]
    a_usd = c.post("/accounts", json={"name": "IBKR", "type": "investment", "currency": "USD"}).json()["id"]
    cat = c.post("/categories", json={"name": "餐饮", "kind": "expense"}).json()["id"]
    eid = c.post("/entries/manual", json={
        "type": "expense", "amount": 35, "currency": "CNY",
        "account_id": a_cny, "category_id": cat, "occurred_at": 1_800_000_000,
    }).json()["id"]

    # Patch to USD + matching account — fx_rate_to_base should recompute to 7.5
    r = c.patch(f"/entries/{eid}", json={"currency": "USD", "account_id": a_usd})
    assert r.status_code == 200
    body = r.json()
    assert body["currency"] == "USD"
    assert body["account_id"] == a_usd
    assert body["fx_rate_to_base"] == 7.5


def test_patch_currency_to_missing_fx_sets_null(env_setup, auth_token):
    # No FX data
    c = _client(env_setup, auth_token)
    a_cny = c.post("/accounts", json={"name": "招行", "type": "bank", "currency": "CNY"}).json()["id"]
    a_jpy = c.post("/accounts", json={"name": "三菱UFJ", "type": "bank", "currency": "JPY"}).json()["id"]
    cat = c.post("/categories", json={"name": "餐饮", "kind": "expense"}).json()["id"]
    eid = c.post("/entries/manual", json={
        "type": "expense", "amount": 35, "currency": "CNY",
        "account_id": a_cny, "category_id": cat, "occurred_at": 1_800_000_000,
    }).json()["id"]

    r = c.patch(f"/entries/{eid}", json={"currency": "JPY", "account_id": a_jpy})
    assert r.status_code == 200
    body = r.json()
    assert body["currency"] == "JPY"
    assert body["account_id"] == a_jpy
    assert body["fx_rate_to_base"] is None


def test_patch_currency_mismatch_account_returns_422(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    a_cny = c.post("/accounts", json={"name": "招行", "type": "bank", "currency": "CNY"}).json()["id"]
    cat = c.post("/categories", json={"name": "餐饮", "kind": "expense"}).json()["id"]
    eid = c.post("/entries/manual", json={
        "type": "expense", "amount": 35, "currency": "CNY",
        "account_id": a_cny, "category_id": cat, "occurred_at": 1_800_000_000,
    }).json()["id"]

    r = c.patch(f"/entries/{eid}", json={"currency": "USD"})
    assert r.status_code == 422
    assert "does not match account currency" in r.json()["detail"]


def test_patch_non_currency_fields_does_not_recompute_fx(env_setup, auth_token):
    # Seed a CNY entry; patch merchant only; fx_rate_to_base stays 1.0
    c = _client(env_setup, auth_token)
    a = c.post("/accounts", json={"name": "支付宝", "type": "payment"}).json()["id"]
    cat = c.post("/categories", json={"name": "餐饮", "kind": "expense"}).json()["id"]
    eid = c.post("/entries/manual", json={
        "type": "expense", "amount": 35, "currency": "CNY",
        "account_id": a, "category_id": cat, "occurred_at": 1_800_000_000,
    }).json()["id"]

    r = c.patch(f"/entries/{eid}", json={"merchant": "星巴克"})
    assert r.status_code == 200
    body = r.json()
    assert body["fx_rate_to_base"] == 1.0  # unchanged
    assert body["merchant"] == "星巴克"

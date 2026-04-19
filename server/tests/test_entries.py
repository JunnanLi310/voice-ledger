from fastapi.testclient import TestClient


def _client(env_setup, auth_token):
    from ledger_server.app import create_app
    c = TestClient(create_app())
    c.headers.update({"X-Auth-Token": auth_token})
    return c


def _seed_account(c, name="支付宝", type_="payment"):
    return c.post("/accounts", json={"name": name, "type": type_, "currency": "CNY"}).json()["id"]


def _seed_category(c, name="餐饮", kind="expense"):
    return c.post("/categories", json={"name": name, "kind": kind}).json()["id"]


def test_create_manual_expense(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    a = _seed_account(c)
    cat = _seed_category(c)
    r = c.post("/entries/manual", json={
        "type": "expense", "amount": 35.0, "currency": "CNY",
        "account_id": a, "category_id": cat,
        "occurred_at": 1700000000,
        "merchant": "星巴克", "note": "早咖啡",
    })
    assert r.status_code == 200
    body = r.json()
    assert body["amount"] == 35.0
    assert body["status"] == "confirmed"
    assert body["source"] == "manual"


def test_create_transfer_needs_counter(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    a1 = _seed_account(c, "支付宝", "payment")
    a2 = _seed_account(c, "招行", "bank")
    r = c.post("/entries/manual", json={
        "type": "transfer", "amount": 100.0, "currency": "CNY",
        "account_id": a1, "counter_account_id": a2,
        "occurred_at": 1700000000,
    })
    assert r.status_code == 200


def test_transfer_forbids_category(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    a1 = _seed_account(c, "a1")
    a2 = _seed_account(c, "a2", "bank")
    cat = _seed_category(c)
    r = c.post("/entries/manual", json={
        "type": "transfer", "amount": 100, "currency": "CNY",
        "account_id": a1, "counter_account_id": a2,
        "category_id": cat, "occurred_at": 1700000000,
    })
    assert r.status_code == 422  # pydantic validation error


def test_expense_requires_category(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    a = _seed_account(c)
    r = c.post("/entries/manual", json={
        "type": "expense", "amount": 10, "currency": "CNY",
        "account_id": a, "occurred_at": 1700000000,
    })
    assert r.status_code == 422


def test_unknown_account_returns_404(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    cat = _seed_category(c)
    r = c.post("/entries/manual", json={
        "type": "expense", "amount": 10, "currency": "CNY",
        "account_id": "does-not-exist", "category_id": cat,
        "occurred_at": 1700000000,
    })
    assert r.status_code == 404


def test_list_entries_paginated(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    a = _seed_account(c)
    cat = _seed_category(c)
    for i in range(3):
        c.post("/entries/manual", json={
            "type": "expense", "amount": 10 + i, "currency": "CNY",
            "account_id": a, "category_id": cat, "occurred_at": 1700000000 + i,
        })

    r = c.get("/entries?since=0&limit=10")
    assert r.status_code == 200
    assert len(r.json()) == 3

    r2 = c.get("/entries?since=0&limit=2")
    assert len(r2.json()) == 2


def test_patch_entry_amount(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    a = _seed_account(c)
    cat = _seed_category(c)
    eid = c.post("/entries/manual", json={
        "type": "expense", "amount": 10, "currency": "CNY",
        "account_id": a, "category_id": cat, "occurred_at": 1700000000,
    }).json()["id"]
    r = c.patch(f"/entries/{eid}", json={"amount": 99.5, "note": "改过"})
    assert r.status_code == 200
    assert r.json()["amount"] == 99.5
    assert r.json()["note"] == "改过"


def test_non_cny_without_fx_lands_pending_review(env_setup, auth_token):
    """M4a: USD/SGD/JPY/etc. 不再被拒；无 FX 数据时 entry 入库为 pending_review。"""
    c = _client(env_setup, auth_token)
    a = _seed_account(c)
    cat = _seed_category(c)
    r = c.post("/entries/manual", json={
        "type": "expense", "amount": 10, "currency": "USD",
        "account_id": a, "category_id": cat, "occurred_at": 1700000000,
    })
    assert r.status_code == 200
    body = r.json()
    assert body["status"] == "pending_review"
    assert body["fx_rate_to_base"] is None


def test_delete_entry(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    a = _seed_account(c)
    cat = _seed_category(c)
    eid = c.post("/entries/manual", json={
        "type": "expense", "amount": 10, "currency": "CNY",
        "account_id": a, "category_id": cat, "occurred_at": 1700000000,
    }).json()["id"]
    r = c.delete(f"/entries/{eid}")
    assert r.status_code == 204
    r2 = c.get("/entries?since=0")
    assert r2.json() == []

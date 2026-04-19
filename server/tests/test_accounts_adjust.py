from fastapi.testclient import TestClient


def _client(env_setup, auth_token):
    """复用 test_accounts.py 的 client pattern；TestClient 不跑 lifespan，
    所以需要手动 POST /categories/seed_defaults 建立默认分类。"""
    from ledger_server.app import create_app
    app = create_app()
    c = TestClient(app)
    c.headers.update({"X-Auth-Token": auth_token})
    c.post("/categories/seed_defaults")
    return c


def _make_account(c, name="现金", type_="cash", initial_balance=1000.0):
    r = c.post("/accounts", json={
        "name": name, "type": type_, "currency": "CNY",
        "initial_balance": initial_balance,
    })
    assert r.status_code == 200, r.text
    return r.json()["id"]


def test_adjust_positive_diff_creates_income_entry(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    aid = _make_account(c, initial_balance=1000.0)

    r = c.post(f"/accounts/{aid}/adjust-balance", json={"target_balance": 1200.0})
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["entry_created"] is not None
    e = body["entry_created"]
    assert e["type"] == "income"
    assert e["amount"] == 200.0
    assert e["account_id"] == aid
    assert e["currency"] == "CNY"
    assert e["status"] == "confirmed"
    assert e["source"] == "manual"
    assert e["llm_meta"] == '{"source":"balance_adjust"}'


def test_adjust_negative_diff_creates_expense_entry(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    aid = _make_account(c, initial_balance=1000.0)

    r = c.post(f"/accounts/{aid}/adjust-balance", json={"target_balance": 800.0})
    assert r.status_code == 200, r.text
    e = r.json()["entry_created"]
    assert e["type"] == "expense"
    assert e["amount"] == 200.0


def test_adjust_zero_diff_returns_null_entry(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    aid = _make_account(c, initial_balance=1000.0)

    r = c.post(f"/accounts/{aid}/adjust-balance", json={"target_balance": 1000.0})
    assert r.status_code == 200
    assert r.json()["entry_created"] is None

    r2 = c.get("/entries")
    assert len(r2.json()) == 0


def test_adjust_metal_returns_422(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    aid = _make_account(c, name="黄金", type_="metal", initial_balance=0.0)

    r = c.post(f"/accounts/{aid}/adjust-balance", json={"target_balance": 100.0})
    assert r.status_code == 422
    assert "metal" in r.json()["detail"].lower()


def test_adjust_unknown_account_returns_404(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    r = c.post("/accounts/does-not-exist/adjust-balance",
               json={"target_balance": 0.0})
    assert r.status_code == 404


def test_adjust_note_defaults_to_对账_timestamp(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    aid = _make_account(c, initial_balance=1000.0)

    r = c.post(f"/accounts/{aid}/adjust-balance", json={"target_balance": 1100.0})
    assert r.status_code == 200
    note = r.json()["entry_created"]["note"]
    assert note.startswith("对账 ")
    assert len(note) == len("对账 ") + len("2026-04-18 21:30")


def test_adjust_note_custom_overrides_default(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    aid = _make_account(c, initial_balance=1000.0)

    r = c.post(
        f"/accounts/{aid}/adjust-balance",
        json={"target_balance": 1050.0, "note": "券商 Q1 利息"},
    )
    assert r.status_code == 200
    assert r.json()["entry_created"]["note"] == "券商 Q1 利息"


def test_adjust_negative_target_allowed_for_credit(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    aid = _make_account(c, name="招行信用卡", type_="credit", initial_balance=0.0)

    r = c.post(f"/accounts/{aid}/adjust-balance", json={"target_balance": -500.0})
    assert r.status_code == 200, r.text
    e = r.json()["entry_created"]
    assert e["type"] == "expense"
    assert e["amount"] == 500.0


def test_adjust_after_entries_uses_current_balance(env_setup, auth_token):
    """cashBalance 包括 initial + entry 累计 (income/expense/transfer 都算)。
       先挂一笔 expense 100, current = 1000 - 100 = 900；target=1200 → diff=+300。"""
    c = _client(env_setup, auth_token)
    aid = _make_account(c, initial_balance=1000.0)
    cat = c.post("/categories", json={"name": "测试", "kind": "expense"}).json()["id"]
    c.post("/entries/manual", json={
        "type": "expense", "amount": 100.0, "currency": "CNY",
        "account_id": aid, "category_id": cat, "occurred_at": 1_800_000_000,
    })

    r = c.post(f"/accounts/{aid}/adjust-balance", json={"target_balance": 1200.0})
    assert r.status_code == 200, r.text
    e = r.json()["entry_created"]
    assert e["type"] == "income"
    assert e["amount"] == 300.0

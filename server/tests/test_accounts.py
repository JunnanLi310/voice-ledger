from fastapi.testclient import TestClient


def _client(env_setup, auth_token):
    from ledger_server.app import create_app
    app = create_app()
    c = TestClient(app)
    c.headers.update({"X-Auth-Token": auth_token})
    return c


def test_create_and_get_account(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    r = c.post("/accounts", json={"name": "支付宝", "type": "payment", "currency": "CNY"})
    assert r.status_code == 200
    body = r.json()
    assert body["name"] == "支付宝"
    assert body["id"]

    r2 = c.get("/accounts")
    assert r2.status_code == 200
    lst = r2.json()
    assert len(lst) == 1
    assert lst[0]["name"] == "支付宝"


def test_create_duplicate_name_returns_409(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    c.post("/accounts", json={"name": "支付宝", "type": "payment"})
    r = c.post("/accounts", json={"name": "支付宝", "type": "cash"})
    assert r.status_code == 409


def test_patch_account(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    rid = c.post("/accounts", json={"name": "微信", "type": "payment"}).json()["id"]
    r = c.patch(f"/accounts/{rid}", json={"initial_balance": 500.0})
    assert r.status_code == 200
    assert r.json()["initial_balance"] == 500.0


def test_patch_missing_returns_404(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    r = c.patch("/accounts/does-not-exist", json={"initial_balance": 10})
    assert r.status_code == 404


def test_unauthenticated_rejected(env_setup):
    from ledger_server.app import create_app
    c = TestClient(create_app())
    r = c.get("/accounts")
    assert r.status_code == 401


def test_delete_account_cascades_entries(env_setup, auth_token):
    """删账户级联删所有引用它的 entries（正向 + counter_account）。"""
    c = _client(env_setup, auth_token)
    a = c.post("/accounts", json={"name": "支付宝", "type": "payment"}).json()["id"]
    b = c.post("/accounts", json={"name": "招行", "type": "bank"}).json()["id"]
    cat = c.post("/categories", json={"name": "餐饮", "kind": "expense"}).json()["id"]

    # a 上挂 2 笔 expense
    for i in range(2):
        c.post("/entries/manual", json={
            "type": "expense", "amount": 10 + i, "currency": "CNY",
            "account_id": a, "category_id": cat, "occurred_at": 1_800_000_000,
        })
    # a → b 的转账 1 笔（a 作为 account_id）
    c.post("/entries/manual", json={
        "type": "transfer", "amount": 50, "currency": "CNY",
        "account_id": a, "counter_account_id": b, "occurred_at": 1_800_000_000,
    })
    # b → a 的转账 1 笔（a 作为 counter_account_id）
    c.post("/entries/manual", json={
        "type": "transfer", "amount": 20, "currency": "CNY",
        "account_id": b, "counter_account_id": a, "occurred_at": 1_800_000_000,
    })
    # b 独立的 1 笔（不应被删）
    c.post("/entries/manual", json={
        "type": "expense", "amount": 77, "currency": "CNY",
        "account_id": b, "category_id": cat, "occurred_at": 1_800_000_000,
    })

    # 共 5 笔
    assert len(c.get("/entries?since=0").json()) == 5

    # 删 a
    r = c.delete(f"/accounts/{a}")
    assert r.status_code == 204

    remaining = c.get("/entries?since=0").json()
    # 只剩 b 的独立那笔
    assert len(remaining) == 1
    assert remaining[0]["account_id"] == b
    assert remaining[0]["amount"] == 77

    # a 真的没了
    accounts = c.get("/accounts").json()
    assert all(x["id"] != a for x in accounts)
    assert any(x["id"] == b for x in accounts)


def test_delete_nonexistent_account_returns_404(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    r = c.delete("/accounts/does-not-exist")
    assert r.status_code == 404


def test_delete_account_leaves_unrelated_entries_alone(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    a = c.post("/accounts", json={"name": "支付宝", "type": "payment"}).json()["id"]
    b = c.post("/accounts", json={"name": "招行", "type": "bank"}).json()["id"]
    cat = c.post("/categories", json={"name": "餐饮", "kind": "expense"}).json()["id"]

    for _ in range(3):
        c.post("/entries/manual", json={
            "type": "expense", "amount": 10, "currency": "CNY",
            "account_id": b, "category_id": cat, "occurred_at": 1_800_000_000,
        })

    c.delete(f"/accounts/{a}")
    remaining = c.get("/entries?since=0").json()
    assert len(remaining) == 3


def test_create_metal_account_with_nonzero_initial_balance_rejected(env_setup, auth_token):
    """metal 账户是纯持仓容器,不承载 CNY 现金流 → initial_balance 必须为 0。"""
    c = _client(env_setup, auth_token)
    r = c.post("/accounts", json={
        "name": "黄金", "type": "metal", "currency": "CNY", "initial_balance": 7000.0,
    })
    assert r.status_code == 422
    assert "initial_balance" in r.json()["detail"]


def test_patch_metal_account_initial_balance_rejected(env_setup, auth_token):
    """已有 metal 账户 PATCH 不能把 initial_balance 改成非零。"""
    c = _client(env_setup, auth_token)
    aid = c.post("/accounts", json={"name": "黄金", "type": "metal", "currency": "CNY"}).json()["id"]
    r = c.patch(f"/accounts/{aid}", json={"initial_balance": 5000.0})
    assert r.status_code == 422


def test_create_metal_account_with_zero_initial_balance_ok(env_setup, auth_token):
    """metal 账户 initial_balance=0 (或省略, Pydantic default) 正常创建。"""
    c = _client(env_setup, auth_token)
    r = c.post("/accounts", json={"name": "黄金", "type": "metal", "currency": "CNY"})
    assert r.status_code == 200
    assert r.json()["initial_balance"] == 0

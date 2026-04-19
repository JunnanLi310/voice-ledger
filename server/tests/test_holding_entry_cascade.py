"""M8 ④: entry ↔ holding 联动测试。

验证：
- buy 创建 entry 时绑定 holding_ref_id
- sell 创建 entry 时不带 ref（保留卖出现金流即使 holding 没了）
- 删 buy entry：唯一关联 → 联带删 holding；多关联 → 只删 entry
- 删 holding：FK SET NULL → 关联 entries.holding_ref_id 变 NULL，entries 保留
"""
from __future__ import annotations

from fastapi.testclient import TestClient


def _client(env_setup, auth_token):
    from ledger_server.app import create_app
    c = TestClient(create_app())
    c.headers.update({"X-Auth-Token": auth_token})
    return c


def _setup_invest_account(c) -> str:
    return c.post("/accounts", json={"name": "IBKR", "type": "investment", "currency": "USD"}).json()["id"]


def test_buy_entry_carries_holding_ref(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    acct = _setup_invest_account(c)
    r = c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL", "quantity": 5, "price": 200,
        "currency": "USD", "market": "us",
    })
    assert r.status_code == 200
    body = r.json()
    assert body["holding"]["id"]
    assert body["entry"]["holding_ref_id"] == body["holding"]["id"]


def test_sell_entry_has_holding_ref_and_negative_delta(env_setup, auth_token):
    """M10 B: sell entry 绑定 holding_ref + 记 delta_qty 为负,
    让 delete sell entry 能对称恢复 holding quantity。"""
    c = _client(env_setup, auth_token)
    acct = _setup_invest_account(c)
    buy_body = c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL", "quantity": 10, "price": 100,
        "currency": "USD", "market": "us",
    }).json()
    hid = buy_body["holding"]["id"]
    r = c.post("/holdings/sell", json={
        "account_id": acct, "symbol": "AAPL", "quantity": 5, "price": 110,
        "currency": "USD", "market": "us",
    })
    assert r.status_code == 200
    assert r.json()["entry"]["holding_ref_id"] == hid


def test_delete_unique_buy_entry_cascades_holding(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    acct = _setup_invest_account(c)
    body = c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "TSLA", "quantity": 2, "price": 300,
        "currency": "USD", "market": "us",
    }).json()
    eid = body["entry"]["id"]
    hid = body["holding"]["id"]

    # 删唯一关联的 buy entry
    r = c.delete(f"/entries/{eid}")
    assert r.status_code == 204

    # holding 已被联带删
    holdings = c.get("/holdings", params={"account_id": acct}).json()
    assert all(h["id"] != hid for h in holdings)


def test_delete_one_of_many_buy_entries_keeps_holding(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    acct = _setup_invest_account(c)
    e1 = c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "MSFT", "quantity": 3, "price": 200,
        "currency": "USD", "market": "us",
    }).json()
    e2 = c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "MSFT", "quantity": 2, "price": 250,
        "currency": "USD", "market": "us",
    }).json()
    # 两次买入共用同一 holding（upsert）
    assert e1["holding"]["id"] == e2["holding"]["id"]
    hid = e1["holding"]["id"]

    # 删第一笔 buy entry：还有第二笔关联，holding 保留
    r = c.delete(f"/entries/{e1['entry']['id']}")
    assert r.status_code == 204

    holdings = c.get("/holdings", params={"account_id": acct}).json()
    assert any(h["id"] == hid for h in holdings), "holding 应保留（还有另一笔 buy 关联）"


def test_delete_holding_sets_entries_ref_null(env_setup, auth_token):
    """FK ON DELETE SET NULL: 删 holding 后,关联的 buy entries 仍存在但 holding_ref_id 变 NULL。"""
    c = _client(env_setup, auth_token)
    acct = _setup_invest_account(c)
    body = c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "NVDA", "quantity": 4, "price": 500,
        "currency": "USD", "market": "us",
    }).json()
    eid = body["entry"]["id"]
    hid = body["holding"]["id"]

    r = c.delete(f"/holdings/{hid}")
    assert r.status_code == 204

    # entry 还在
    entries = c.get("/entries", params={"limit": 1000}).json()
    found = next((e for e in entries if e["id"] == eid), None)
    assert found is not None, "buy entry 应保留（删 holding 不应删 entry，作为现金流历史）"
    assert found["holding_ref_id"] is None


def test_delete_manual_entry_unaffected_by_cascade(env_setup, auth_token):
    """普通 manual entry 没 holding_ref_id, 删时仍是 1 row 删除，不挂错。"""
    c = _client(env_setup, auth_token)
    acct = c.post("/accounts", json={"name": "招商", "type": "bank", "currency": "CNY"}).json()["id"]
    cat = c.post("/categories", json={"name": "餐饮", "kind": "expense"}).json()["id"]
    e = c.post("/entries/manual", json={
        "type": "expense", "amount": 35, "currency": "CNY",
        "account_id": acct, "category_id": cat, "occurred_at": 1_700_000_000,
    }).json()
    assert e["holding_ref_id"] is None

    r = c.delete(f"/entries/{e['id']}")
    assert r.status_code == 204


# M10 B: 精确反扣测试
# ----------------------------------------------------------------------------

def test_delete_buy_entry_reverses_holding_quantity_and_avg_cost(env_setup, auth_token):
    """用户报告场景:holding 有多笔 buy (加仓),删其中一笔应该精确扣掉那笔的数量
    + 重算 avg_cost,而不是"不动 holding"(老 M8 ④ bug → 凭空多出市值)。"""
    c = _client(env_setup, auth_token)
    acct = _setup_invest_account(c)
    # 第一笔:10 股 @ 100 → holding qty=10 avg_cost=100
    b1 = c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL", "quantity": 10, "price": 100,
        "currency": "USD", "market": "us",
    }).json()
    hid = b1["holding"]["id"]
    # 第二笔:5 股 @ 200 → holding qty=15 avg_cost=(10*100+5*200)/15 ≈ 133.33
    b2 = c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL", "quantity": 5, "price": 200,
        "currency": "USD", "market": "us",
    }).json()
    assert b2["holding"]["quantity"] == 15
    assert abs(b2["holding"]["avg_cost"] - (10 * 100 + 5 * 200) / 15) < 1e-6

    # 删第二笔 → holding 应 qty=10 avg_cost=100 (回到第一笔状态)
    r = c.delete(f"/entries/{b2['entry']['id']}")
    assert r.status_code == 204
    h_after = c.get("/holdings", params={"account_id": acct}).json()
    assert len(h_after) == 1
    assert h_after[0]["id"] == hid
    assert abs(h_after[0]["quantity"] - 10) < 1e-9
    assert abs(h_after[0]["avg_cost"] - 100) < 1e-6


def test_delete_sell_entry_restores_holding_quantity(env_setup, auth_token):
    """sell entry 现在也带 holding_ref + delta_qty (负数);删 sell entry 应恢复 holding qty。"""
    c = _client(env_setup, auth_token)
    acct = _setup_invest_account(c)
    buy = c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL", "quantity": 10, "price": 100,
        "currency": "USD", "market": "us",
    }).json()
    hid = buy["holding"]["id"]
    sell = c.post("/holdings/sell", json={
        "account_id": acct, "symbol": "AAPL", "quantity": 3, "price": 120,
        "currency": "USD", "market": "us",
    }).json()
    # 卖后 qty=7
    assert sell["holding"]["quantity"] == 7

    # 删 sell entry → qty 恢复到 10
    r = c.delete(f"/entries/{sell['entry']['id']}")
    assert r.status_code == 204
    h_after = c.get("/holdings", params={"account_id": acct}).json()
    assert len(h_after) == 1
    assert abs(h_after[0]["quantity"] - 10) < 1e-9


def test_delete_sell_all_then_delete_sell_entry_restores(env_setup, auth_token):
    """清仓后 holding 保留 qty=0;删 sell entry 应把 qty 恢复回来。"""
    c = _client(env_setup, auth_token)
    acct = _setup_invest_account(c)
    c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL", "quantity": 10, "price": 100,
        "currency": "USD", "market": "us",
    })
    sell = c.post("/holdings/sell", json={
        "account_id": acct, "symbol": "AAPL", "quantity": 10, "price": 120,
        "currency": "USD", "market": "us",
    }).json()
    # 清仓后 holding 行仍在 qty=0
    holdings = c.get("/holdings").json()
    assert len(holdings) == 1
    assert holdings[0]["quantity"] == 0

    # 删 sell entry → qty 恢复到 10
    c.delete(f"/entries/{sell['entry']['id']}")
    holdings = c.get("/holdings").json()
    assert abs(holdings[0]["quantity"] - 10) < 1e-9


def test_delete_last_buy_entry_with_init_keeps_holding_at_init(env_setup, auth_token):
    """init 3g + buy 2g → 5g;删 buy → 回到 init 的 3g (不删 holding,因为 init_qty > 0)。"""
    c = _client(env_setup, auth_token)
    acct = c.post("/accounts", json={"name": "黄金", "type": "metal", "currency": "CNY"}).json()["id"]
    cash = c.post("/accounts", json={"name": "支付宝", "type": "payment", "currency": "CNY"}).json()["id"]

    # init 3g @ 500
    c.post("/holdings/init", json={
        "account_id": acct, "symbol": "AU9999", "quantity": 3, "avg_cost": 500,
        "currency": "CNY", "market": "cn",
    })
    # buy 2g @ 600 → qty=5, avg_cost=(3*500+2*600)/5=540。metal 账户买入必须指定 cash_account_id。
    buy = c.post("/holdings/buy", json={
        "account_id": acct, "cash_account_id": cash,
        "symbol": "AU9999", "quantity": 2, "price": 600,
        "currency": "CNY", "market": "cn",
    }).json()
    assert buy["holding"]["quantity"] == 5

    # 删 buy entry → holding 应回到 init 的 3g @ 500
    c.delete(f"/entries/{buy['entry']['id']}")
    h = c.get("/holdings").json()
    assert len(h) == 1
    assert abs(h[0]["quantity"] - 3) < 1e-9
    assert abs(h[0]["avg_cost"] - 500) < 1e-6


def test_delete_only_buy_entry_no_init_deletes_holding(env_setup, auth_token):
    """没有 init 的 holding,删唯一 buy → holding 整个删掉。"""
    c = _client(env_setup, auth_token)
    acct = _setup_invest_account(c)
    buy = c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "TSLA", "quantity": 2, "price": 300,
        "currency": "USD", "market": "us",
    }).json()
    c.delete(f"/entries/{buy['entry']['id']}")
    h = c.get("/holdings").json()
    assert len(h) == 0

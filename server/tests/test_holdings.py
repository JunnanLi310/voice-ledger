"""M5d: 股票持仓 API 测试。"""
from fastapi.testclient import TestClient


def _client(env_setup, auth_token):
    from ledger_server.app import create_app
    c = TestClient(create_app())
    c.headers.update({"X-Auth-Token": auth_token})
    return c


def _seed(c):
    """准备一个 USD investment 账户 + 投资买入/卖出 分类。"""
    acct = c.post("/accounts", json={
        "name": "IBKR", "type": "investment", "currency": "USD",
    }).json()["id"]
    # seed 默认分类（含 投资买入/卖出）
    c.post("/categories/seed_defaults")
    return acct


def test_buy_creates_holding_and_expense_entry(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    acct = _seed(c)

    r = c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL",
        "quantity": 100, "price": 200,
        "currency": "USD", "market": "us",
    })
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["holding"]["symbol"] == "AAPL"
    assert body["holding"]["quantity"] == 100
    assert body["holding"]["avg_cost"] == 200
    assert body["entry"]["type"] == "expense"
    assert body["entry"]["amount"] == 20000.0
    assert body["entry"]["currency"] == "USD"
    assert body["entry"]["account_id"] == acct

    # 列表应有 1 条
    hs = c.get("/holdings").json()
    assert len(hs) == 1
    assert hs[0]["symbol"] == "AAPL"


def test_buy_twice_computes_weighted_avg_cost(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    acct = _seed(c)
    c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL",
        "quantity": 100, "price": 200, "currency": "USD", "market": "us",
    })
    c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL",
        "quantity": 50, "price": 230, "currency": "USD", "market": "us",
    })

    hs = c.get("/holdings").json()
    assert len(hs) == 1
    assert hs[0]["quantity"] == 150
    # (100*200 + 50*230) / 150 = 210
    assert abs(hs[0]["avg_cost"] - 210.0) < 0.01

    # 应该有两笔 expense entry
    entries = c.get("/entries?since=0").json()
    expense_count = sum(1 for e in entries if e["type"] == "expense")
    assert expense_count == 2


def test_sell_partial_reduces_quantity(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    acct = _seed(c)
    c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL",
        "quantity": 100, "price": 200, "currency": "USD", "market": "us",
    })

    r = c.post("/holdings/sell", json={
        "account_id": acct, "symbol": "AAPL",
        "quantity": 30, "price": 220, "currency": "USD", "market": "us",
    })
    assert r.status_code == 200
    body = r.json()
    assert body["holding"]["quantity"] == 70
    # 卖出产生 income entry
    assert body["entry"]["type"] == "income"
    assert body["entry"]["amount"] == 30 * 220


def test_sell_all_keeps_holding_at_zero(env_setup, auth_token):
    """M10 B: sell 到 qty=0 时 holding 行保留 (qty=0),响应里 holding 字段仍为 None
    (语义上已清仓),但 /holdings 能查到 qty=0 的那行 — delete sell entry 能恢复。"""
    c = _client(env_setup, auth_token)
    acct = _seed(c)
    c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL",
        "quantity": 100, "price": 200, "currency": "USD", "market": "us",
    })
    r = c.post("/holdings/sell", json={
        "account_id": acct, "symbol": "AAPL",
        "quantity": 100, "price": 220, "currency": "USD", "market": "us",
    })
    assert r.status_code == 200
    assert r.json()["holding"] is None
    # holding 行仍在 (qty=0),保留给 delete sell entry 反扣用
    holdings = c.get("/holdings").json()
    assert len(holdings) == 1
    assert holdings[0]["quantity"] == 0


def test_sell_more_than_holding_rejected(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    acct = _seed(c)
    c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL",
        "quantity": 10, "price": 200, "currency": "USD", "market": "us",
    })
    r = c.post("/holdings/sell", json={
        "account_id": acct, "symbol": "AAPL",
        "quantity": 20, "price": 200, "currency": "USD", "market": "us",
    })
    assert r.status_code == 422


def test_delete_account_cascades_holdings(env_setup, auth_token):
    """删账户时 FK ON DELETE CASCADE 要把 holdings 也删了。"""
    c = _client(env_setup, auth_token)
    acct = _seed(c)
    c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL",
        "quantity": 100, "price": 200, "currency": "USD", "market": "us",
    })
    # 删账户前有 1 条 holding
    assert len(c.get("/holdings").json()) == 1

    r = c.delete(f"/accounts/{acct}")
    assert r.status_code == 204
    # holding 也被连带删
    assert len(c.get("/holdings").json()) == 0


def test_patch_holding_manual_correction(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    acct = _seed(c)
    hid = c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL",
        "quantity": 100, "price": 200, "currency": "USD", "market": "us",
    }).json()["holding"]["id"]

    r = c.patch(f"/holdings/{hid}", json={"quantity": 80, "avg_cost": 195})
    assert r.status_code == 200
    body = r.json()
    assert body["quantity"] == 80
    assert body["avg_cost"] == 195


def test_delete_holding_endpoint(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    acct = _seed(c)
    hid = c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL",
        "quantity": 100, "price": 200, "currency": "USD", "market": "us",
    }).json()["holding"]["id"]

    r = c.delete(f"/holdings/{hid}")
    assert r.status_code == 204
    assert len(c.get("/holdings").json()) == 0


def test_list_holdings_filtered_by_account(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    acct1 = c.post("/accounts", json={"name": "IBKR", "type": "investment", "currency": "USD"}).json()["id"]
    acct2 = c.post("/accounts", json={"name": "老虎", "type": "investment", "currency": "USD"}).json()["id"]
    c.post("/categories/seed_defaults")

    c.post("/holdings/buy", json={"account_id": acct1, "symbol": "AAPL", "quantity": 10, "price": 200, "currency": "USD", "market": "us"})
    c.post("/holdings/buy", json={"account_id": acct2, "symbol": "TSLA", "quantity": 5, "price": 300, "currency": "USD", "market": "us"})

    assert len(c.get(f"/holdings?account_id={acct1}").json()) == 1
    assert len(c.get(f"/holdings?account_id={acct2}").json()) == 1
    assert len(c.get("/holdings").json()) == 2


# M8 ⑦ revised: /holdings/init —— 用户已持有的资产录入（不动现金、不创建 entry）

def test_init_holding_creates_without_entry(env_setup, auth_token):
    """初始化持仓不应该创建 expense entry,也不应扣账户现金。"""
    c = _client(env_setup, auth_token)
    acct = c.post("/accounts", json={
        "name": "黄金", "type": "metal", "currency": "CNY",
    }).json()["id"]

    r = c.post("/holdings/init", json={
        "account_id": acct, "symbol": "AU9999",
        "quantity": 5.0, "avg_cost": 1050.0,
        "currency": "CNY", "market": "cn",
        "name": "上金所 AU99.99",
    })
    assert r.status_code == 200
    body = r.json()
    assert body["symbol"] == "AU9999"
    assert body["quantity"] == 5.0
    assert body["avg_cost"] == 1050.0

    # 不应该有 entry
    entries = c.get("/entries", params={"limit": 100}).json()
    assert len(entries) == 0


def test_init_holding_overwrites_existing(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    acct = c.post("/accounts", json={"name": "黄金", "type": "metal", "currency": "CNY"}).json()["id"]
    c.post("/holdings/init", json={
        "account_id": acct, "symbol": "AU9999",
        "quantity": 5.0, "avg_cost": 1050.0, "currency": "CNY", "market": "cn",
    })
    # 二次 init: 重置 quantity / avg_cost
    r = c.post("/holdings/init", json={
        "account_id": acct, "symbol": "AU9999",
        "quantity": 8.0, "avg_cost": 1100.0, "currency": "CNY", "market": "cn",
    })
    assert r.status_code == 200
    h = r.json()
    assert h["quantity"] == 8.0
    assert h["avg_cost"] == 1100.0
    # 仍只有一条 holding
    assert len(c.get(f"/holdings?account_id={acct}").json()) == 1


def test_init_holding_unknown_account_404(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    r = c.post("/holdings/init", json={
        "account_id": "no-such-id", "symbol": "AU9999",
        "quantity": 5, "avg_cost": 1050, "currency": "CNY", "market": "cn",
    })
    assert r.status_code == 404


def test_buy_metal_without_cash_account_rejected(env_setup, auth_token):
    """metal 账户 buy 不传 cash_account_id (或传自己) → 422, 不该让 entry 挂回 metal 账户。"""
    c = _client(env_setup, auth_token)
    gold = c.post("/accounts", json={"name": "黄金", "type": "metal", "currency": "CNY"}).json()["id"]
    r = c.post("/holdings/buy", json={
        "account_id": gold, "symbol": "AU9999",
        "quantity": 5, "price": 600, "currency": "CNY", "market": "cn",
    })
    assert r.status_code == 422
    assert "cash_account_id" in r.json()["detail"]


def test_sell_metal_without_cash_account_rejected(env_setup, auth_token):
    """metal 账户 sell 同样要求不同 cash_account_id。"""
    c = _client(env_setup, auth_token)
    gold = c.post("/accounts", json={"name": "黄金", "type": "metal", "currency": "CNY"}).json()["id"]
    alipay = c.post("/accounts", json={"name": "支付宝", "type": "payment", "currency": "CNY"}).json()["id"]
    # 先 init 一笔持仓, 不走 buy (init 无 cash 限制)
    c.post("/holdings/init", json={
        "account_id": gold, "symbol": "AU9999",
        "quantity": 5, "avg_cost": 600, "currency": "CNY", "market": "cn",
    })
    # 不传 cash_account_id → 自动回退到 metal 账户本身 → 422
    r = c.post("/holdings/sell", json={
        "account_id": gold, "symbol": "AU9999",
        "quantity": 2, "price": 650, "currency": "CNY", "market": "cn",
    })
    assert r.status_code == 422
    # 传 cash_account_id = 支付宝 → 成功, holding -2 克, 支付宝 +1300
    r = c.post("/holdings/sell", json={
        "account_id": gold, "cash_account_id": alipay, "symbol": "AU9999",
        "quantity": 2, "price": 650, "currency": "CNY", "market": "cn",
    })
    assert r.status_code == 200
    body = r.json()
    assert body["holding"]["quantity"] == 3
    assert body["entry"]["account_id"] == alipay
    assert body["entry"]["amount"] == 1300


def test_buy_metal_with_distinct_cash_account_succeeds(env_setup, auth_token):
    """metal 账户 buy 传不同 cash_account_id → holding 挂 metal, entry 挂 cash。
    黄金账户不应留下任何 entry (balance 污染 0)。"""
    c = _client(env_setup, auth_token)
    gold = c.post("/accounts", json={"name": "黄金", "type": "metal", "currency": "CNY"}).json()["id"]
    alipay = c.post("/accounts", json={"name": "支付宝", "type": "payment", "currency": "CNY"}).json()["id"]
    r = c.post("/holdings/buy", json={
        "account_id": gold, "cash_account_id": alipay, "symbol": "AU9999",
        "quantity": 5, "price": 600, "currency": "CNY", "market": "cn",
    })
    assert r.status_code == 200
    body = r.json()
    assert body["holding"]["account_id"] == gold
    assert body["holding"]["quantity"] == 5
    assert body["entry"]["account_id"] == alipay
    assert body["entry"]["amount"] == 3000
    # 黄金账户应该没有任何 entry
    entries_in_gold = [
        e for e in c.get("/entries", params={"limit": 100}).json()
        if e.get("account_id") == gold
    ]
    assert entries_in_gold == []


def test_buy_holding_normalizes_cn_stock_symbol(env_setup, auth_token):
    """LLM/客户端传裸代码 "513100" (market=cn, 6 位数字) → server 规范化成 513100.SS
    写入 holding, 避免和 stock_prices 表里的 .SS 后缀形式对不上。"""
    c = _client(env_setup, auth_token)
    acct = c.post("/accounts", json={"name": "国金证券", "type": "investment", "currency": "CNY"}).json()["id"]
    r = c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "513100",
        "quantity": 2700, "price": 1.86, "currency": "CNY", "market": "cn",
    })
    assert r.status_code == 200
    assert r.json()["holding"]["symbol"] == "513100.SS"


def test_buy_holding_preserves_us_and_gold_symbols(env_setup, auth_token):
    """AAPL (字母), AU9999 (金属), 513100.SS (已带后缀) 不应被规范化改动。"""
    c = _client(env_setup, auth_token)
    brokerage = c.post("/accounts", json={"name": "IBKR", "type": "investment", "currency": "USD"}).json()["id"]
    gold = c.post("/accounts", json={"name": "黄金", "type": "metal", "currency": "CNY"}).json()["id"]
    alipay = c.post("/accounts", json={"name": "支付宝", "type": "payment", "currency": "CNY"}).json()["id"]

    r1 = c.post("/holdings/buy", json={
        "account_id": brokerage, "symbol": "AAPL",
        "quantity": 10, "price": 200, "currency": "USD", "market": "us",
    })
    # FX 可能触发 pending_review (无 USD 汇率),但 symbol 应原样写入
    assert r1.status_code == 200
    assert r1.json()["holding"]["symbol"] == "AAPL"

    r2 = c.post("/holdings/buy", json={
        "account_id": gold, "cash_account_id": alipay, "symbol": "AU9999",
        "quantity": 5, "price": 600, "currency": "CNY", "market": "cn",
    })
    assert r2.json()["holding"]["symbol"] == "AU9999"


def test_buy_holding_normalizes_shenzhen_stock(env_setup, auth_token):
    """深市 0/2/3 开头 → .SZ"""
    c = _client(env_setup, auth_token)
    acct = c.post("/accounts", json={"name": "国金证券", "type": "investment", "currency": "CNY"}).json()["id"]
    for sym, expected in [("000858", "000858.SZ"), ("300750", "300750.SZ")]:
        r = c.post("/holdings/buy", json={
            "account_id": acct, "symbol": sym,
            "quantity": 100, "price": 10, "currency": "CNY", "market": "cn",
        })
        assert r.json()["holding"]["symbol"] == expected

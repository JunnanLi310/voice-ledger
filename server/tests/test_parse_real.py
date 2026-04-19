import json
from fastapi.testclient import TestClient

from ledger_server.llm.mlx_runner import FakeLLMRunner
from ledger_server.llm.service import LLMService


def _client_with_runner(env_setup, auth_token, runner):
    """构造带自定义 LLM runner 的 TestClient。"""
    from ledger_server.app import create_app
    app = create_app()
    app.state.llm_service = LLMService(runner=runner)
    c = TestClient(app)
    c.headers.update({"X-Auth-Token": auth_token})
    return c


def _seed(c):
    acc_alipay = c.post("/accounts", json={"name": "支付宝", "type": "payment"}).json()["id"]
    acc_cmb = c.post("/accounts", json={"name": "招行储蓄卡", "type": "bank"}).json()["id"]
    cat_food = c.post("/categories", json={"name": "餐饮", "kind": "expense"}).json()["id"]
    return {"alipay": acc_alipay, "cmb": acc_cmb, "food": cat_food}


def _wrap(*entries):
    """把单笔 dict 包成 {"entries": [...]} 的 JSON 字符串。"""
    return json.dumps({"entries": list(entries)})


def test_parse_happy_path_expense(env_setup, auth_token):
    runner = FakeLLMRunner(default_response=_wrap({
        "type": "expense", "amount": 35.0, "currency": "CNY",
        "account": "支付宝", "category": "餐饮", "merchant": "星巴克",
        "occurred_at": "2026-04-15T10:00:00+08:00",
    }))
    c = _client_with_runner(env_setup, auth_token, runner)
    ids = _seed(c)

    r = c.post("/parse", json={
        "text": "今天在星巴克花了35块支付宝",
        "now_ts": 1776249600, "tz": "Asia/Shanghai",
    })
    assert r.status_code == 200, r.text
    body = r.json()
    assert "entries" in body and len(body["entries"]) == 1
    e = body["entries"][0]
    assert e["type"] == "expense"
    assert e["amount"] == 35.0
    assert e["account_id"] == ids["alipay"]
    assert e["category_id"] == ids["food"]
    assert e["status"] == "confirmed"
    assert e["source"] == "voice"
    assert e["raw_text"] == "今天在星巴克花了35块支付宝"
    assert e["fx_rate_to_base"] == 1.0

    listing = c.get("/entries?since=0").json()
    assert len(listing) == 1
    assert listing[0]["id"] == e["id"]


def test_parse_unknown_account_goes_pending_review(env_setup, auth_token):
    runner = FakeLLMRunner(default_response=_wrap({
        "type": "expense", "amount": 10, "currency": "CNY",
        "account": "不存在的账户", "category": "餐饮",
        "occurred_at": "2026-04-15T10:00:00+08:00",
    }))
    c = _client_with_runner(env_setup, auth_token, runner)
    _seed(c)

    r = c.post("/parse", json={"text": "x", "now_ts": 1, "tz": "Asia/Shanghai"})
    assert r.status_code == 200
    body = r.json()["entries"][0]
    assert body["status"] == "pending_review"
    assert body["raw_text"] == "x"


def test_parse_llm_garbage_still_records_failed(env_setup, auth_token):
    """LLM 返回无法解析的文本 → 入库为 status=failed,保留 raw_text。"""
    runner = FakeLLMRunner(default_response="抱歉我不能回答这个问题")
    c = _client_with_runner(env_setup, auth_token, runner)
    _seed(c)

    r = c.post("/parse", json={"text": "今天花了35块", "now_ts": 1, "tz": "Asia/Shanghai"})
    assert r.status_code == 200
    body = r.json()
    assert len(body["entries"]) == 1
    assert body["entries"][0]["status"] == "failed"
    assert body["entries"][0]["raw_text"] == "今天花了35块"


def test_parse_empty_entries_array_is_failed(env_setup, auth_token):
    """LLM 返回 {"entries": []} → 兜底为 1 笔 failed。"""
    runner = FakeLLMRunner(default_response=json.dumps({"entries": []}))
    c = _client_with_runner(env_setup, auth_token, runner)
    _seed(c)

    r = c.post("/parse", json={"text": "完全听不清", "now_ts": 1, "tz": "Asia/Shanghai"})
    assert r.status_code == 200
    body = r.json()
    assert len(body["entries"]) == 1
    assert body["entries"][0]["status"] == "failed"


def test_parse_suggested_category_recorded(env_setup, auth_token):
    runner = FakeLLMRunner(default_response=_wrap({
        "type": "expense", "amount": 10, "currency": "CNY",
        "account": "支付宝", "category": "美食",
        "occurred_at": "2026-04-15T10:00:00+08:00",
    }))
    c = _client_with_runner(env_setup, auth_token, runner)
    _seed(c)

    r = c.post("/parse", json={"text": "x", "now_ts": 1, "tz": "Asia/Shanghai"})
    assert r.status_code == 200
    body = r.json()["entries"][0]
    assert body["status"] == "pending_review"
    assert body["suggested_category"] == "美食"
    assert body["category_id"] is None


def test_parse_without_accounts_returns_409(env_setup, auth_token):
    runner = FakeLLMRunner(default_response=_wrap({"type": "expense"}))
    c = _client_with_runner(env_setup, auth_token, runner)
    r = c.post("/parse", json={"text": "x", "now_ts": 1, "tz": "Asia/Shanghai"})
    assert r.status_code == 409
    assert "no accounts" in r.json()["detail"].lower()


def test_parse_includes_issues_for_pending_review(env_setup, auth_token):
    runner = FakeLLMRunner(default_response=_wrap({
        "type": "expense", "amount": 10, "currency": "CNY",
        "account": "不存在", "category": "餐饮",
        "occurred_at": "2026-04-15T10:00:00+08:00",
    }))
    c = _client_with_runner(env_setup, auth_token, runner)
    _seed(c)
    r = c.post("/parse", json={"text": "x", "now_ts": 1, "tz": "Asia/Shanghai"})
    body = r.json()["entries"][0]
    assert body["status"] == "pending_review"
    assert isinstance(body["issues"], list)
    assert any("account" in i.lower() for i in body["issues"])


def test_parse_failed_entry_has_issue_explaining_llm_error(env_setup, auth_token):
    runner = FakeLLMRunner(default_response="不可解析")
    c = _client_with_runner(env_setup, auth_token, runner)
    _seed(c)
    r = c.post("/parse", json={"text": "x", "now_ts": 1, "tz": "Asia/Shanghai"})
    body = r.json()["entries"][0]
    assert body["status"] == "failed"
    assert any("llm" in i.lower() or "parse" in i.lower() for i in body["issues"])


def test_parse_transfer_happy_path(env_setup, auth_token):
    runner = FakeLLMRunner(default_response=_wrap({
        "type": "transfer", "amount": 500, "currency": "CNY",
        "account": "支付宝", "counter_account": "招行储蓄卡", "category": None,
        "occurred_at": "2026-04-15T10:00:00+08:00",
    }))
    c = _client_with_runner(env_setup, auth_token, runner)
    ids = _seed(c)

    r = c.post("/parse", json={"text": "从支付宝转500到招行", "now_ts": 1, "tz": "Asia/Shanghai"})
    body = r.json()["entries"][0]
    assert body["type"] == "transfer"
    assert body["account_id"] == ids["alipay"]
    assert body["counter_account_id"] == ids["cmb"]
    assert body["category_id"] is None
    assert body["status"] == "confirmed"


def test_parse_usd_with_fx_succeeds(env_setup, auth_token):
    from ledger_server.db import connect
    from ledger_server.config import get_settings
    from ledger_server.fx.repository import FXRepository

    runner = FakeLLMRunner(default_response=_wrap({
        "type": "expense", "amount": 50.0, "currency": "USD",
        "account": "IBKR", "category": "投资",
        "occurred_at": "2026-04-15T10:00:00+08:00",
    }))
    c = _client_with_runner(env_setup, auth_token, runner)
    c.post("/accounts", json={"name": "IBKR", "type": "investment", "currency": "USD"})
    c.post("/categories", json={"name": "投资", "kind": "expense"})

    conn = connect(get_settings().db_path)
    FXRepository().upsert_rates(conn, base="CNY", rates={"USD": 7.2},
                                 fetched_at=1_700_000_000, source="frankfurter")
    conn.close()

    r = c.post("/parse", json={"text": "IBKR 花了 50 美元投资", "now_ts": 1, "tz": "Asia/Shanghai"})
    body = r.json()["entries"][0]
    assert body["currency"] == "USD"
    assert body["fx_rate_to_base"] == 7.2
    assert body["status"] == "confirmed"


def test_parse_usd_without_fx_goes_pending_review(env_setup, auth_token):
    runner = FakeLLMRunner(default_response=_wrap({
        "type": "expense", "amount": 50.0, "currency": "USD",
        "account": "IBKR", "category": "投资",
        "occurred_at": "2026-04-15T10:00:00+08:00",
    }))
    c = _client_with_runner(env_setup, auth_token, runner)
    c.post("/accounts", json={"name": "IBKR", "type": "investment", "currency": "USD"})
    c.post("/categories", json={"name": "投资", "kind": "expense"})

    r = c.post("/parse", json={"text": "x", "now_ts": 1, "tz": "Asia/Shanghai"})
    body = r.json()["entries"][0]
    assert body["status"] == "pending_review"
    assert body["fx_rate_to_base"] is None


def test_parse_multiple_entries(env_setup, auth_token):
    """多笔：一次录音两笔不同商家的支出，都成功入账。"""
    runner = FakeLLMRunner(default_response=_wrap(
        {
            "type": "expense", "amount": 30, "currency": "CNY",
            "account": "支付宝", "category": "餐饮", "merchant": "星巴克",
            "occurred_at": "2026-04-15T10:00:00+08:00",
        },
        {
            "type": "expense", "amount": 50, "currency": "CNY",
            "account": "支付宝", "category": "餐饮", "merchant": "肯德基",
            "occurred_at": "2026-04-15T10:00:00+08:00",
        },
    ))
    c = _client_with_runner(env_setup, auth_token, runner)
    _seed(c)

    r = c.post("/parse", json={"text": "星巴克30肯德基50支付宝", "now_ts": 1, "tz": "Asia/Shanghai"})
    body = r.json()
    assert len(body["entries"]) == 2
    merchants = {e["merchant"] for e in body["entries"]}
    assert merchants == {"星巴克", "肯德基"}
    for e in body["entries"]:
        assert e["status"] == "confirmed"
        assert e["raw_text"] == "星巴克30肯德基50支付宝"

    # 真入库
    listing = c.get("/entries?since=0").json()
    assert len(listing) == 2


def test_parse_trade_buy_creates_holding(env_setup, auth_token):
    """M5d: LLM 输出 trades 应调起 buy_holding,产生 holding + expense entry。"""
    runner = FakeLLMRunner(default_response=json.dumps({
        "entries": [],
        "trades": [{
            "action": "buy",
            "symbol": "AAPL",
            "quantity": 100,
            "price": 200,
            "currency": "USD",
            "market": "us",
            "account": "IBKR",
        }],
    }))
    c = _client_with_runner(env_setup, auth_token, runner)
    c.post("/accounts", json={"name": "IBKR", "type": "investment", "currency": "USD"})
    c.post("/categories/seed_defaults")

    r = c.post("/parse", json={"text": "买了100股AAPL 200美元", "now_ts": 1_800_000_000, "tz": "Asia/Shanghai"})
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["entries"] == []
    assert len(body["trades"]) == 1
    tr = body["trades"][0]
    assert tr["holding"]["symbol"] == "AAPL"
    assert tr["holding"]["quantity"] == 100
    assert tr["entry"]["type"] == "expense"
    assert tr["entry"]["amount"] == 20000.0

    # 确实入了库
    assert len(c.get("/holdings").json()) == 1


def test_parse_mixed_entry_and_trade(env_setup, auth_token):
    runner = FakeLLMRunner(default_response=json.dumps({
        "entries": [{
            "type": "expense", "amount": 30, "currency": "CNY",
            "account": "支付宝", "category": "餐饮",
            "occurred_at": "2026-04-15T10:00:00+08:00",
        }],
        "trades": [{
            "action": "buy", "symbol": "AAPL",
            "quantity": 10, "price": 200,
            "currency": "USD", "market": "us",
            "account": "IBKR",
        }],
    }))
    c = _client_with_runner(env_setup, auth_token, runner)
    c.post("/accounts", json={"name": "支付宝", "type": "payment"})
    c.post("/accounts", json={"name": "IBKR", "type": "investment", "currency": "USD"})
    c.post("/categories/seed_defaults")

    r = c.post("/parse", json={"text": "x", "now_ts": 1_800_000_000, "tz": "Asia/Shanghai"})
    body = r.json()
    assert len(body["entries"]) == 1
    assert len(body["trades"]) == 1


def test_parse_trade_unknown_account_falls_back_to_sole_investment(env_setup, auth_token):
    """LLM 输出的 account 名不存在 + 唯一 investment 账户 → 兜底挂到那个账户
    (best-effort:LLM 账户名张冠李戴不该让交易丢,券商账户既持仓又现金流,合理默认)。"""
    runner = FakeLLMRunner(default_response=json.dumps({
        "entries": [],
        "trades": [{
            "action": "buy", "symbol": "AAPL", "quantity": 10, "price": 200,
            "currency": "USD", "market": "us", "account": "不存在的账户",
        }],
    }))
    c = _client_with_runner(env_setup, auth_token, runner)
    ibkr = c.post("/accounts", json={"name": "IBKR", "type": "investment", "currency": "USD"}).json()["id"]
    c.post("/categories/seed_defaults")

    r = c.post("/parse", json={"text": "x", "now_ts": 1, "tz": "Asia/Shanghai"})
    assert r.status_code == 200
    body = r.json()
    assert len(body["trades"]) == 1, body
    assert body["trades"][0]["holding"]["account_id"] == ibkr


def test_parse_multiple_entries_partial_failure(env_setup, auth_token):
    """多笔中一笔 validator 失败 → 失败那笔 pending_review,其他的 confirmed。"""
    runner = FakeLLMRunner(default_response=_wrap(
        {
            "type": "expense", "amount": 30, "currency": "CNY",
            "account": "支付宝", "category": "餐饮",
            "occurred_at": "2026-04-15T10:00:00+08:00",
        },
        {
            "type": "expense", "amount": 50, "currency": "CNY",
            "account": "不存在", "category": "餐饮",  # 账户不存在
            "occurred_at": "2026-04-15T10:00:00+08:00",
        },
    ))
    c = _client_with_runner(env_setup, auth_token, runner)
    _seed(c)

    r = c.post("/parse", json={"text": "x", "now_ts": 1, "tz": "Asia/Shanghai"})
    body = r.json()
    assert len(body["entries"]) == 2
    statuses = [e["status"] for e in body["entries"]]
    assert "confirmed" in statuses
    assert "pending_review" in statuses


# M10 C: pending trade when LLM omits account
# -------------------------------------------------------------------

def test_parse_trade_with_null_account_inserts_pending_review(env_setup, auth_token, monkeypatch):
    """LLM 输出 trade 但 account=null → 不静默丢,插 pending_review entry。"""
    from ledger_server.app import create_app
    from ledger_server.llm.mlx_runner import FakeLLMRunner
    from ledger_server.llm.service import LLMService

    app = create_app()
    app.state.llm_service = LLMService(
        runner=FakeLLMRunner(chat_responses=[
            '{"entries":[],"trades":[{"action":"sell","symbol":"AU9999","quantity":3,"price":1000,"currency":"CNY","market":"cn","account":null}]}',
        ]),
        max_tool_rounds=3,
    )
    from fastapi.testclient import TestClient
    c = TestClient(app)
    c.headers.update({"X-Auth-Token": auth_token})

    # seed 一个 fallback cash account + metal account
    c.post("/accounts", json={"name": "支付宝", "type": "payment", "currency": "CNY"})
    c.post("/accounts", json={"name": "黄金", "type": "metal", "currency": "CNY"})

    r = c.post("/parse", json={"text": "卖了 3 克黄金每克 1000", "now_ts": 1_700_000_000, "tz": "Asia/Shanghai"})
    assert r.status_code == 200
    body = r.json()
    # trades 为空 (没执行),entries 里有一条 pending_review
    assert body["trades"] == []
    assert len(body["entries"]) == 1
    e = body["entries"][0]
    assert e["status"] == "pending_review"
    assert e["suggested_category"] == "trade_pending"
    assert "待选账户" in e["note"]
    # llm_meta 带 pending_trade 原始字段,便于日后"确认交易"UI 使用
    import json as _json
    meta = _json.loads(e["llm_meta"])
    assert meta["pending_trade"]["action"] == "sell"
    assert meta["pending_trade"]["quantity"] == 3


def test_parse_gold_text_but_llm_outputs_expense_falls_to_pending(env_setup, auth_token):
    """M10 防线: raw_text "买 5 克黄金" + LLM 蠢 LSE 误产 expense entry → 强制 pending_review。"""
    from ledger_server.app import create_app
    from ledger_server.llm.mlx_runner import FakeLLMRunner
    from ledger_server.llm.service import LLMService
    from fastapi.testclient import TestClient

    app = create_app()
    app.state.llm_service = LLMService(
        runner=FakeLLMRunner(chat_responses=[
            # LLM 错误地把"买 5 克黄金"当成普通 expense (错!应该是 trade)
            '{"entries":[{"type":"expense","amount":1500,"currency":"CNY","account":"支付宝","category":"其他支出","occurred_at":"2026-04-15T10:00:00+08:00"}],"trades":[]}',
        ]),
        max_tool_rounds=3,
    )
    c = TestClient(app)
    c.headers.update({"X-Auth-Token": auth_token})
    c.post("/accounts", json={"name": "支付宝", "type": "payment", "currency": "CNY"})
    c.post("/categories", json={"name": "其他支出", "kind": "expense"})

    r = c.post("/parse", json={"text": "买了 5 克黄金每克 300", "now_ts": 1_700_000_000, "tz": "Asia/Shanghai"})
    assert r.status_code == 200
    body = r.json()
    assert len(body["entries"]) == 1
    e = body["entries"][0]
    # 防线生效:即使 LLM 出 confirmed expense,服务端也应改成 pending_review
    assert e["status"] == "pending_review"
    assert e["suggested_category"] == "trade_pending"
    assert "LLM 没识别成 trade" in e["note"]


def test_parse_normal_expense_not_marked_pending(env_setup, auth_token):
    """防线不应误伤普通记账: '吃饭花了 35' 不含 trade 关键字 → 正常 confirmed。"""
    from ledger_server.app import create_app
    from ledger_server.llm.mlx_runner import FakeLLMRunner
    from ledger_server.llm.service import LLMService
    from fastapi.testclient import TestClient

    app = create_app()
    app.state.llm_service = LLMService(
        runner=FakeLLMRunner(chat_responses=[
            '{"entries":[{"type":"expense","amount":35,"currency":"CNY","account":"支付宝","category":"餐饮","occurred_at":"2026-04-15T10:00:00+08:00"}],"trades":[]}',
        ]),
        max_tool_rounds=3,
    )
    c = TestClient(app)
    c.headers.update({"X-Auth-Token": auth_token})
    c.post("/accounts", json={"name": "支付宝", "type": "payment", "currency": "CNY"})
    c.post("/categories", json={"name": "餐饮", "kind": "expense"})

    r = c.post("/parse", json={"text": "肯德基吃饭花了 35", "now_ts": 1_700_000_000, "tz": "Asia/Shanghai"})
    assert r.json()["entries"][0]["status"] == "confirmed"


def test_parse_trade_with_payment_account_routes_to_metal(env_setup, auth_token):
    """M10 D: LLM 指定支付宝作为 trade.account,服务端自动把 holding 路由到 metal 账户,
    cash 挂在支付宝。之前 bug:holding 错挂在支付宝。"""
    from ledger_server.app import create_app
    from ledger_server.llm.mlx_runner import FakeLLMRunner
    from ledger_server.llm.service import LLMService
    from fastapi.testclient import TestClient

    app = create_app()
    app.state.llm_service = LLMService(
        runner=FakeLLMRunner(chat_responses=[
            '{"entries":[],"trades":[{"action":"buy","symbol":"AU9999","quantity":5,"price":600,"currency":"CNY","market":"cn","account":"支付宝"}]}',
        ]),
        max_tool_rounds=3,
    )
    c = TestClient(app)
    c.headers.update({"X-Auth-Token": auth_token})
    alipay = c.post("/accounts", json={"name": "支付宝", "type": "payment", "currency": "CNY"}).json()["id"]
    gold = c.post("/accounts", json={"name": "黄金", "type": "metal", "currency": "CNY"}).json()["id"]

    r = c.post("/parse", json={"text": "买了 5 克黄金每克 600", "now_ts": 1_700_000_000, "tz": "Asia/Shanghai"})
    assert r.status_code == 200
    body = r.json()
    assert len(body["trades"]) == 1
    tr = body["trades"][0]
    # holding 挂黄金账户
    assert tr["holding"]["account_id"] == gold
    assert tr["holding"]["symbol"] == "AU9999"
    assert tr["holding"]["quantity"] == 5
    # entry 挂支付宝
    assert tr["entry"]["account_id"] == alipay
    assert tr["entry"]["amount"] == 3000


def test_parse_trade_null_account_rescued_by_raw_text_scan(env_setup, auth_token):
    """LLM trade.account=null 但 raw_text 明确说 "用支付宝" → 扫 raw_text 救出支付宝,
    复用 M10 D 的拆分逻辑 → holding 挂黄金 metal, entry 挂支付宝。不走 pending_review。
    真实场景:本地 8-bit LLM 经常漏填 trade.account 字段,强行让用户去审批页不人道。"""
    from ledger_server.app import create_app
    from ledger_server.llm.mlx_runner import FakeLLMRunner
    from ledger_server.llm.service import LLMService
    from fastapi.testclient import TestClient

    app = create_app()
    app.state.llm_service = LLMService(
        runner=FakeLLMRunner(chat_responses=[
            '{"entries":[],"trades":[{"action":"buy","symbol":"AU9999","quantity":5,"price":600,"currency":"CNY","market":"cn","account":null}]}',
        ]),
        max_tool_rounds=3,
    )
    c = TestClient(app)
    c.headers.update({"X-Auth-Token": auth_token})
    alipay = c.post("/accounts", json={"name": "支付宝", "type": "payment", "currency": "CNY"}).json()["id"]
    gold = c.post("/accounts", json={"name": "黄金", "type": "metal", "currency": "CNY"}).json()["id"]

    r = c.post("/parse", json={
        "text": "我用支付宝买了5克黄金,每克600元",
        "now_ts": 1_700_000_000, "tz": "Asia/Shanghai",
    })
    assert r.status_code == 200
    body = r.json()
    assert len(body["trades"]) == 1, f"expected rescue → real trade, got {body}"
    tr = body["trades"][0]
    assert tr["holding"]["account_id"] == gold
    assert tr["holding"]["symbol"] == "AU9999"
    assert tr["holding"]["quantity"] == 5
    assert tr["entry"]["account_id"] == alipay
    assert tr["entry"]["amount"] == 3000


def test_parse_trade_null_account_no_cash_account_mentioned_still_pending(env_setup, auth_token):
    """LLM trade.account=null + raw_text 只提 symbol/持仓账户名, 没提任何付钱账户 →
    保留原 pending_review 行为 (scan 不该误伤)。"""
    from ledger_server.app import create_app
    from ledger_server.llm.mlx_runner import FakeLLMRunner
    from ledger_server.llm.service import LLMService
    from fastapi.testclient import TestClient

    app = create_app()
    app.state.llm_service = LLMService(
        runner=FakeLLMRunner(chat_responses=[
            '{"entries":[],"trades":[{"action":"sell","symbol":"AU9999","quantity":3,"price":1000,"currency":"CNY","market":"cn","account":null}]}',
        ]),
        max_tool_rounds=3,
    )
    c = TestClient(app)
    c.headers.update({"X-Auth-Token": auth_token})
    c.post("/accounts", json={"name": "支付宝", "type": "payment", "currency": "CNY"})
    c.post("/accounts", json={"name": "黄金", "type": "metal", "currency": "CNY"})

    # raw_text 只提"黄金" (metal 账户名), 没提付钱账户 → scan 跳过 metal → pending
    r = c.post("/parse", json={"text": "卖了 3 克黄金每克 1000", "now_ts": 1_700_000_000, "tz": "Asia/Shanghai"})
    assert r.status_code == 200
    body = r.json()
    assert body["trades"] == []
    assert len(body["entries"]) == 1
    assert body["entries"][0]["status"] == "pending_review"
    assert body["entries"][0]["suggested_category"] == "trade_pending"


def test_parse_trade_raw_text_scan_prefers_longest_account_name(env_setup, auth_token):
    """账户 "招行" 和 "招行储蓄卡" 都存在时, raw_text 含 "招行储蓄卡" 应命中最长的那个,
    否则 "招行" 先命中会把更具体的账户覆盖掉。"""
    from ledger_server.app import create_app
    from ledger_server.llm.mlx_runner import FakeLLMRunner
    from ledger_server.llm.service import LLMService
    from fastapi.testclient import TestClient

    app = create_app()
    app.state.llm_service = LLMService(
        runner=FakeLLMRunner(chat_responses=[
            '{"entries":[],"trades":[{"action":"buy","symbol":"AU9999","quantity":2,"price":500,"currency":"CNY","market":"cn","account":null}]}',
        ]),
        max_tool_rounds=3,
    )
    c = TestClient(app)
    c.headers.update({"X-Auth-Token": auth_token})
    cmb_short = c.post("/accounts", json={"name": "招行", "type": "bank", "currency": "CNY"}).json()["id"]
    cmb_long = c.post("/accounts", json={"name": "招行储蓄卡", "type": "bank", "currency": "CNY"}).json()["id"]
    c.post("/accounts", json={"name": "黄金", "type": "metal", "currency": "CNY"})

    r = c.post("/parse", json={
        "text": "用招行储蓄卡买 2 克金每克 500",
        "now_ts": 1_700_000_000, "tz": "Asia/Shanghai",
    })
    body = r.json()
    assert len(body["trades"]) == 1, body
    tr = body["trades"][0]
    assert tr["entry"]["account_id"] == cmb_long
    assert tr["entry"]["account_id"] != cmb_short


def test_parse_trade_raw_text_scan_ignores_non_cash_accounts(env_setup, auth_token):
    """Scan 只匹配 payment/bank/cash/credit 类账户, 不该把 metal/investment 救出来当付钱账户。
    反例:账户里有 "黄金" metal + "国金证券" investment, raw_text "用黄金账户买 2 克金"
    应保持 pending_review — 因为用黄金账户"付钱"买黄金没有语义意义。"""
    from ledger_server.app import create_app
    from ledger_server.llm.mlx_runner import FakeLLMRunner
    from ledger_server.llm.service import LLMService
    from fastapi.testclient import TestClient

    app = create_app()
    app.state.llm_service = LLMService(
        runner=FakeLLMRunner(chat_responses=[
            '{"entries":[],"trades":[{"action":"buy","symbol":"AU9999","quantity":2,"price":500,"currency":"CNY","market":"cn","account":null}]}',
        ]),
        max_tool_rounds=3,
    )
    c = TestClient(app)
    c.headers.update({"X-Auth-Token": auth_token})
    c.post("/accounts", json={"name": "黄金", "type": "metal", "currency": "CNY"})
    c.post("/accounts", json={"name": "国金证券", "type": "investment", "currency": "CNY"})

    # raw_text 同时含两个非 cash 账户名 → scan 都应跳过 → pending
    r = c.post("/parse", json={
        "text": "从国金证券划 2 克金,挂黄金账户",
        "now_ts": 1_700_000_000, "tz": "Asia/Shanghai",
    })
    body = r.json()
    assert body["trades"] == []
    assert len(body["entries"]) == 1
    assert body["entries"][0]["status"] == "pending_review"


def test_parse_stock_null_account_fallback_to_sole_investment(env_setup, auth_token):
    """LLM 输出股票 trade 但 account=null + raw_text 没提账户 → 自动挂到唯一的 investment
    账户 (券商账户本来就既持仓又带现金流,没必要硬拉 pending)。"""
    from ledger_server.app import create_app
    from ledger_server.llm.mlx_runner import FakeLLMRunner
    from ledger_server.llm.service import LLMService
    from fastapi.testclient import TestClient

    app = create_app()
    app.state.llm_service = LLMService(
        runner=FakeLLMRunner(chat_responses=[
            '{"entries":[],"trades":[{"action":"buy","symbol":"513100","quantity":2700,"price":1.86,"currency":"CNY","market":"cn","account":null}]}',
        ]),
        max_tool_rounds=3,
    )
    c = TestClient(app)
    c.headers.update({"X-Auth-Token": auth_token})
    c.post("/accounts", json={"name": "支付宝", "type": "payment", "currency": "CNY"})
    brokerage = c.post("/accounts", json={"name": "国金证券", "type": "investment", "currency": "CNY"}).json()["id"]

    r = c.post("/parse", json={
        "text": "买入股票513100，2700股，每股1.86元",
        "now_ts": 1_700_000_000, "tz": "Asia/Shanghai",
    })
    body = r.json()
    assert len(body["trades"]) == 1, body
    tr = body["trades"][0]
    # 股票 symbol 规范化:513100 → 513100.SS
    assert tr["holding"]["symbol"] == "513100.SS"
    assert tr["holding"]["account_id"] == brokerage
    assert tr["holding"]["quantity"] == 2700
    # investment 账户单账户模式: entry 也挂 investment 自己 (老 M5d 语义)
    assert tr["entry"]["account_id"] == brokerage
    assert tr["entry"]["amount"] == 2700 * 1.86


def test_parse_stock_null_account_rescued_by_brokerage_name_in_text(env_setup, auth_token):
    """LLM null account + raw_text 提到投资账户名 ("国金证券") → scan 直接救出。"""
    from ledger_server.app import create_app
    from ledger_server.llm.mlx_runner import FakeLLMRunner
    from ledger_server.llm.service import LLMService
    from fastapi.testclient import TestClient

    app = create_app()
    app.state.llm_service = LLMService(
        runner=FakeLLMRunner(chat_responses=[
            '{"entries":[],"trades":[{"action":"buy","symbol":"AAPL","quantity":10,"price":200,"currency":"USD","market":"us","account":null}]}',
        ]),
        max_tool_rounds=3,
    )
    c = TestClient(app)
    c.headers.update({"X-Auth-Token": auth_token})
    # 两个 investment 账户 → 不能 sole-fallback;必须靠 raw_text scan
    c.post("/accounts", json={"name": "国金证券", "type": "investment", "currency": "CNY"})
    ibkr = c.post("/accounts", json={"name": "IBKR", "type": "investment", "currency": "USD"}).json()["id"]

    r = c.post("/parse", json={
        "text": "从IBKR买入 10 股 AAPL 每股 200",
        "now_ts": 1_700_000_000, "tz": "Asia/Shanghai",
    })
    body = r.json()
    assert len(body["trades"]) == 1, body
    assert body["trades"][0]["holding"]["account_id"] == ibkr


def test_parse_stock_null_account_multiple_investments_falls_to_pending(env_setup, auth_token):
    """多个 investment 账户 + raw_text 无暗示 → 不能猜,挂 pending_review。"""
    from ledger_server.app import create_app
    from ledger_server.llm.mlx_runner import FakeLLMRunner
    from ledger_server.llm.service import LLMService
    from fastapi.testclient import TestClient

    app = create_app()
    app.state.llm_service = LLMService(
        runner=FakeLLMRunner(chat_responses=[
            '{"entries":[],"trades":[{"action":"buy","symbol":"513100","quantity":100,"price":1.86,"currency":"CNY","market":"cn","account":null}]}',
        ]),
        max_tool_rounds=3,
    )
    c = TestClient(app)
    c.headers.update({"X-Auth-Token": auth_token})
    c.post("/accounts", json={"name": "国金证券", "type": "investment", "currency": "CNY"})
    c.post("/accounts", json={"name": "富途证券", "type": "investment", "currency": "CNY"})

    r = c.post("/parse", json={"text": "买 100 股 513100", "now_ts": 1_700_000_000, "tz": "Asia/Shanghai"})
    body = r.json()
    assert body["trades"] == []
    assert body["entries"][0]["status"] == "pending_review"


def test_parse_metal_path_not_affected_by_investment_fallback(env_setup, auth_token):
    """金属交易不应走 investment fallback (metal 必须外部 cash 账户)。
    raw_text 无付钱账户 + 有 investment 账户 → pending,不挂 investment。"""
    from ledger_server.app import create_app
    from ledger_server.llm.mlx_runner import FakeLLMRunner
    from ledger_server.llm.service import LLMService
    from fastapi.testclient import TestClient

    app = create_app()
    app.state.llm_service = LLMService(
        runner=FakeLLMRunner(chat_responses=[
            '{"entries":[],"trades":[{"action":"buy","symbol":"AU9999","quantity":5,"price":600,"currency":"CNY","market":"cn","account":null}]}',
        ]),
        max_tool_rounds=3,
    )
    c = TestClient(app)
    c.headers.update({"X-Auth-Token": auth_token})
    c.post("/accounts", json={"name": "黄金", "type": "metal", "currency": "CNY"})
    c.post("/accounts", json={"name": "国金证券", "type": "investment", "currency": "CNY"})

    # "买 5 克黄金" — 没提付钱账户,scan 只看 cash 类型 → None;金属不 fallback investment
    r = c.post("/parse", json={"text": "买 5 克黄金每克 600", "now_ts": 1_700_000_000, "tz": "Asia/Shanghai"})
    body = r.json()
    assert body["trades"] == []
    assert body["entries"][0]["status"] == "pending_review"

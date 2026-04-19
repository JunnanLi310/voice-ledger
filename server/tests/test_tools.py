"""M5e: 工具层单测（不经 LLM）。"""
import sqlite3

from ledger_server.llm.tools import (
    ToolContext, ToolRegistry, _normalize_symbol,
    tool_list_holdings, tool_search_stock_by_code, extract_tool_calls,
)


def test_normalize_symbol_us_letters():
    sym, market, ccy = _normalize_symbol("AAPL")
    assert sym == "AAPL"
    assert market == "us"
    assert ccy == "USD"


def test_normalize_symbol_cn_sh_etf():
    """5xxxxx 是沪市 ETF → .SS"""
    sym, market, ccy = _normalize_symbol("513100")
    assert sym == "513100.SS"
    assert market == "cn"
    assert ccy == "CNY"


def test_normalize_symbol_cn_sh_stock():
    sym, market, _ = _normalize_symbol("600519")
    assert sym == "600519.SS"
    assert market == "cn"


def test_normalize_symbol_cn_sz():
    sym, market, _ = _normalize_symbol("000858")
    assert sym == "000858.SZ"
    assert market == "cn"


def test_normalize_symbol_hk():
    sym, market, ccy = _normalize_symbol("00700")
    assert sym == "00700.HK"
    assert market == "hk"
    assert ccy == "HKD"


def test_normalize_symbol_hk_4digits_padded():
    sym, market, _ = _normalize_symbol("0700")
    assert sym == "00700.HK"
    assert market == "hk"


def test_normalize_symbol_preserves_suffix():
    sym, market, _ = _normalize_symbol("AAPL.NASDAQ")
    assert sym == "AAPL.NASDAQ"


def test_tool_list_holdings_empty(env_setup, auth_token):
    from fastapi.testclient import TestClient
    from ledger_server.app import create_app
    c = TestClient(create_app())
    c.headers.update({"X-Auth-Token": auth_token})
    # 用 conn 直接跑 tool
    from ledger_server.db import connect
    from ledger_server.config import get_settings
    conn = connect(get_settings().db_path)
    try:
        out = tool_list_holdings({}, ToolContext(conn=conn))
    finally:
        conn.close()
    assert out == {"holdings": []}


def test_tool_list_holdings_after_buy(env_setup, auth_token):
    from fastapi.testclient import TestClient
    from ledger_server.app import create_app
    c = TestClient(create_app())
    c.headers.update({"X-Auth-Token": auth_token})
    acct = c.post("/accounts", json={"name": "IBKR", "type": "investment", "currency": "USD"}).json()["id"]
    c.post("/categories/seed_defaults")
    c.post("/holdings/buy", json={
        "account_id": acct, "symbol": "AAPL", "quantity": 100, "price": 200,
        "currency": "USD", "market": "us",
    })

    from ledger_server.db import connect
    from ledger_server.config import get_settings
    conn = connect(get_settings().db_path)
    try:
        out = tool_list_holdings({}, ToolContext(conn=conn))
    finally:
        conn.close()
    assert len(out["holdings"]) == 1
    assert out["holdings"][0]["symbol"] == "AAPL"
    assert out["holdings"][0]["quantity"] == 100
    assert out["holdings"][0]["account"] == "IBKR"


def test_search_stock_by_chinese_name_prefers_hk_over_us_adr(monkeypatch):
    """M8 ⑤: '腾讯' 应返回 00700.HK 而不是 TCEHY ADR。"""
    fake_hits = [
        {"name": "腾讯控股 ADR", "symbol": "TCEHY", "market": "us",
         "currency": "USD", "sina_code": "tcehy"},
        {"name": "腾讯控股", "symbol": "00700.HK", "market": "hk",
         "currency": "HKD", "sina_code": "00700"},
        {"name": "腾讯音乐 ADR", "symbol": "TME", "market": "us",
         "currency": "USD", "sina_code": "tme"},
    ]
    monkeypatch.setattr("ledger_server.llm.tools._sina_suggest", lambda q: fake_hits)
    result = tool_search_stock_by_code({"code": "腾讯"}, ToolContext(conn=None))
    assert result["symbol"] == "00700.HK"
    assert result["market"] == "hk"
    # ADR 仍出现在 alternatives 里供 LLM 备查
    alt_symbols = [a["symbol"] for a in result["alternatives"]]
    assert "TCEHY" in alt_symbols


def test_search_stock_by_english_query_keeps_original_order(monkeypatch):
    """英文 query (如 'aapl') 不触发中文 re-rank。"""
    fake_hits = [
        {"name": "Apple Inc.", "symbol": "AAPL", "market": "us",
         "currency": "USD", "sina_code": "aapl"},
        {"name": "Apple Hospitality REIT", "symbol": "APLE", "market": "us",
         "currency": "USD", "sina_code": "aple"},
    ]
    monkeypatch.setattr("ledger_server.llm.tools._sina_suggest", lambda q: fake_hits)
    monkeypatch.setattr("ledger_server.llm.tools._sina_name", lambda s: None)
    # 注意 'aapl' 是 pure_code 路径,不走 suggest——改用 'apple inc' 走 name 路径
    result = tool_search_stock_by_code({"code": "apple inc"}, ToolContext(conn=None))
    assert result["symbol"] == "AAPL"  # suggest 排序保留


def test_search_stock_by_chinese_a_share_first(monkeypatch):
    """没有港股时,A 股应排在美股前。"""
    fake_hits = [
        {"name": "贵州茅台 ADR", "symbol": "MOUTAI", "market": "us",
         "currency": "USD", "sina_code": "moutai"},
        {"name": "贵州茅台", "symbol": "600519.SS", "market": "cn",
         "currency": "CNY", "sina_code": "sh600519"},
    ]
    monkeypatch.setattr("ledger_server.llm.tools._sina_suggest", lambda q: fake_hits)
    result = tool_search_stock_by_code({"code": "贵州茅台"}, ToolContext(conn=None))
    assert result["symbol"] == "600519.SS"
    assert result["market"] == "cn"


def test_search_stock_gold_alias_returns_au9999():
    """M8 ⑦: '黄金' / '金' / 'AU9999' 直达 SGE,不走 sina suggest。"""
    for q in ["黄金", "金", "AU9999", "上金所", "AU99.99", "沪金"]:
        result = tool_search_stock_by_code({"code": q}, ToolContext(conn=None))
        assert result["symbol"] == "AU9999", f"query={q!r}"
        assert result["market"] == "cn"
        assert result["currency"] == "CNY"
        assert result["unit"] == "克"


def test_extract_tool_calls_single():
    raw = '<tool_call>\n{"name": "search_stock_by_code", "arguments": {"code": "513100"}}\n</tool_call>'
    calls = extract_tool_calls(raw)
    assert len(calls) == 1
    assert calls[0].name == "search_stock_by_code"
    assert calls[0].arguments == {"code": "513100"}


def test_extract_tool_calls_multiple():
    raw = """
    <tool_call>
    {"name": "a", "arguments": {}}
    </tool_call>
    some filler text
    <tool_call>
    {"name": "b", "arguments": {"x": 1}}
    </tool_call>
    """
    calls = extract_tool_calls(raw)
    assert len(calls) == 2
    assert calls[0].name == "a"
    assert calls[1].name == "b"
    assert calls[1].arguments == {"x": 1}


def test_extract_tool_calls_ignores_malformed_json():
    raw = '<tool_call>not valid json</tool_call><tool_call>{"name": "ok", "arguments": {}}</tool_call>'
    calls = extract_tool_calls(raw)
    assert len(calls) == 1
    assert calls[0].name == "ok"


def test_extract_tool_calls_none_when_no_tags():
    assert extract_tool_calls('{"entries": [], "trades": []}') == []


def test_extract_tool_calls_hermes_format():
    """Qwen3.5 实际输出格式:Hermes <function=name><parameter=key>value</parameter></function>。"""
    raw = """<tool_call>
<function=search_stock_by_code>
<parameter=code>
513100
</parameter>
</function>
</tool_call>
<tool_call>
<function=get_stock_price>
<parameter=symbol>
513100.SS
</parameter>
</function>
</tool_call>"""
    calls = extract_tool_calls(raw)
    assert len(calls) == 2
    assert calls[0].name == "search_stock_by_code"
    assert calls[0].arguments == {"code": 513100}  # 识别成数字
    assert calls[1].name == "get_stock_price"
    assert calls[1].arguments == {"symbol": "513100.SS"}


def test_extract_tool_calls_hermes_with_multiple_params():
    raw = """<tool_call>
<function=buy_stock>
<parameter=symbol>AAPL</parameter>
<parameter=quantity>100</parameter>
<parameter=price>200.5</parameter>
</function>
</tool_call>"""
    calls = extract_tool_calls(raw)
    assert len(calls) == 1
    assert calls[0].arguments == {"symbol": "AAPL", "quantity": 100, "price": 200.5}


def test_tool_registry_execute_unknown_tool():
    reg = ToolRegistry()
    # 用任意 conn,unknown tool 不会真查数据库
    ctx = ToolContext(conn=sqlite3.connect(":memory:"))
    out = reg.execute("does_not_exist", {}, ctx)
    assert "error" in out
    assert "unknown tool" in out["error"]


def test_tool_registry_schemas_list_all():
    reg = ToolRegistry()
    schemas = reg.schemas()
    names = [s["function"]["name"] for s in schemas]
    assert "search_stock_by_code" in names
    assert "get_stock_price" in names
    assert "list_holdings" in names

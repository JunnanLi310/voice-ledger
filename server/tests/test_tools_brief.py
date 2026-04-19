"""brief_for_call / brief_for_result 单元测试。"""
from ledger_server.llm.tools import ToolRegistry


def test_search_stock_brief_before():
    r = ToolRegistry()
    assert r.brief_for_call("search_stock_by_code", {"code": "腾讯"}) == '查询 "腾讯"'


def test_search_stock_brief_after_found():
    r = ToolRegistry()
    result = {"symbol": "00700.HK", "name": "腾讯控股"}
    assert r.brief_for_result("search_stock_by_code", {"code": "腾讯"}, result) == "00700.HK 腾讯控股"


def test_search_stock_brief_after_notfound():
    r = ToolRegistry()
    result = {"error": "not found"}
    assert r.brief_for_result("search_stock_by_code", {"code": "XYZ"}, result) == '未找到 "XYZ"'


def test_get_stock_price_brief_before():
    r = ToolRegistry()
    assert r.brief_for_call("get_stock_price", {"symbol": "00700.HK"}) == "获取 00700.HK 行情"


def test_get_stock_price_brief_after_ok():
    r = ToolRegistry()
    result = {"price": 517.5, "currency": "HKD", "change_percent": 1.24}
    assert r.brief_for_result("get_stock_price", {"symbol": "00700.HK"}, result) == "517.50 HKD (+1.24%)"


def test_get_stock_price_brief_after_err():
    r = ToolRegistry()
    result = {"error": "delisted"}
    assert r.brief_for_result("get_stock_price", {"symbol": "XYZ"}, result) == "行情不可用"


def test_list_holdings_brief_before_all():
    r = ToolRegistry()
    assert r.brief_for_call("list_holdings", {}) == "读取 全部 持仓"


def test_list_holdings_brief_before_named():
    r = ToolRegistry()
    assert r.brief_for_call("list_holdings", {"account_name": "IBKR"}) == "读取 IBKR 持仓"


def test_list_holdings_brief_after():
    r = ToolRegistry()
    result = {"holdings": [{"symbol": "AAPL"}, {"symbol": "00700.HK"}]}
    assert r.brief_for_result("list_holdings", {}, result) == "2 只持仓"


def test_unknown_tool_brief_defaults():
    r = ToolRegistry()
    assert r.brief_for_call("nonexistent", {}) == "nonexistent"
    assert r.brief_for_result("nonexistent", {}, {}) == "完成"


def test_brief_length_limit():
    """所有 brief 限 40 字以内 (UI 单行不截断)。"""
    r = ToolRegistry()
    long_code = "很长的股票名字" * 10
    b = r.brief_for_call("search_stock_by_code", {"code": long_code})
    assert len(b) <= 40


def test_brief_result_length_limit():
    """brief_for_result must also cap at 40 chars when API returns long strings."""
    r = ToolRegistry()
    result = {"symbol": "A" * 30, "name": "B" * 30}
    b = r.brief_for_result("search_stock_by_code", {"code": "x"}, result)
    assert len(b) <= 40

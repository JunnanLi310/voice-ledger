"""LLMService event_sink 事件序列断言。"""
from ledger_server.llm.mlx_runner import FakeLLMRunner
from ledger_server.llm.service import LLMService
from ledger_server.llm.tools import ToolContext, ToolRegistry


def _build(chat_responses):
    return LLMService(
        runner=FakeLLMRunner(chat_responses=chat_responses),
        max_tool_rounds=5,
    )


def _ctx(env_setup):
    from ledger_server.db import connect
    from ledger_server.config import get_settings
    return connect(get_settings().db_path)


def test_event_sink_none_is_noop(env_setup, auth_token):
    """event_sink=None 时行为与今天 0 偏差 (向后兼容)。"""
    svc = _build([
        '{"entries":[{"type":"expense","amount":35,"currency":"CNY","account":"支付宝","category":"餐饮","occurred_at":"2026-04-15T10:00:00+08:00"}],"trades":[]}',
    ])
    conn = _ctx(env_setup)
    try:
        r = svc.parse(
            text="今天花了 35", now_iso="2026-04-15T10:00:00+08:00", tz="Asia/Shanghai",
            accounts=[("支付宝","payment","CNY")],
            expense_categories=[("餐饮","")], income_categories=[],
            tool_context=ToolContext(conn=conn), tool_registry=ToolRegistry(),
            event_sink=None,
        )
    finally:
        conn.close()
    assert r.parsed["entries"][0]["amount"] == 35


def test_event_sink_no_tool_calls(env_setup, auth_token):
    """不调工具直接输出 JSON: 事件序列应为 started, round_start, finalizing。"""
    events: list[dict] = []
    svc = _build([
        '{"entries":[{"type":"expense","amount":35,"currency":"CNY","account":"支付宝","category":"餐饮","occurred_at":"2026-04-15T10:00:00+08:00"}],"trades":[]}',
    ])
    conn = _ctx(env_setup)
    try:
        svc.parse(
            text="x", now_iso="2026-04-15T10:00:00+08:00", tz="Asia/Shanghai",
            accounts=[("支付宝","payment","CNY")],
            expense_categories=[("餐饮","")], income_categories=[],
            tool_context=ToolContext(conn=conn), tool_registry=ToolRegistry(),
            event_sink=events.append,
        )
    finally:
        conn.close()
    types = [e["type"] for e in events]
    assert types == ["started", "round_start", "finalizing"]
    assert events[0]["round"] == 0
    assert events[1]["round"] == 1
    assert events[2]["round"] == 1


def test_event_sink_with_tool_call(env_setup, auth_token):
    """一轮 tool call: started, round_start, tool_start, tool_end, round_start, finalizing。"""
    events: list[dict] = []
    svc = _build([
        '<tool_call>\n{"name":"search_stock_by_code","arguments":{"code":"AAPL"}}\n</tool_call>',
        '{"entries":[],"trades":[{"action":"buy","symbol":"AAPL","quantity":100,"price":200,"currency":"USD","market":"us","account":"IBKR"}]}',
    ])
    conn = _ctx(env_setup)
    try:
        svc.parse(
            text="x", now_iso="2026-04-15T10:00:00+08:00", tz="Asia/Shanghai",
            accounts=[("IBKR","investment","USD")],
            expense_categories=[], income_categories=[],
            tool_context=ToolContext(conn=conn), tool_registry=ToolRegistry(),
            event_sink=events.append,
        )
    finally:
        conn.close()
    types = [e["type"] for e in events]
    assert types == ["started", "round_start", "tool_start", "tool_end", "round_start", "finalizing"]
    ts = next(e for e in events if e["type"] == "tool_start")
    te = next(e for e in events if e["type"] == "tool_end")
    assert ts["call_id"] == te["call_id"]
    assert ts["call_id"] == "1.0"
    assert ts["tool"] == "search_stock_by_code"
    assert "ms" in te
    assert te["cached"] is False


def test_event_sink_cached_flag(env_setup, auth_token):
    """同参数第二次调 → tool_end.cached=True, call_id 不同。"""
    events: list[dict] = []
    svc = _build([
        '<tool_call>\n{"name":"search_stock_by_code","arguments":{"code":"AAPL"}}\n</tool_call>',
        '<tool_call>\n{"name":"search_stock_by_code","arguments":{"code":"AAPL"}}\n</tool_call>',
        '{"entries":[],"trades":[]}',
    ])
    conn = _ctx(env_setup)
    try:
        svc.parse(
            text="x", now_iso="2026-04-15T10:00:00+08:00", tz="Asia/Shanghai",
            accounts=[("IBKR","investment","USD")],
            expense_categories=[], income_categories=[],
            tool_context=ToolContext(conn=conn), tool_registry=ToolRegistry(),
            event_sink=events.append,
        )
    finally:
        conn.close()
    tool_ends = [e for e in events if e["type"] == "tool_end"]
    assert len(tool_ends) == 2
    assert tool_ends[0]["cached"] is False
    assert tool_ends[1]["cached"] is True
    assert tool_ends[0]["call_id"] != tool_ends[1]["call_id"]
    assert tool_ends[1]["ms"] == 0   # cached call: ms=0 contract
    assert tool_ends[0]["ms"] >= 0   # fresh call: ms is a non-negative int

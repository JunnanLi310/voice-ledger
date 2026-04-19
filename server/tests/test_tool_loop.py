"""M5e: tool loop 集成测试。用脚本化 FakeLLMRunner 模拟 LLM 多轮调用。"""
import json
import sqlite3

from ledger_server.llm.mlx_runner import FakeLLMRunner
from ledger_server.llm.service import LLMService, LLMServiceError
from ledger_server.llm.tools import ToolContext, ToolRegistry


def _build_service(chat_responses):
    return LLMService(
        runner=FakeLLMRunner(chat_responses=chat_responses),
        max_tool_rounds=5,
    )


def _fake_ctx(env_setup):
    from ledger_server.db import connect
    from ledger_server.config import get_settings
    return connect(get_settings().db_path)


def test_parse_with_no_tool_calls_just_returns_json(env_setup, auth_token):
    """LLM 决定不调工具,直接输出最终 JSON。"""
    svc = _build_service(chat_responses=[
        '{"entries": [{"type":"expense","amount":35,"currency":"CNY","account":"支付宝","category":"餐饮","occurred_at":"2026-04-15T10:00:00+08:00"}], "trades": []}',
    ])
    conn = _fake_ctx(env_setup)
    try:
        result = svc.parse(
            text="今天花了 35 支付宝",
            now_iso="2026-04-15T10:00:00+08:00", tz="Asia/Shanghai",
            accounts=[("支付宝", "payment", "CNY")],
            expense_categories=[("餐饮", "堂食外卖")],
            income_categories=[],
            holdings=None,
            tool_context=ToolContext(conn=conn),
            tool_registry=ToolRegistry(),
        )
    finally:
        conn.close()
    assert result.parsed["entries"][0]["amount"] == 35
    assert result.meta["tool_rounds"] == 1


def test_parse_with_one_tool_call_roundtrip(env_setup, auth_token):
    """LLM 先调一个 tool,再基于结果输出 JSON。"""
    # round 1: LLM 调 search_stock_by_code
    # round 2: LLM 看到 tool 结果后输出最终 JSON
    svc = _build_service(chat_responses=[
        '<tool_call>\n{"name": "search_stock_by_code", "arguments": {"code": "AAPL"}}\n</tool_call>',
        '{"entries": [], "trades": [{"action":"buy","symbol":"AAPL","quantity":100,"price":200,"currency":"USD","market":"us","account":"IBKR"}]}',
    ])
    conn = _fake_ctx(env_setup)
    try:
        result = svc.parse(
            text="买了 100 股 AAPL 200 美元",
            now_iso="2026-04-15T10:00:00+08:00", tz="Asia/Shanghai",
            accounts=[("IBKR", "investment", "USD")],
            expense_categories=[], income_categories=[],
            holdings=None,
            tool_context=ToolContext(conn=conn),
            tool_registry=ToolRegistry(),
        )
    finally:
        conn.close()
    assert result.meta["tool_rounds"] == 2
    assert len(result.parsed["trades"]) == 1
    assert result.parsed["trades"][0]["symbol"] == "AAPL"


def test_parse_tool_loop_exceeds_max_rounds(env_setup, auth_token):
    """LLM 一直调 tool 不肯停 → 抛 LLMServiceError。"""
    svc = LLMService(
        runner=FakeLLMRunner(chat_responses=[
            '<tool_call>{"name":"list_holdings","arguments":{}}</tool_call>',
        ] * 10),
        max_tool_rounds=3,
    )
    conn = _fake_ctx(env_setup)
    try:
        try:
            svc.parse(
                text="x",
                now_iso="2026-04-15T10:00:00+08:00", tz="Asia/Shanghai",
                accounts=[("支付宝", "payment", "CNY")],
                expense_categories=[], income_categories=[],
                holdings=None,
                tool_context=ToolContext(conn=conn),
                tool_registry=ToolRegistry(),
            )
            assert False, "expected LLMServiceError"
        except LLMServiceError as e:
            assert "tool loop exceeded" in str(e)
    finally:
        conn.close()


def test_parse_tool_call_executes_against_real_registry(env_setup, auth_token):
    """验证 tool 真的被调用(用 list_holdings,无副作用安全)。"""
    # LLM round 1: 调 list_holdings
    # LLM round 2: 基于结果生成最终 JSON
    svc = _build_service(chat_responses=[
        '<tool_call>{"name":"list_holdings","arguments":{}}</tool_call>',
        '{"entries": [], "trades": []}',
    ])
    conn = _fake_ctx(env_setup)
    try:
        result = svc.parse(
            text="我持仓有啥",
            now_iso="2026-04-15T10:00:00+08:00", tz="Asia/Shanghai",
            accounts=[("支付宝", "payment", "CNY")],
            expense_categories=[], income_categories=[],
            holdings=None,
            tool_context=ToolContext(conn=conn),
            tool_registry=ToolRegistry(),
        )
    finally:
        conn.close()
    assert result.meta["tool_rounds"] == 2
    # 第二轮 messages 应该含带 <tool_response> 标签的 user message
    runner = svc._runner  # type: ignore
    assert len(runner.chat_calls) == 2
    round2_messages = runner.chat_calls[1]
    tool_response_msgs = [m for m in round2_messages
                          if m["role"] == "user" and "<tool_response" in m["content"]]
    assert len(tool_response_msgs) == 1


def test_parse_without_tool_context_uses_legacy_path(env_setup, auth_token):
    """不提供 tool_context 时,落回老的单轮 generate 路径。"""
    svc = LLMService(
        runner=FakeLLMRunner(default_response='{"entries": [], "trades": []}'),
    )
    result = svc.parse(
        text="x",
        now_iso="2026-04-15T10:00:00+08:00", tz="Asia/Shanghai",
        accounts=[("支付宝", "payment", "CNY")],
        expense_categories=[], income_categories=[],
        holdings=None,
        # 故意不传 tool_context / tool_registry
    )
    assert result.meta["tool_rounds"] == 0  # 老路径


def test_tool_error_not_cached_allows_retry(env_setup, auth_token):
    """Tool 返回 {"error":...} 不应进 tool_cache → 下一轮同样 tool call 能真的重试
    (修复前:偶发 Sina 失败的 error 被缓存,LLM 再调死循环看同一个 fail 。"""
    from ledger_server.llm.tools import ToolDefinition, ToolRegistry

    call_count = {"n": 0}

    def flaky_tool(args: dict, ctx) -> dict:
        call_count["n"] += 1
        if call_count["n"] == 1:
            return {"error": "网络抖了"}
        return {"symbol": "AAPL", "name": "Apple Inc.", "market": "us", "currency": "USD"}

    registry = ToolRegistry(tools=[ToolDefinition(
        name="search_stock_by_code",
        description="t",
        parameters={"type": "object", "properties": {"code": {"type": "string"}}},
        execute=flaky_tool,
        brief_before=lambda a: "查",
        brief_after=lambda a, r: "err" if "error" in r else "ok",
    )])

    svc = _build_service(chat_responses=[
        # round 1: 调 tool
        '<tool_call>\n{"name": "search_stock_by_code", "arguments": {"code": "AAPL"}}\n</tool_call>',
        # round 2: 再调同样 tool (模拟 LLM 看到 error 决定重试)
        '<tool_call>\n{"name": "search_stock_by_code", "arguments": {"code": "AAPL"}}\n</tool_call>',
        # round 3: 拿到成功结果,输出 JSON
        '{"entries":[],"trades":[{"action":"buy","symbol":"AAPL","quantity":1,"price":100,"currency":"USD","market":"us","account":"IBKR"}]}',
    ])
    events: list[dict] = []
    conn = _fake_ctx(env_setup)
    try:
        svc.parse(
            text="买 1 股 AAPL",
            now_iso="2026-04-15T10:00:00+08:00", tz="Asia/Shanghai",
            accounts=[("IBKR", "investment", "USD")],
            expense_categories=[], income_categories=[],
            holdings=None,
            tool_context=ToolContext(conn=conn),
            tool_registry=registry,
            event_sink=events.append,
        )
    finally:
        conn.close()

    # 真的调了两次 (不是 cache 拿第一次的 error)
    assert call_count["n"] == 2, f"expected 2 executions, got {call_count['n']}"
    tool_ends = [e for e in events if e.get("type") == "tool_end"]
    assert len(tool_ends) == 2
    # 第一次 uncached (刚执行), 第二次也 uncached (error 没进 cache 所以重执行)
    assert tool_ends[0]["cached"] is False
    assert tool_ends[1]["cached"] is False


def test_tool_success_still_cached(env_setup, auth_token):
    """成功结果仍然进 cache,避免 LLM 无脑重复调同样的 success tool (死循环浪费时间)。"""
    from ledger_server.llm.tools import ToolDefinition, ToolRegistry

    call_count = {"n": 0}

    def ok_tool(args: dict, ctx) -> dict:
        call_count["n"] += 1
        return {"symbol": "AAPL", "name": "Apple", "market": "us", "currency": "USD"}

    registry = ToolRegistry(tools=[ToolDefinition(
        name="search_stock_by_code",
        description="t",
        parameters={"type": "object", "properties": {"code": {"type": "string"}}},
        execute=ok_tool,
        brief_before=lambda a: "查",
        brief_after=lambda a, r: "ok",
    )])

    svc = _build_service(chat_responses=[
        '<tool_call>\n{"name": "search_stock_by_code", "arguments": {"code": "AAPL"}}\n</tool_call>',
        '<tool_call>\n{"name": "search_stock_by_code", "arguments": {"code": "AAPL"}}\n</tool_call>',
        '{"entries":[],"trades":[{"action":"buy","symbol":"AAPL","quantity":1,"price":100,"currency":"USD","market":"us","account":"IBKR"}]}',
    ])
    events: list[dict] = []
    conn = _fake_ctx(env_setup)
    try:
        svc.parse(
            text="x", now_iso="2026-04-15T10:00:00+08:00", tz="Asia/Shanghai",
            accounts=[("IBKR", "investment", "USD")],
            expense_categories=[], income_categories=[],
            holdings=None,
            tool_context=ToolContext(conn=conn),
            tool_registry=registry,
            event_sink=events.append,
        )
    finally:
        conn.close()

    # 成功结果进 cache: 第二轮命中 cache,tool 只真跑了 1 次
    assert call_count["n"] == 1
    tool_ends = [e for e in events if e.get("type") == "tool_end"]
    assert tool_ends[0]["cached"] is False
    assert tool_ends[1]["cached"] is True

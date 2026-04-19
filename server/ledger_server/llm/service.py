"""组合 prompt 构造 + runner 调用 + JSON 解析。

M5e: 支持混合 tool calling。LLM 可以在最终输出 JSON 之前调用只读查询工具
（search_stock_by_code / get_stock_price / list_holdings）。
"""
from __future__ import annotations

import json
import time
from dataclasses import dataclass
from typing import Any, Callable

from .mlx_runner import LLMRunner
from .parser import extract_json, LLMParseError
from .prompt import build_prompt, build_system_prompt_with_tools
from .tools import ToolContext, ToolRegistry, extract_tool_calls


class LLMServiceError(Exception):
    """LLMService 整体失败（解析失败、runner 异常、或 tool loop 超限）。"""


@dataclass
class LLMParseResult:
    parsed: dict[str, Any]
    meta: dict[str, Any]


class LLMService:
    def __init__(self, runner: LLMRunner, max_tokens: int = 512,
                 max_tool_rounds: int = 3) -> None:
        self._runner = runner
        self._max_tokens = max_tokens
        self._max_tool_rounds = max_tool_rounds

    def parse(
        self,
        *,
        text: str,
        now_iso: str,
        tz: str,
        accounts: list[tuple[str, str, str]],
        expense_categories,
        income_categories,
        holdings: list[tuple[str, str, float, float, str]] | None = None,
        tool_context: ToolContext | None = None,
        tool_registry: ToolRegistry | None = None,
        event_sink: Callable[[dict], None] | None = None,
    ) -> LLMParseResult:
        """执行 LLM parse。若提供 tool_context+tool_registry 则启用 tool loop。"""

        if tool_context is not None and tool_registry is not None:
            return self._parse_with_tools(
                text=text, now_iso=now_iso, tz=tz,
                accounts=accounts,
                expense_categories=expense_categories,
                income_categories=income_categories,
                holdings=holdings,
                tool_context=tool_context,
                tool_registry=tool_registry,
                event_sink=event_sink,
            )

        # 无 tool 的老路径（保留用于 golden test 和简单场景）
        prompt = build_prompt(
            text=text, now_iso=now_iso, tz=tz,
            accounts=accounts,
            expense_categories=expense_categories,
            income_categories=income_categories,
            holdings=holdings,
        )
        t0 = time.time()
        try:
            raw = self._runner.generate(prompt, max_tokens=self._max_tokens)
        except Exception as e:
            raise LLMServiceError(f"runner failed: {e}") from e
        latency_ms = int((time.time() - t0) * 1000)

        try:
            parsed = extract_json(raw)
        except LLMParseError as e:
            raise LLMServiceError(f"parse failed: {e}") from e

        return LLMParseResult(
            parsed=parsed,
            meta={
                "model_id": self._runner.model_id,
                "prompt_len": len(prompt),
                "latency_ms": latency_ms,
                "raw_output_len": len(raw),
                "tool_rounds": 0,
            },
        )

    # ------------------------------------------------------------
    # Tool loop 路径
    # ------------------------------------------------------------

    def _parse_with_tools(
        self, *,
        text: str, now_iso: str, tz: str,
        accounts, expense_categories, income_categories, holdings,
        tool_context: ToolContext,
        tool_registry: ToolRegistry,
        event_sink: Callable[[dict], None] | None = None,
    ) -> LLMParseResult:
        def emit(ev: dict) -> None:
            if event_sink is not None:
                event_sink(ev)

        system_prompt = build_system_prompt_with_tools(
            now_iso=now_iso, tz=tz,
            accounts=accounts,
            expense_categories=expense_categories,
            income_categories=income_categories,
            holdings=holdings,
        )
        messages: list[dict] = [
            {"role": "system", "content": system_prompt},
            {"role": "user", "content": text},
        ]
        tools_schema = tool_registry.schemas()

        rounds = 0
        last_raw = ""
        round_log: list[dict] = []
        # 缓存已执行过的 tool call 结果（防本地模型重复调用浪费时间）
        tool_cache: dict[str, dict] = {}
        # 记录上一轮的 tool_call 签名,用于检测死循环
        prev_call_signatures: set[str] = set()
        t0 = time.time()

        emit({"type": "started", "round": rounds})

        while rounds < self._max_tool_rounds:
            rounds += 1
            emit({"type": "round_start", "round": rounds})
            is_last_round = rounds == self._max_tool_rounds
            try:
                raw = self._runner.generate_chat(
                    messages, tools=tools_schema, max_tokens=self._max_tokens,
                )
            except Exception as e:
                raise LLMServiceError(f"runner failed on round {rounds}: {e}") from e
            last_raw = raw

            calls = extract_tool_calls(raw)
            round_log.append({
                "round": rounds,
                "raw_head": raw[:200],
                "num_tool_calls": len(calls),
                "tool_names": [c.name for c in calls],
            })
            if not calls:
                emit({"type": "finalizing", "round": rounds})
                try:
                    parsed = extract_json(raw)
                except LLMParseError as e:
                    raise LLMServiceError(
                        f"final JSON parse failed after {rounds} rounds: {e}; rounds={round_log}"
                    ) from e
                return LLMParseResult(
                    parsed=parsed,
                    meta={
                        "model_id": self._runner.model_id,
                        "latency_ms": int((time.time() - t0) * 1000),
                        "raw_output_len": len(raw),
                        "tool_rounds": rounds,
                        "round_log": round_log,
                    },
                )

            # 检测死循环：如果本轮的 tool calls 和上一轮**完全相同** → 本地模型卡住了
            current_signatures = {
                f"{c.name}:{json.dumps(c.arguments, sort_keys=True, ensure_ascii=False)}"
                for c in calls
            }
            is_loop = bool(prev_call_signatures) and current_signatures == prev_call_signatures
            prev_call_signatures = current_signatures

            if is_loop:
                emit({"type": "loop_warning", "round": rounds})

            # 把本轮 assistant 输出追加
            messages.append({"role": "assistant", "content": raw})

            tool_results_block_parts: list[str] = []
            for idx, call in enumerate(calls):
                call_id = f"{rounds}.{idx}"
                brief_in = tool_registry.brief_for_call(call.name, call.arguments)
                emit({"type": "tool_start", "round": rounds, "call_id": call_id,
                      "tool": call.name, "brief": brief_in})
                key = f"{call.name}:{json.dumps(call.arguments, sort_keys=True, ensure_ascii=False)}"
                cached = key in tool_cache
                if cached:
                    result = tool_cache[key]
                    cached_hint = "[注意] 这个工具本次对话已经调用过,以下是之前的返回结果。请直接用它,不要再调此工具。\n\n"
                    ms = 0
                else:
                    t_call = time.time()
                    result = tool_registry.execute(call.name, call.arguments, tool_context)
                    ms = int((time.time() - t_call) * 1000)
                    # 只 cache 成功结果。error result (如偶发 Sina 5xx / 超时) 不进 cache,
                    # 让 LLM 下一轮重调同样的 tool 时能真的重试,而不是死循环看同一个失败。
                    if "error" not in result:
                        tool_cache[key] = result
                    cached_hint = ""
                brief_out = tool_registry.brief_for_result(call.name, call.arguments, result)
                emit({"type": "tool_end", "round": rounds, "call_id": call_id,
                      "tool": call.name, "brief": brief_out, "cached": cached, "ms": ms})
                tool_results_block_parts.append(
                    f'<tool_response name="{call.name}">\n'
                    f'{cached_hint}'
                    f'{json.dumps(result, ensure_ascii=False)}\n'
                    f'</tool_response>'
                )
            combined = "\n".join(tool_results_block_parts)

            # 提示升级：倒数第二轮 或 检测到死循环 → 强提示
            is_final_warn_round = (rounds == self._max_tool_rounds - 1) or is_loop
            if is_final_warn_round:
                combined += (
                    "\n\n[SYSTEM] 请停止调用工具,基于以上所有 <tool_response> 的信息,"
                    "**直接输出最终 JSON**(以 `{` 开头,**不要**再输出 <tool_call>)。"
                )

            messages.append({"role": "user", "content": combined})

        raise LLMServiceError(
            f"tool loop exceeded max_rounds={self._max_tool_rounds}; "
            f"round_log={round_log}; last_raw_head={last_raw[:200]}"
        )

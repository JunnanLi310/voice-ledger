"""从 LLM 的自由文本输出里抽取严格 JSON。"""
from __future__ import annotations

import json
import re
from typing import Any


class LLMParseError(Exception):
    """LLM 输出无法解析成 JSON。"""


# 匹配最外层花括号（简单贪婪匹配，再结合 json.loads 验证）
_CODE_FENCE_RE = re.compile(r"```(?:json)?\s*(\{.*?\})\s*```", re.DOTALL)
_OBJECT_START_RE = re.compile(r"\{")


def extract_json(raw: str) -> dict[str, Any]:
    """
    解析策略（按优先级尝试）：
    1. 整体是合法 JSON → 直接 loads
    2. 包在 ```json ... ``` 里 → 取代码块内 JSON
    3. 从第一个 '{' 开始，逐步扩展直到能解析（处理前后带解释文字的情况）
    如果全部失败，raise LLMParseError。
    """
    s = raw.strip()
    if not s:
        raise LLMParseError("empty LLM output")

    # 1. plain JSON
    try:
        obj = json.loads(s)
        if isinstance(obj, dict):
            return obj
    except json.JSONDecodeError:
        pass

    # 2. code fence
    m = _CODE_FENCE_RE.search(s)
    if m:
        try:
            obj = json.loads(m.group(1))
            if isinstance(obj, dict):
                return obj
        except json.JSONDecodeError:
            pass

    # 3. 在文本里扫描 { 并尝试匹配括号平衡
    for start in _iter_brace_starts(s):
        obj = _try_parse_balanced(s, start)
        if obj is not None:
            return obj

    raise LLMParseError(f"could not extract JSON from output: {raw[:200]!r}")


def _iter_brace_starts(s: str):
    for m in _OBJECT_START_RE.finditer(s):
        yield m.start()


def _try_parse_balanced(s: str, start: int) -> dict[str, Any] | None:
    """从 s[start] 开始扫描括号平衡的子串，尝试 json.loads。"""
    depth = 0
    in_string = False
    escape = False
    for i in range(start, len(s)):
        ch = s[i]
        if escape:
            escape = False
            continue
        if ch == "\\":
            escape = True
            continue
        if ch == '"':
            in_string = not in_string
            continue
        if in_string:
            continue
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                candidate = s[start:i + 1]
                try:
                    obj = json.loads(candidate)
                    return obj if isinstance(obj, dict) else None
                except json.JSONDecodeError:
                    return None
    return None

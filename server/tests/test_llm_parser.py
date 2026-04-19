import pytest
from ledger_server.llm.parser import extract_json, LLMParseError


def test_plain_json_parses():
    out = '{"type":"expense","amount":35}'
    assert extract_json(out) == {"type": "expense", "amount": 35}


def test_json_inside_code_fence():
    out = """这是我的判断：
```json
{"type":"expense","amount":35}
```
"""
    assert extract_json(out) == {"type": "expense", "amount": 35}


def test_json_with_leading_and_trailing_prose():
    out = """根据用户输入，我解析为:
    {"type":"expense","amount":35,"currency":"CNY"}
    这就是结果。"""
    got = extract_json(out)
    assert got["type"] == "expense"
    assert got["amount"] == 35


def test_empty_output_raises():
    with pytest.raises(LLMParseError):
        extract_json("")


def test_no_json_raises():
    with pytest.raises(LLMParseError):
        extract_json("抱歉我不能回答这个问题")


def test_invalid_json_raises():
    with pytest.raises(LLMParseError):
        extract_json('{"type":"expense","amount":35,')  # 不闭合


def test_multiple_json_picks_first():
    """LLM 有时会输出多段 JSON；取第一段可解析的。"""
    out = '{"a":1} 然后 {"b":2}'
    assert extract_json(out) == {"a": 1}

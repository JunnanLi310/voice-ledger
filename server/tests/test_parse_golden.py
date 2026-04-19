"""
使用真实 MLX 模型跑 golden 样本，计算准确率。

默认不跑（需要本机 MLX 模型）。手动运行：

    ./.venv/bin/pytest tests/test_parse_golden.py -v -m llm

样本文件：server/golden_parse_cases.jsonl
"""
import json
import os
from pathlib import Path

import pytest


_GOLDEN_FILE = Path(__file__).parent.parent / "golden_parse_cases.jsonl"


def _load_golden():
    if not _GOLDEN_FILE.exists():
        return []
    with _GOLDEN_FILE.open() as f:
        return [json.loads(line) for line in f if line.strip()]


@pytest.mark.llm
@pytest.mark.parametrize("case", _load_golden(), ids=lambda c: c.get("id", "?"))
def test_golden_case(case, monkeypatch, tmp_path):
    """每条 golden 样本独立跑，LLM 真调用。"""
    from ledger_server.config import get_settings
    from ledger_server.llm.mlx_runner import MLXRunner
    from ledger_server.llm.service import LLMService

    monkeypatch.setenv("LEDGER_AUTH_TOKEN", "x")
    monkeypatch.setenv("LEDGER_DB_PATH", str(tmp_path / "g.db"))
    get_settings.cache_clear()
    settings = get_settings()

    # 构造 MLX runner（会加载模型，慢，但测试级别只跑一次整个文件 via fixture？
    # 这里为了简单每个 case 各自加载；实际可以用 session-scoped fixture 优化）
    runner = MLXRunner(settings.mlx_model)
    svc = LLMService(runner=runner)

    result = svc.parse(
        text=case["text"],
        now_iso="2026-04-15T10:00:00+08:00",
        tz="Asia/Shanghai",
        accounts=[
            ("支付宝", "payment", "CNY"),
            ("微信", "payment", "CNY"),
            ("招行储蓄卡", "bank", "CNY"),
        ],
        expense_categories=["餐饮", "交通", "购物", "房租", "其他"],
        income_categories=["工资", "奖金", "红包", "其他"],
    )

    parsed = result.parsed
    expected = case["expected"]

    # M5a：顶层格式 {"entries": [...]}。golden expected 每笔只写关键字段,
    # 断言每笔期望的字段都能在对应下标的 parsed entry 里匹配到。
    exp_entries = expected.get("entries", [])
    got_entries = parsed.get("entries", []) if isinstance(parsed, dict) else []
    assert len(got_entries) == len(exp_entries), (
        f"case {case['id']}: entries count got={len(got_entries)} expected={len(exp_entries)}"
    )

    def _match(got_val, exp_val):
        if isinstance(exp_val, (int, float)) and isinstance(got_val, (int, float)):
            return abs(got_val - exp_val) < 0.01
        return got_val == exp_val

    for idx, (got, exp) in enumerate(zip(got_entries, exp_entries)):
        for key, exp_value in exp.items():
            got_value = got.get(key) if isinstance(got, dict) else None
            assert _match(got_value, exp_value), (
                f"case {case['id']} entry[{idx}]: key={key} got={got_value!r} expected={exp_value!r}"
            )

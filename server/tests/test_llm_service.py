import pytest
from ledger_server.llm.service import LLMService, LLMServiceError
from ledger_server.llm.mlx_runner import FakeLLMRunner


ACCOUNTS = [("支付宝", "payment", "CNY")]
EXPENSE = ["餐饮"]
INCOME = ["工资"]


def test_service_returns_parsed_dict_and_meta():
    runner = FakeLLMRunner(default_response='{"type":"expense","amount":35}')
    svc = LLMService(runner=runner)
    result = svc.parse(
        text="今天花了35块",
        now_iso="2026-04-15T10:00:00+08:00",
        tz="Asia/Shanghai",
        accounts=ACCOUNTS,
        expense_categories=EXPENSE,
        income_categories=INCOME,
    )
    assert result.parsed == {"type": "expense", "amount": 35}
    assert result.meta["model_id"] == "fake-runner"
    assert result.meta["prompt_len"] > 0
    assert result.meta["latency_ms"] >= 0


def test_service_raises_when_json_unparseable():
    runner = FakeLLMRunner(default_response="抱歉我不能")
    svc = LLMService(runner=runner)
    with pytest.raises(LLMServiceError):
        svc.parse(
            text="x", now_iso="t", tz="Asia/Shanghai",
            accounts=ACCOUNTS, expense_categories=EXPENSE, income_categories=INCOME,
        )


def test_service_prompt_is_passed_to_runner():
    runner = FakeLLMRunner(default_response='{"type":"expense","amount":1}')
    svc = LLMService(runner=runner)
    svc.parse(
        text="今天花了1块", now_iso="t", tz="Asia/Shanghai",
        accounts=ACCOUNTS, expense_categories=EXPENSE, income_categories=INCOME,
    )
    assert len(runner.calls) == 1
    assert "今天花了1块" in runner.calls[0]
    assert "支付宝 (payment, CNY)" in runner.calls[0]

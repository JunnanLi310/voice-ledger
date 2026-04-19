import pytest
from pydantic import ValidationError
from ledger_server.models import (
    AccountIn, CategoryIn, EntryManualIn, ParseIn
)


def test_account_in_valid():
    a = AccountIn(name="支付宝", type="payment", currency="CNY", initial_balance=100.0)
    assert a.name == "支付宝"


def test_account_in_rejects_bad_type():
    with pytest.raises(ValidationError):
        AccountIn(name="x", type="bogus", currency="CNY", initial_balance=0)


def test_category_in_valid():
    c = CategoryIn(name="餐饮", kind="expense")
    assert c.kind == "expense"


def test_category_in_rejects_bad_kind():
    with pytest.raises(ValidationError):
        CategoryIn(name="x", kind="weird")


def test_entry_manual_expense_requires_category():
    with pytest.raises(ValidationError):
        EntryManualIn(
            type="expense", amount=10, currency="CNY",
            account_id="a1", occurred_at=1700000000,
        )


def test_entry_manual_transfer_requires_counter():
    with pytest.raises(ValidationError):
        EntryManualIn(
            type="transfer", amount=10, currency="CNY",
            account_id="a1", occurred_at=1700000000,
        )


def test_entry_manual_transfer_forbids_category():
    with pytest.raises(ValidationError):
        EntryManualIn(
            type="transfer", amount=10, currency="CNY",
            account_id="a1", counter_account_id="a2", category_id="c1",
            occurred_at=1700000000,
        )


def test_entry_manual_amount_positive():
    with pytest.raises(ValidationError):
        EntryManualIn(
            type="expense", amount=-1, currency="CNY",
            account_id="a1", category_id="c1", occurred_at=1700000000,
        )


def test_parse_in_valid():
    p = ParseIn(text="今天花了35块", now_ts=1700000000, tz="Asia/Shanghai")
    assert p.text == "今天花了35块"

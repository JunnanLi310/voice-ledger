from ledger_server.validators import validate_parsed_entry, ValidationResult


ACCOUNTS = {
    "a-alipay": {"id": "a-alipay", "name": "支付宝", "currency": "CNY"},
    "a-cmb": {"id": "a-cmb", "name": "招行储蓄卡", "currency": "CNY"},
}
# validate_parsed_entry 按 name 索引账户，所以构造 name→dict 的映射
ACCOUNTS_BY_NAME = {v["name"]: v for v in ACCOUNTS.values()}
CATEGORIES_EXPENSE = {
    "餐饮": {"id": "c-food", "name": "餐饮", "kind": "expense"},
}
CATEGORIES_INCOME = {
    "工资": {"id": "c-salary", "name": "工资", "kind": "income"},
}


def test_happy_expense_passes():
    payload = {
        "type": "expense", "amount": 35.0, "currency": "CNY",
        "account": "支付宝", "category": "餐饮", "merchant": "星巴克",
        "occurred_at": "2026-04-15T10:00:00+08:00",
        "counter_account": None, "note": None, "suggested_new_category": None,
    }
    res = validate_parsed_entry(payload, ACCOUNTS_BY_NAME, CATEGORIES_EXPENSE, CATEGORIES_INCOME)
    assert res.is_valid
    assert res.status == "confirmed"
    assert res.account_id == "a-alipay"
    assert res.category_id == "c-food"
    assert res.amount == 35.0
    assert res.fx_rate_to_base == 1.0  # CNY


def test_json_not_dict_fails():
    res = validate_parsed_entry("not a dict", ACCOUNTS_BY_NAME, CATEGORIES_EXPENSE, CATEGORIES_INCOME)
    assert not res.is_valid
    assert res.status == "pending_review"
    assert "not a dict" in " ".join(res.issues).lower() or "object" in " ".join(res.issues).lower()


def test_missing_amount_fails():
    payload = {
        "type": "expense", "amount": None, "currency": "CNY",
        "account": "支付宝", "category": "餐饮",
    }
    res = validate_parsed_entry(payload, ACCOUNTS_BY_NAME, CATEGORIES_EXPENSE, CATEGORIES_INCOME)
    assert not res.is_valid
    assert any("amount" in i for i in res.issues)


def test_zero_or_negative_amount_fails():
    payload = {"type": "expense", "amount": 0, "currency": "CNY",
               "account": "支付宝", "category": "餐饮"}
    res = validate_parsed_entry(payload, ACCOUNTS_BY_NAME, CATEGORIES_EXPENSE, CATEGORIES_INCOME)
    assert not res.is_valid


def test_unknown_account_fails():
    payload = {"type": "expense", "amount": 10, "currency": "CNY",
               "account": "不存在的账户", "category": "餐饮",
               "occurred_at": "2026-04-15T10:00:00+08:00"}
    res = validate_parsed_entry(payload, ACCOUNTS_BY_NAME, CATEGORIES_EXPENSE, CATEGORIES_INCOME)
    assert not res.is_valid
    assert any("account" in i.lower() for i in res.issues)


def test_unknown_category_moves_to_suggested():
    payload = {"type": "expense", "amount": 10, "currency": "CNY",
               "account": "支付宝", "category": "美食",  # 列表里是"餐饮"，不是"美食"
               "occurred_at": "2026-04-15T10:00:00+08:00"}
    res = validate_parsed_entry(payload, ACCOUNTS_BY_NAME, CATEGORIES_EXPENSE, CATEGORIES_INCOME)
    assert not res.is_valid
    assert res.status == "pending_review"
    assert res.suggested_category == "美食"
    assert res.category_id is None


def test_transfer_requires_counter_account():
    payload = {"type": "transfer", "amount": 100, "currency": "CNY",
               "account": "支付宝", "counter_account": None,
               "occurred_at": "2026-04-15T10:00:00+08:00"}
    res = validate_parsed_entry(payload, ACCOUNTS_BY_NAME, CATEGORIES_EXPENSE, CATEGORIES_INCOME)
    assert not res.is_valid


def test_transfer_counter_must_exist():
    payload = {"type": "transfer", "amount": 100, "currency": "CNY",
               "account": "支付宝", "counter_account": "不存在",
               "occurred_at": "2026-04-15T10:00:00+08:00"}
    res = validate_parsed_entry(payload, ACCOUNTS_BY_NAME, CATEGORIES_EXPENSE, CATEGORIES_INCOME)
    assert not res.is_valid


def test_transfer_happy_path():
    payload = {"type": "transfer", "amount": 100, "currency": "CNY",
               "account": "支付宝", "counter_account": "招行储蓄卡",
               "category": None,
               "occurred_at": "2026-04-15T10:00:00+08:00"}
    res = validate_parsed_entry(payload, ACCOUNTS_BY_NAME, CATEGORIES_EXPENSE, CATEGORIES_INCOME)
    assert res.is_valid
    assert res.counter_account_id == "a-cmb"
    assert res.category_id is None


def test_non_cny_currency_accepted_but_no_fx_rate_set():
    """validator 不再为非 CNY 判失败；FX 查询交给路由。"""
    payload = {"type": "expense", "amount": 20, "currency": "USD",
               "account": "支付宝", "category": "餐饮",
               "occurred_at": "2026-04-15T10:00:00+08:00"}
    res = validate_parsed_entry(payload, ACCOUNTS_BY_NAME, CATEGORIES_EXPENSE, CATEGORIES_INCOME)
    # validator 层面，USD 是 SUPPORTED_CURRENCIES 里的；其它字段都 OK
    # 所以这里应该 is_valid=True，fx_rate_to_base 留空等路由填
    assert res.is_valid
    assert res.currency == "USD"
    assert res.fx_rate_to_base is None  # 路由侧通过 FXService 填


def test_unsupported_currency_fails():
    payload = {"type": "expense", "amount": 20, "currency": "BTC",
               "account": "支付宝", "category": "餐饮",
               "occurred_at": "2026-04-15T10:00:00+08:00"}
    res = validate_parsed_entry(payload, ACCOUNTS_BY_NAME, CATEGORIES_EXPENSE, CATEGORIES_INCOME)
    assert not res.is_valid


def test_invalid_occurred_at_fails():
    payload = {"type": "expense", "amount": 10, "currency": "CNY",
               "account": "支付宝", "category": "餐饮",
               "occurred_at": "不是日期"}
    res = validate_parsed_entry(payload, ACCOUNTS_BY_NAME, CATEGORIES_EXPENSE, CATEGORIES_INCOME)
    assert not res.is_valid

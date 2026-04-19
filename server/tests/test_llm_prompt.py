from ledger_server.llm.prompt import build_prompt


def test_prompt_contains_core_instructions():
    p = build_prompt(
        text="今天花了35块",
        now_iso="2026-04-15T10:00:00+08:00",
        tz="Asia/Shanghai",
        accounts=[("支付宝", "payment", "CNY")],
        expense_categories=["餐饮"],
        income_categories=["工资"],
    )
    assert "只输出 JSON" in p
    assert "今天花了35块" in p
    assert "2026-04-15T10:00:00+08:00" in p
    assert "Asia/Shanghai" in p


def test_prompt_lists_accounts_with_type_and_currency():
    p = build_prompt(
        text="x",
        now_iso="t",
        tz="Asia/Shanghai",
        accounts=[
            ("支付宝", "payment", "CNY"),
            ("招行储蓄卡", "bank", "CNY"),
            ("盈透证券", "investment", "USD"),
        ],
        expense_categories=["餐饮"],
        income_categories=["工资"],
    )
    assert "支付宝 (payment, CNY)" in p
    assert "招行储蓄卡 (bank, CNY)" in p
    assert "盈透证券 (investment, USD)" in p


def test_prompt_lists_expense_and_income_categories_separately():
    p = build_prompt(
        text="x", now_iso="t", tz="Asia/Shanghai",
        accounts=[("a", "cash", "CNY")],
        expense_categories=["餐饮", "交通", "娱乐"],
        income_categories=["工资", "奖金"],
    )
    # 每个分类单独一行（M5c 支持 description 后改成 bullet 列表而非方括号）
    assert "- 餐饮" in p
    assert "- 交通" in p
    assert "- 娱乐" in p
    assert "- 工资" in p
    assert "- 奖金" in p


def test_prompt_includes_category_descriptions_when_provided():
    """M5c: 分类带 description 时,prompt 里应该列出"名字：描述"，帮 LLM 区分边界。"""
    p = build_prompt(
        text="x", now_iso="t", tz="Asia/Shanghai",
        accounts=[("a", "cash", "CNY")],
        expense_categories=[
            ("餐饮", "堂食、外卖、买菜食材"),
            ("交通", "公交、打车"),
        ],
        income_categories=[("工资", "基本工资")],
    )
    assert "餐饮：堂食、外卖、买菜食材" in p
    assert "交通：公交、打车" in p
    assert "工资：基本工资" in p


def test_prompt_allows_mixed_categories_with_and_without_description():
    """用户自定义的分类可能没 description —— 应该只列名字不报错。"""
    p = build_prompt(
        text="x", now_iso="t", tz="Asia/Shanghai",
        accounts=[("a", "cash", "CNY")],
        expense_categories=[
            ("餐饮", "堂食外卖"),
            ("用户自定义", None),
        ],
        income_categories=[("工资", None)],
    )
    assert "餐饮：堂食外卖" in p
    assert "- 用户自定义" in p
    assert "用户自定义：" not in p  # 没 description 不加冒号
    assert "- 工资" in p


def test_prompt_escapes_user_text_line_break():
    # 用户输入多行也应该原样塞入（不做特殊处理，LLM 自己处理）
    p = build_prompt(
        text="第一行\n第二行", now_iso="t", tz="Asia/Shanghai",
        accounts=[("a", "cash", "CNY")],
        expense_categories=["其他"], income_categories=["其他"],
    )
    assert "第一行" in p and "第二行" in p


def test_prompt_deterministic():
    """相同输入产生相同 prompt——对测试与缓存友好。"""
    kwargs = dict(
        text="x", now_iso="t", tz="Asia/Shanghai",
        accounts=[("a", "cash", "CNY")],
        expense_categories=["餐饮"], income_categories=["工资"],
    )
    assert build_prompt(**kwargs) == build_prompt(**kwargs)

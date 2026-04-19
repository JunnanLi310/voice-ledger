"""把 LLM 输出的 dict 按 6 条规则清洗、验证，生成 entry 所需的字段。"""
from __future__ import annotations

from dataclasses import dataclass, field
from datetime import datetime
from typing import Any, Literal


SUPPORTED_CURRENCIES = {"CNY", "USD", "HKD", "SGD", "JPY", "KRW", "EUR"}


@dataclass
class ValidationResult:
    """校验后的规范化数据 + 状态。

    即便 is_valid=False，只要能提取的字段都会尽量填上，让 entry 依然可入库（status=pending_review）。
    """
    # 规范化后的字段（用于 INSERT）
    type: str | None = None
    amount: float | None = None
    currency: str | None = None
    account_id: str | None = None
    counter_account_id: str | None = None
    category_id: str | None = None
    suggested_category: str | None = None
    merchant: str | None = None
    note: str | None = None
    occurred_at: int | None = None  # epoch seconds
    fx_rate_to_base: float | None = None

    # 状态
    status: Literal["confirmed", "pending_review"] = "pending_review"
    issues: list[str] = field(default_factory=list)

    @property
    def is_valid(self) -> bool:
        return self.status == "confirmed"


def validate_parsed_entry(
    raw: Any,
    accounts_by_name: dict[str, dict],
    categories_expense_by_name: dict[str, dict],
    categories_income_by_name: dict[str, dict],
) -> ValidationResult:
    """6 条规则：
    1. 输入必须是 dict（JSON object）
    2. amount 是数字且 > 0
    3. account 必须在账户表（按名字查，exact match）
    4. category（expense/income 时）必须在分类表；对不上就挪到 suggested_category
    5. transfer 必须有 counter_account 且在账户表
    6. currency 在支持列表里；fx_rate_to_base 只有 CNY 能算 1.0，其他 pending_review

    任何一条失败都标 pending_review，但不 raise；尽量收集信息以便人工补全。
    """
    res = ValidationResult()

    # Rule 1: must be dict
    if not isinstance(raw, dict):
        res.issues.append("LLM output is not a JSON object")
        return res

    # type
    t = raw.get("type")
    if t not in ("expense", "income", "transfer"):
        res.issues.append(f"invalid type: {t!r}")
    else:
        res.type = t

    # Rule 2: amount
    amt = raw.get("amount")
    try:
        amt_f = float(amt) if amt is not None else None
    except (TypeError, ValueError):
        amt_f = None
    if amt_f is None or amt_f <= 0:
        res.issues.append(f"invalid amount: {amt!r}")
    else:
        res.amount = amt_f

    # Rule 6 (part a): currency supported
    ccy = raw.get("currency")
    if ccy not in SUPPORTED_CURRENCIES:
        res.issues.append(f"unsupported currency: {ccy!r}")
    else:
        res.currency = ccy

    # Rule 3: account exists
    acc_name = raw.get("account")
    if isinstance(acc_name, str) and acc_name in accounts_by_name:
        res.account_id = accounts_by_name[acc_name]["id"]
    else:
        res.issues.append(f"account not found: {acc_name!r}")

    # Rule 5: counter_account for transfer
    if t == "transfer":
        counter_name = raw.get("counter_account")
        if isinstance(counter_name, str) and counter_name in accounts_by_name:
            res.counter_account_id = accounts_by_name[counter_name]["id"]
        else:
            res.issues.append(f"counter_account not found: {counter_name!r}")
        # transfer 不应有 category
        if raw.get("category"):
            res.issues.append("transfer should not have category")
    else:
        # Rule 4: expense/income category
        if t in ("expense", "income"):
            cat_name = raw.get("category")
            cat_table = categories_expense_by_name if t == "expense" else categories_income_by_name
            if isinstance(cat_name, str) and cat_name in cat_table:
                res.category_id = cat_table[cat_name]["id"]
            elif cat_name:
                # 分类列表里没有，挪到 suggested
                res.suggested_category = cat_name
                res.issues.append(f"category not in list: {cat_name!r} (moved to suggested)")
            else:
                res.issues.append("category missing")

    # merchant / note 是可选字段
    m = raw.get("merchant")
    res.merchant = m if isinstance(m, str) and m.strip() else None
    n = raw.get("note")
    res.note = n if isinstance(n, str) and n.strip() else None

    # suggested_new_category 也可能是 LLM 自主给的
    if not res.suggested_category:
        s = raw.get("suggested_new_category")
        if isinstance(s, str) and s.strip():
            res.suggested_category = s

    # occurred_at
    occ = raw.get("occurred_at")
    if isinstance(occ, str):
        try:
            dt = datetime.fromisoformat(occ.replace("Z", "+00:00"))
            res.occurred_at = int(dt.timestamp())
        except ValueError:
            res.issues.append(f"invalid occurred_at: {occ!r}")
    else:
        res.issues.append(f"occurred_at missing or not string: {occ!r}")

    # Rule 6 (part b): fx rate
    # M4a 起：CNY 直接 1.0；非 CNY 留空，由路由调用 FXService 在入库前填。
    # 不支持币种已经在上面检查里记过了。
    if res.currency == "CNY":
        res.fx_rate_to_base = 1.0

    # 最终判定
    if not res.issues:
        res.status = "confirmed"
    else:
        res.status = "pending_review"

    return res

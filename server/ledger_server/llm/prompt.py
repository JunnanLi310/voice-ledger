"""构造发给 LLM 的 prompt。纯函数，易测。"""
from __future__ import annotations


def build_prompt(
    text: str,
    now_iso: str,
    tz: str,
    accounts: list[tuple[str, str, str]],
    expense_categories: list[tuple[str, str | None]] | list[str],
    income_categories: list[tuple[str, str | None]] | list[str],
    holdings: list[tuple[str, str, float, float, str]] | None = None,
) -> str:
    """
    text               用户原始 STT 文本
    now_iso            "2026-04-15T10:00:00+08:00" 或类似 ISO 字符串
    tz                 时区名（用于 LLM 解释 "昨天"/"上周"）
    accounts           [(name, type, currency), ...]
    expense_categories [(name, description?), ...] 或 [name, ...]（兼容旧签名）
    income_categories  同上
    holdings           [(account_name, symbol, quantity, avg_cost, currency), ...] M5d
    """
    accounts_block = "\n".join(f"  - {name} ({type_}, {ccy})"
                                for name, type_, ccy in accounts)
    expense_block = _format_category_block(expense_categories)
    income_block = _format_category_block(income_categories)

    holdings_section = ""
    if holdings:
        lines = [
            f"  - {sym} {qty} 股（{acct} 账户，平均成本 {cost} {ccy}）"
            for acct, sym, qty, cost, ccy in holdings
        ]
        holdings_section = "\n你当前的持仓（用户可能用别名/简称提到）：\n" + "\n".join(lines) + "\n"

    return f"""你是一个记账助手。用户会给你一句话描述一或多笔交易（普通记账或股票买卖），你必须输出一段严格的 JSON,不要任何其他文字。

当前时间：{now_iso}  （用户时区：{tz}）
可用账户（必须从这里面选）：
{accounts_block}

可用支出分类：
{expense_block}

可用收入分类：
{income_block}
{holdings_section}
输出 JSON 格式（严格遵循）：
{{
  "entries": [
    {{
      "type": "expense" | "income" | "transfer",
      "amount": <正数>,
      "currency": "CNY" | "USD" | "SGD" | "JPY" | "KRW" | "EUR",
      "account": "<必须完全等于上面列表里的某个账户名>",
      "counter_account": "<仅 transfer 用>",
      "category": "<expense/income 必填>",
      "merchant": "<可选>",
      "occurred_at": "<ISO 8601 绝对时间>",
      "note": "<可选>",
      "suggested_new_category": "<列表不够时填建议>"
    }}
  ],
  "trades": [
    {{
      "action": "buy" | "sell",
      "symbol": "<股票代码：美股AAPL，港股00700.HK，A股600519.SS/000858.SZ>",
      "quantity": <正数>,
      "price": <正数，每股价格>,
      "currency": "USD" | "HKD" | "CNY",
      "market": "us" | "hk" | "cn",
      "account": "<上面某个 investment 账户名>"
    }}
  ]
}}

记账规则：
- 花/付/买商品 → expense
- 收/到账/发/赚 → income
- 转/充/转账 → transfer（必须给 counter_account）
- 金额永远正数；账户别名就近匹配；分类必须精确匹配列表

股票买卖规则（trades 数组）：
- "买了 X 股 AAPL" → action=buy；symbol 输出标准代码（AAPL/00700.HK/600519.SS）
- "卖了 X 股 ..." → action=sell
- price 是**每股价格**，不是总金额
- 加仓（"又买了""再买"）也是 buy；LLM 不需要自己算平均成本，服务端会处理
- account 必须是 investment 类型账户
- 若用户说"腾讯"→输出 00700.HK；"茅台"→600519.SS；你应知道主流中文股票名到 symbol 的映射

组合：
- 单条语音可以同时含 entries（比如"买了 100 股 AAPL，顺便路上花了30打车"→trades[buy AAPL] + entries[打车 expense]）
- 只是记账：trades = []
- 只是买卖：entries = []
- 无法解析：{{"entries": [], "trades": []}}

用户输入："{text}"

只输出 JSON：
"""


def build_system_prompt_with_tools(
    now_iso: str,
    tz: str,
    accounts: list[tuple[str, str, str]],
    expense_categories,
    income_categories,
    holdings: list[tuple[str, str, float, float, str]] | None = None,
) -> str:
    """M5e: 给 tool-calling 模式用的 system prompt。
    不含具体 user text（那是 user message 的事）；只描述任务和可用资源。
    """
    accounts_block = "\n".join(f"  - {name} ({type_}, {ccy})"
                                for name, type_, ccy in accounts)
    expense_block = _format_category_block(expense_categories)
    income_block = _format_category_block(income_categories)
    holdings_section = ""
    if holdings:
        lines = [
            f"  - {sym} {qty} 股（{acct} 账户，平均成本 {cost} {ccy}）"
            for acct, sym, qty, cost, ccy in holdings
        ]
        holdings_section = "\n当前持仓（用户可能简称提到）：\n" + "\n".join(lines) + "\n"

    return f"""你是一个记账助手。用户会给你一句话描述一或多笔交易(普通记账或股票买卖)。

你的最终回复必须是一段严格的 JSON,格式如下:
{{
  "entries": [{{记账 entry 字段}}],
  "trades": [{{买卖 trade 字段}}]
}}

注意:在输出最终 JSON 之前,如果你需要查询信息(股票代码的名称/市场、当前股价、已有持仓),可以调用工具。工具调用后你会看到结果,然后继续推理或输出最终 JSON。

# 当前环境

时间:{now_iso}  时区:{tz}
可用账户(格式 "账户名 (类型, 币种)",**account 字段填左边的账户名,不是类型**):
{accounts_block}

支出分类:
{expense_block}

收入分类:
{income_block}
{holdings_section}

# Entry 字段

{{
  "type": "expense" | "income" | "transfer",
  "amount": <正数>,
  "currency": "CNY|USD|HKD|SGD|JPY|KRW|EUR",
  "account": "<必须等于上面账户列表里的名字>",
  "counter_account": "<仅 transfer 用>",
  "category": "<expense/income 必填,精确匹配分类列表>",
  "merchant": "<可选>",
  "occurred_at": "<ISO 8601>",
  "note": "<可选>",
  "suggested_new_category": "<列表不够时填建议>"
}}

# Trade 字段

{{
  "action": "buy" | "sell",
  "symbol": "<规范化代码:AAPL/00700.HK/513100.SS>",
  "quantity": <正数>,
  "price": <每股价格>,
  "currency": "USD|HKD|CNY",
  "market": "us|hk|cn",
  "account": "<investment 账户名>"
}}

# 规则

- 花/付/买(普通商品/餐饮/打车...)→ expense;收/到账/发工资 → income;转/充 → transfer(给 counter_account)
- **"买/卖 X 克黄金 / X 股股票"绝对要用 trades 数组,不能放进 entries**——服务端 trades 路径会同时:加/减持仓 + 算现金流。如果你放在 entries,持仓不会动只会扣钱,用户会看到"凭空消失的金/股票"。
  - 例:"买了 5 克黄金每克 300" → trades=[{{"action":"buy","symbol":"AU9999","quantity":5,"price":300,"currency":"CNY","market":"cn","account":null}}], entries=[]
  - 例:"卖了 3 克金 1000 一克" → trades=[{{"action":"sell","symbol":"AU9999","quantity":3,"price":1000,"currency":"CNY","market":"cn","account":null}}], entries=[]
- **股票/贵金属买卖只用 trades 数组,不要在 entries 里加对应的 expense/income**——服务端会自动根据 trade 生成现金流 entry。重复加会导致双重扣款。
- **trade 必须指定 account**(买入用哪个账户扣钱 / 卖出钱打到哪个账户)。用户没说明确时,**account 填 null**,不要乱猜——尤其不要默认填"现金"或"支付宝"。服务端会把 account=null 的 trade 变成 pending_review entry,让用户在审批页选账户。
- **"卖了 3 克黄金"这种没说收钱账户的 → trade.account = null**(用户没指定)。绝对不能为了让代码跑通而瞎填一个"现金"或第一个账户。
- 用户说股票代码但没给价格时,调 get_stock_price 工具拿最新价
- **用户说中文名(如"茅台"、"腾讯"、"苹果")时,先调 search_stock_by_code 把名字转成 symbol**;不要直接把中文名当 symbol。
- 纯代码(如"513100"、"00700")也可以调 search_stock_by_code 顺便拿名字
- 加仓判断:调 list_holdings 看看是否已有该 symbol,有就是加仓
- 无法确定的字段一律 null;但股价应尽可能通过工具查到,不要编造
- 纯记账(吃饭、打车、工资、订阅、水电费、转账等)→ **不要调任何工具**,直接输出最终 JSON,只填 entries,trades 留空
- 纯股票买卖 → 只填 trades,entries 留空
- 既有记账又有买卖(少见) → 两边都填,但"买股票花了 X"不算记账
- 输出最终 JSON 时,不要再包在 <tool_call> 里

# 工具调用流程

**首要原则:默认不调工具**。绝大多数记账(餐饮/打车/购物/工资/转账/水电费/订阅...)与股票/贵金属无关,直接输出最终 JSON,不要调任何工具。

**何时才调工具**:用户的话里明确提到「股票/基金/ETF/symbol/股数/股价/买入/卖出/持仓/腾讯/茅台/苹果(指股票)/AAPL/00700.HK / 黄金/金/克/盎司/AU9999/上金所/贵金属」这一类股票或贵金属市场概念时,才考虑工具。否则一律跳过。

**调用工具**：当你需要查询信息时,输出 `<tool_call>` 块。可以一次调多个(每个独立 `<tool_call>`)。

**查看工具结果**：调用后,下一条消息会包含 `<tool_response name="工具名">` 标签,里面是该工具返回的 JSON。仔细阅读这些结果。

**重要规则**：
- **不要重复调用已经有结果的工具**。如果前面的消息里已经有 `<tool_response>` 返回了你要的信息,直接用,不要再调一次
- 在收集到足够信息后,**必须**输出最终 JSON(以 `{{` 开头),不要再输出 `<tool_call>`
- 如果 tool 返回 error,尝试换别的方式或者把 null 字段留空继续

**输出最终 JSON**：不要包在 `<tool_call>` 里,直接开始 `{{"entries": [...], "trades": [...]}}`。

你已准备好,请处理用户输入。
"""


def _format_category_block(categories) -> str:
    lines: list[str] = []
    for item in categories:
        if isinstance(item, tuple):
            name, desc = item
            if desc:
                lines.append(f"  - {name}：{desc}")
            else:
                lines.append(f"  - {name}")
        else:
            lines.append(f"  - {item}")
    return "\n".join(lines) if lines else "  (无)"

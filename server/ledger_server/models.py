from typing import Literal, Optional

from pydantic import BaseModel, Field, field_validator, model_validator


AccountType = Literal["cash", "bank", "payment", "credit", "investment", "metal"]
CategoryKind = Literal["expense", "income"]
EntryType = Literal["expense", "income", "transfer"]
EntryStatus = Literal["confirmed", "pending_review", "failed"]
EntrySource = Literal["voice", "manual", "imported"]
Currency = Literal["CNY", "USD", "HKD", "SGD", "JPY", "KRW", "EUR"]

# entries.suggested_category sentinel for trade entries awaiting user-chosen cash account.
# Excluded from LedgerStore.balance (iOS) so the placeholder amount doesn't falsely debit
# the fallback account.
TRADE_PENDING_SUGGESTED_CATEGORY = "trade_pending"


class AccountIn(BaseModel):
    name: str = Field(min_length=1, max_length=64)
    type: AccountType
    currency: Currency = "CNY"
    initial_balance: float = 0.0
    is_archived: bool = False


class AccountOut(BaseModel):
    id: str
    name: str
    type: AccountType
    currency: Currency
    initial_balance: float
    is_archived: bool
    created_at: int
    updated_at: int


class CategoryIn(BaseModel):
    name: str = Field(min_length=1, max_length=64)
    kind: CategoryKind
    is_archived: bool = False
    icon_name: Optional[str] = None      # M6 R1: SF Symbol 名称
    icon_color: Optional[str] = None     # M6 R1: SwiftUI 系统色 token


class CategoryOut(BaseModel):
    id: str
    name: str
    kind: CategoryKind
    is_archived: bool
    icon_name: Optional[str] = None      # M6 R1
    icon_color: Optional[str] = None     # M6 R1


class EntryManualIn(BaseModel):
    type: EntryType
    amount: float = Field(gt=0)
    currency: Currency
    account_id: str
    counter_account_id: Optional[str] = None
    category_id: Optional[str] = None
    merchant: Optional[str] = None
    note: Optional[str] = None
    occurred_at: int  # epoch seconds
    raw_text: Optional[str] = None

    @model_validator(mode="after")
    def _shape_by_type(self):
        if self.type == "transfer":
            if not self.counter_account_id:
                raise ValueError("transfer 必须提供 counter_account_id")
            if self.counter_account_id == self.account_id:
                raise ValueError("counter_account_id 不能等于 account_id")
            if self.category_id is not None:
                raise ValueError("transfer 不应包含 category_id")
        else:
            if self.counter_account_id is not None:
                raise ValueError(f"{self.type} 不应包含 counter_account_id")
            if self.category_id is None:
                raise ValueError(f"{self.type} 必须提供 category_id")
        return self


class EntryOut(BaseModel):
    id: str
    type: EntryType
    amount: float
    currency: Currency
    account_id: str
    counter_account_id: Optional[str] = None
    category_id: Optional[str] = None
    merchant: Optional[str] = None
    note: Optional[str] = None
    occurred_at: int
    created_at: int
    status: EntryStatus
    source: EntrySource
    suggested_category: Optional[str] = None
    raw_text: Optional[str] = None
    llm_meta: Optional[str] = None
    fx_rate_to_base: Optional[float] = None
    # M8 ④: 买入 entry 关联的 holding id；删该 entry 时业务层 cascade 删 holding（若唯一关联）
    holding_ref_id: Optional[str] = None


class ParseIn(BaseModel):
    text: str = Field(min_length=1)
    now_ts: int
    tz: str = "Asia/Shanghai"
    # 幂等键。client 单次语音请求生成一个 UUID,SSE + 失败 fallback /parse 共用同一个 key。
    # server 端 _parse_core 命中缓存时直接返回既有 batch,不重跑 LLM、不再 INSERT entry。
    idempotency_key: Optional[str] = None


class ParseOut(EntryOut):
    """M3 阶段：扩展 EntryOut，多一个 issues 数组，暴露 validator 记录到的问题。"""
    issues: list[str] = []


class ParsedBatch(BaseModel):
    """M5a：/parse 始终返回一个数组（单笔也是 1 元素）。M5d：加 trades 给股票买卖。"""
    entries: list[ParseOut]
    trades: list["TradeResult"] = []


Market = Literal["us", "hk", "cn"]


class HoldingIn(BaseModel):
    account_id: str
    symbol: str = Field(min_length=1, max_length=32)
    quantity: float = Field(gt=0)
    avg_cost: float = Field(gt=0)
    currency: Currency
    market: Market


class HoldingOut(BaseModel):
    id: str
    account_id: str
    symbol: str
    name: Optional[str] = None
    quantity: float
    avg_cost: float
    currency: Currency
    market: Market
    created_at: int
    updated_at: int


class TradeIn(BaseModel):
    """买入 / 卖出请求体。同时自动生成对应 entry。

    M10 D: 支持拆分账户。account_id = 持仓所属账户 (metal/investment),
    cash_account_id = 真正扣钱/收钱的现金账户 (支付宝/银行/...)。
    省略 cash_account_id 时回退老行为 (同 account_id 既持仓又扣钱)。
    """
    account_id: str
    cash_account_id: Optional[str] = None
    symbol: str = Field(min_length=1, max_length=32)
    quantity: float = Field(gt=0)
    price: float = Field(gt=0)
    currency: Currency
    market: Market
    occurred_at: Optional[int] = None  # 省略则用当前时间


class TradeResult(BaseModel):
    """买入 / 卖出完成后的返回：holding 和 自动产生的 entry。卖出清仓后 holding 为 None。"""
    holding: Optional[HoldingOut] = None
    entry: EntryOut


class StockPriceOut(BaseModel):
    symbol: str
    price: float
    currency: Currency
    change_pct: Optional[float] = None
    fetched_at: int
    source: str

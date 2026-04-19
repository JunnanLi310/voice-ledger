import Foundation

/// M5d: 股票持仓。
public enum Market: String, Codable, CaseIterable, Sendable {
    case us, hk, cn
}

public struct Holding: Codable, Equatable, Identifiable, Sendable, Hashable {
    public let id: String
    public let accountId: String
    public let symbol: String
    public let name: String?          // M5e: 中文名（界面显示用，fallback 到 symbol）
    public let quantity: Double
    public let avgCost: Double
    public let currency: Currency
    public let market: Market
    public let createdAt: Int
    public let updatedAt: Int
    public let initQty: Double?       // M10 B: /holdings/init 的初始贡献数量
    public let initCost: Double?      // M10 B: 初始贡献的单位成本

    public init(
        id: String, accountId: String, symbol: String,
        name: String? = nil,
        quantity: Double, avgCost: Double,
        currency: Currency, market: Market,
        createdAt: Int, updatedAt: Int,
        initQty: Double? = nil, initCost: Double? = nil
    ) {
        self.id = id; self.accountId = accountId; self.symbol = symbol
        self.name = name
        self.quantity = quantity; self.avgCost = avgCost
        self.currency = currency; self.market = market
        self.createdAt = createdAt; self.updatedAt = updatedAt
        self.initQty = initQty; self.initCost = initCost
    }

    /// UI 显示用：name 优先，没有则用 symbol。
    public var displayName: String { name ?? symbol }

    /// M8 ⑦：上海黄金交易所 AU99.99 现货 symbol 用 "AU9999"（市场仍 cn,数量单位是克）。
    public static let goldSymbol = "AU9999"
    public var isGold: Bool { symbol == Self.goldSymbol }

    /// 数量单位：黄金"克",股票"股"。
    public var quantityUnit: String { isGold ? "克" : "股" }
}

public struct StockPrice: Codable, Equatable, Sendable, Hashable {
    public let symbol: String
    public let price: Double
    public let currency: Currency
    public let changePct: Double?
    public let fetchedAt: Int
    public let source: String

    public init(symbol: String, price: Double, currency: Currency,
                changePct: Double?, fetchedAt: Int, source: String) {
        self.symbol = symbol; self.price = price; self.currency = currency
        self.changePct = changePct; self.fetchedAt = fetchedAt; self.source = source
    }
}

/// POST /holdings/init 请求体（初始化用户已持有的资产，不动现金、不创建 entry）
public struct HoldingInitRequest: Codable, Sendable {
    public var accountId: String
    public var symbol: String
    public var quantity: Double
    public var avgCost: Double
    public var currency: Currency
    public var market: Market
    public var name: String?

    public init(accountId: String, symbol: String, quantity: Double, avgCost: Double,
                currency: Currency, market: Market, name: String? = nil) {
        self.accountId = accountId; self.symbol = symbol
        self.quantity = quantity; self.avgCost = avgCost
        self.currency = currency; self.market = market; self.name = name
    }
}

/// POST /holdings/buy, /holdings/sell 请求体
/// M10 D: cashAccountId 可选——如果指定,持仓挂在 accountId,扣/收钱挂在 cashAccountId。
/// 缺省时回退老行为(同 accountId 既持仓又走现金)。
public struct TradeRequest: Codable, Sendable {
    public var accountId: String
    public var cashAccountId: String?
    public var symbol: String
    public var quantity: Double
    public var price: Double
    public var currency: Currency
    public var market: Market
    public var occurredAt: Int?

    public init(accountId: String, cashAccountId: String? = nil,
                symbol: String, quantity: Double, price: Double,
                currency: Currency, market: Market, occurredAt: Int? = nil) {
        self.accountId = accountId; self.cashAccountId = cashAccountId
        self.symbol = symbol
        self.quantity = quantity; self.price = price
        self.currency = currency; self.market = market; self.occurredAt = occurredAt
    }
}

/// POST /holdings/buy|sell 响应体；卖清仓时 holding 为 nil。
public struct TradeResult: Codable, Sendable {
    public var holding: Holding?
    public var entry: Entry

    public init(holding: Holding?, entry: Entry) {
        self.holding = holding; self.entry = entry
    }
}

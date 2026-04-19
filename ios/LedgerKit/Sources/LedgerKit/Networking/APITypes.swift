import Foundation

/// POST /accounts 请求体
public struct AccountCreateRequest: Codable, Sendable {
    public var name: String
    public var type: AccountType
    public var currency: Currency
    public var initialBalance: Double
    public var isArchived: Bool

    public init(name: String, type: AccountType, currency: Currency = .cny,
                initialBalance: Double = 0, isArchived: Bool = false) {
        self.name = name; self.type = type; self.currency = currency
        self.initialBalance = initialBalance; self.isArchived = isArchived
    }
}

/// POST /categories 请求体
public struct CategoryCreateRequest: Codable, Sendable {
    public var name: String
    public var kind: CategoryKind
    public var isArchived: Bool = false
    // M6 R1: 可选 icon（服务器通过 .convertToSnakeCase 编码为 icon_name / icon_color）
    public var iconName: String?
    public var iconColor: String?

    public init(
        name: String, kind: CategoryKind, isArchived: Bool = false,
        iconName: String? = nil, iconColor: String? = nil
    ) {
        self.name = name
        self.kind = kind
        self.isArchived = isArchived
        self.iconName = iconName
        self.iconColor = iconColor
    }
}

/// POST /entries/manual 请求体
public struct EntryManualRequest: Codable, Sendable {
    public var type: EntryType
    public var amount: Double
    public var currency: Currency
    public var accountId: String
    public var counterAccountId: String?
    public var categoryId: String?
    public var merchant: String?
    public var note: String?
    public var occurredAt: Int
    public var rawText: String?

    public init(
        type: EntryType, amount: Double, currency: Currency,
        accountId: String, counterAccountId: String? = nil,
        categoryId: String? = nil, merchant: String? = nil, note: String? = nil,
        occurredAt: Int, rawText: String? = nil
    ) {
        self.type = type; self.amount = amount; self.currency = currency
        self.accountId = accountId; self.counterAccountId = counterAccountId
        self.categoryId = categoryId; self.merchant = merchant; self.note = note
        self.occurredAt = occurredAt; self.rawText = rawText
    }
}

/// GET /health 响应
public struct HealthResponse: Codable, Sendable, Equatable {
    public let status: String
    public let version: String
}

/// POST /parse 请求体
public struct ParseRequest: Codable, Sendable {
    public var text: String
    public var nowTs: Int
    public var tz: String
    /// 幂等键。SSE 流中断降级到 /parse 时传同一个 key, server 命中缓存跳过 LLM 避免重复 entry。
    public var idempotencyKey: String?

    public init(text: String, nowTs: Int, tz: String = "Asia/Shanghai", idempotencyKey: String? = nil) {
        self.text = text; self.nowTs = nowTs; self.tz = tz
        self.idempotencyKey = idempotencyKey
    }
}

/// POST /parse 响应体。M5a：一律返回 entries 数组。M5d：加 trades。
/// trades 用自定义解码：对老后端响应（没 trades 字段）向下兼容返回空数组。
public struct ParseResponse: Codable, Sendable {
    public var entries: [Entry]
    public var trades: [TradeResult]

    public init(entries: [Entry], trades: [TradeResult] = []) {
        self.entries = entries
        self.trades = trades
    }

    private enum CodingKeys: String, CodingKey { case entries, trades }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.entries = try c.decode([Entry].self, forKey: .entries)
        self.trades = try c.decodeIfPresent([TradeResult].self, forKey: .trades) ?? []
    }
}


/// POST /categories/seed_defaults 响应体。M5c。
public struct SeedCategoriesResponse: Codable, Sendable {
    public var added: Int
    public init(added: Int) { self.added = added }
}


/// PATCH /entries/{id} 请求体。所有字段可选；传 nil 表示不改。
public struct EntryPatchRequest: Codable, Sendable {
    public var amount: Double?
    public var currency: Currency?
    public var categoryId: String?
    public var merchant: String?
    public var note: String?
    public var occurredAt: Int?
    public var status: EntryStatus?

    public init(
        amount: Double? = nil, currency: Currency? = nil,
        categoryId: String? = nil, merchant: String? = nil, note: String? = nil,
        occurredAt: Int? = nil, status: EntryStatus? = nil
    ) {
        self.amount = amount; self.currency = currency
        self.categoryId = categoryId; self.merchant = merchant; self.note = note
        self.occurredAt = occurredAt; self.status = status
    }
}

// MARK: - 分类建议审批 (M8 ②)

public struct CategorySuggestionEntrySample: Codable, Sendable, Equatable {
    public let id: String
    public let amount: Double
    public let currency: Currency
    public let merchant: String?
    public let occurredAt: Int

    public init(id: String, amount: Double, currency: Currency,
                merchant: String?, occurredAt: Int) {
        self.id = id; self.amount = amount; self.currency = currency
        self.merchant = merchant; self.occurredAt = occurredAt
    }
}

public struct CategorySuggestionGroup: Codable, Sendable, Equatable, Identifiable {
    public let suggestedName: String
    public let count: Int
    public let sampleEntries: [CategorySuggestionEntrySample]

    public var id: String { suggestedName }

    public init(suggestedName: String, count: Int,
                sampleEntries: [CategorySuggestionEntrySample]) {
        self.suggestedName = suggestedName; self.count = count
        self.sampleEntries = sampleEntries
    }
}

public struct CategorySuggestionsResponse: Codable, Sendable {
    public var groups: [CategorySuggestionGroup]
    public init(groups: [CategorySuggestionGroup]) { self.groups = groups }
}

public struct CategorySuggestionApproveRequest: Codable, Sendable {
    public var suggestedName: String
    public var targetCategoryId: String?     // nil ⇒ 新建
    public var newCategoryKind: CategoryKind?

    public init(suggestedName: String, targetCategoryId: String? = nil,
                newCategoryKind: CategoryKind? = nil) {
        self.suggestedName = suggestedName
        self.targetCategoryId = targetCategoryId
        self.newCategoryKind = newCategoryKind
    }
}

public struct CategorySuggestionApproveResponse: Codable, Sendable, Equatable {
    public let merged: Int
    public let categoryId: String
}

public struct CategorySuggestionDismissRequest: Codable, Sendable {
    public var suggestedName: String
    public init(suggestedName: String) { self.suggestedName = suggestedName }
}

public struct CategorySuggestionDismissResponse: Codable, Sendable, Equatable {
    public let dismissed: Int
}


// MARK: - Balance Adjust (M11)

/// POST /accounts/{id}/adjust-balance 请求体
public struct AdjustBalanceRequest: Codable, Sendable {
    public var targetBalance: Double
    public var note: String?

    public init(targetBalance: Double, note: String? = nil) {
        self.targetBalance = targetBalance
        self.note = note
    }
}

/// POST /accounts/{id}/adjust-balance 响应体
/// - `account`: 更新后的账户 (updated_at 被刷新)
/// - `entryCreated`: diff==0 时为 nil, 否则为新插入的 "余额调整" entry
public struct AdjustBalanceResponse: Codable, Sendable {
    public var account: Account
    public var entryCreated: Entry?
}


/// GET /fx-rates/latest 响应里的单条汇率项
public struct FXRateItem: Codable, Sendable, Equatable {
    public var quote: Currency
    public var rate: Double?
    public var fetchedAt: Int?

    public init(quote: Currency, rate: Double?, fetchedAt: Int?) {
        self.quote = quote
        self.rate = rate
        self.fetchedAt = fetchedAt
    }
}

/// GET /fx-rates/latest 响应
public struct FXLatestResponse: Codable, Sendable, Equatable {
    public var base: String
    public var rates: [FXRateItem]

    public init(base: String, rates: [FXRateItem]) {
        self.base = base
        self.rates = rates
    }
}

/// GET /fx-rates?quote=X&days=N 响应里的样本
public struct FXTrendSample: Codable, Sendable, Equatable {
    public var rate: Double
    public var fetchedAt: Int

    public init(rate: Double, fetchedAt: Int) {
        self.rate = rate
        self.fetchedAt = fetchedAt
    }
}

/// GET /fx-rates?quote=X&days=N 响应
public struct FXTrendResponse: Codable, Sendable, Equatable {
    public var base: String
    public var quote: Currency
    public var samples: [FXTrendSample]

    public init(base: String, quote: Currency, samples: [FXTrendSample]) {
        self.base = base
        self.quote = quote
        self.samples = samples
    }
}

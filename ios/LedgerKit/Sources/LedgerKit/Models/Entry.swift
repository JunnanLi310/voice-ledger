import Foundation

public enum EntryType: String, Codable, CaseIterable, Sendable, Hashable {
    case expense, income, transfer
}

public enum EntryStatus: String, Codable, CaseIterable, Sendable, Hashable {
    case confirmed
    case pendingReview = "pending_review"
    case failed
}

public enum EntrySource: String, Codable, CaseIterable, Sendable, Hashable {
    case voice, manual, imported
}

public struct Entry: Codable, Equatable, Identifiable, Sendable, Hashable {
    public let id: String
    public var type: EntryType
    public var amount: Double             // 永远正数
    public var currency: Currency
    public var accountId: String
    public var counterAccountId: String?  // 仅 transfer
    public var categoryId: String?        // transfer 不填
    public var merchant: String?
    public var note: String?
    public var occurredAt: Int
    public var createdAt: Int
    public var status: EntryStatus
    public var source: EntrySource
    public var suggestedCategory: String?
    public var rawText: String?
    public var llmMeta: String?
    public var fxRateToBase: Double?      // CNY 固定 1.0
    public var holdingRefId: String?
    public var holdingDeltaQty: Double?   // 对 holding.quantity 的贡献 (buy +, sell -); 删 entry 时精确反扣
    public var holdingUnitPrice: Double?  // 该 entry 对应的单位价格
    public var issues: [String]

    public init(
        id: String, type: EntryType, amount: Double, currency: Currency,
        accountId: String, counterAccountId: String? = nil,
        categoryId: String? = nil, merchant: String? = nil, note: String? = nil,
        occurredAt: Int, createdAt: Int,
        status: EntryStatus = .confirmed, source: EntrySource = .manual,
        suggestedCategory: String? = nil, rawText: String? = nil, llmMeta: String? = nil,
        fxRateToBase: Double? = nil,
        holdingRefId: String? = nil,
        holdingDeltaQty: Double? = nil,
        holdingUnitPrice: Double? = nil,
        issues: [String] = []
    ) {
        self.id = id; self.type = type; self.amount = amount; self.currency = currency
        self.accountId = accountId; self.counterAccountId = counterAccountId
        self.categoryId = categoryId; self.merchant = merchant; self.note = note
        self.occurredAt = occurredAt; self.createdAt = createdAt
        self.status = status; self.source = source
        self.suggestedCategory = suggestedCategory; self.rawText = rawText; self.llmMeta = llmMeta
        self.fxRateToBase = fxRateToBase
        self.holdingRefId = holdingRefId
        self.holdingDeltaQty = holdingDeltaQty
        self.holdingUnitPrice = holdingUnitPrice
        self.issues = issues
    }

    // MARK: - Codable (trailing optionals default-empty for older server responses)

    private enum CodingKeys: String, CodingKey {
        case id, type, amount, currency, accountId, counterAccountId
        case categoryId, merchant, note, occurredAt, createdAt
        case status, source, suggestedCategory, rawText, llmMeta
        case fxRateToBase, holdingRefId, holdingDeltaQty, holdingUnitPrice, issues
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.type = try c.decode(EntryType.self, forKey: .type)
        self.amount = try c.decode(Double.self, forKey: .amount)
        self.currency = try c.decode(Currency.self, forKey: .currency)
        self.accountId = try c.decode(String.self, forKey: .accountId)
        self.counterAccountId = try c.decodeIfPresent(String.self, forKey: .counterAccountId)
        self.categoryId = try c.decodeIfPresent(String.self, forKey: .categoryId)
        self.merchant = try c.decodeIfPresent(String.self, forKey: .merchant)
        self.note = try c.decodeIfPresent(String.self, forKey: .note)
        self.occurredAt = try c.decode(Int.self, forKey: .occurredAt)
        self.createdAt = try c.decode(Int.self, forKey: .createdAt)
        self.status = try c.decode(EntryStatus.self, forKey: .status)
        self.source = try c.decode(EntrySource.self, forKey: .source)
        self.suggestedCategory = try c.decodeIfPresent(String.self, forKey: .suggestedCategory)
        self.rawText = try c.decodeIfPresent(String.self, forKey: .rawText)
        self.llmMeta = try c.decodeIfPresent(String.self, forKey: .llmMeta)
        self.fxRateToBase = try c.decodeIfPresent(Double.self, forKey: .fxRateToBase)
        self.holdingRefId = try c.decodeIfPresent(String.self, forKey: .holdingRefId)
        self.holdingDeltaQty = try c.decodeIfPresent(Double.self, forKey: .holdingDeltaQty)
        self.holdingUnitPrice = try c.decodeIfPresent(Double.self, forKey: .holdingUnitPrice)
        self.issues = try c.decodeIfPresent([String].self, forKey: .issues) ?? []
    }

    /// suggested_category sentinel for trade entries awaiting a user-chosen cash account.
    /// Excluded from LedgerStore.balance so the placeholder amount doesn't falsely debit
    /// the fallback account.
    public static let pendingTradeSuggestedCategory = "trade_pending"

    public var isPendingTrade: Bool {
        suggestedCategory == Self.pendingTradeSuggestedCategory
    }

    /// 对给定账户的影响金额（带符号）。
    /// - expense：对 accountId 是负；其它账户 0
    /// - income：对 accountId 是正；其它账户 0
    /// - transfer：源账户 -amount；目标账户 +amount；其它账户 0
    public func signedAmount(for accountId: String) -> Double {
        switch type {
        case .expense:
            return self.accountId == accountId ? -amount : 0
        case .income:
            return self.accountId == accountId ? amount : 0
        case .transfer:
            if self.accountId == accountId { return -amount }
            if self.counterAccountId == accountId { return amount }
            return 0
        }
    }
}

// MARK: - Test helpers

public extension Entry {
    /// 便捷构造器，只在测试与开发中使用。生产代码应通过 init(...) 或 LedgerStore 写入。
    static func makeTest(
        id: String = UUID().uuidString,
        type: EntryType,
        amount: Double,
        currency: Currency = .cny,
        accountId: String = "a-1",
        counterAccountId: String? = nil,
        categoryId: String? = "c-1",
        occurredAt: Int = 1_700_000_000
    ) -> Entry {
        // 对于 transfer，自动把 categoryId 置空以符合 schema
        let effectiveCategory: String? = (type == .transfer) ? nil : categoryId
        return Entry(
            id: id, type: type, amount: amount, currency: currency,
            accountId: accountId, counterAccountId: counterAccountId,
            categoryId: effectiveCategory,
            occurredAt: occurredAt, createdAt: occurredAt
        )
    }
}

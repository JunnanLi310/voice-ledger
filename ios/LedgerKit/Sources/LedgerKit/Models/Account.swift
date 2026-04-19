import Foundation

public enum AccountType: String, Codable, CaseIterable, Sendable, Hashable {
    case cash, bank, payment, credit, investment, metal
}

public struct Account: Codable, Equatable, Identifiable, Sendable, Hashable {
    public let id: String
    public var name: String
    public var type: AccountType
    public var currency: Currency
    public var initialBalance: Double
    public var isArchived: Bool
    public var createdAt: Int
    public var updatedAt: Int

    public init(
        id: String, name: String, type: AccountType, currency: Currency,
        initialBalance: Double, isArchived: Bool,
        createdAt: Int, updatedAt: Int
    ) {
        self.id = id; self.name = name; self.type = type; self.currency = currency
        self.initialBalance = initialBalance; self.isArchived = isArchived
        self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}

import Foundation

public enum Currency: String, Codable, CaseIterable, Sendable, Hashable {
    case cny = "CNY"
    case usd = "USD"
    case hkd = "HKD"   // M5d：港股持仓
    case sgd = "SGD"
    case jpy = "JPY"
    case krw = "KRW"
    case eur = "EUR"
}

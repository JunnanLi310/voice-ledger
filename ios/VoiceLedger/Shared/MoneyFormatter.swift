import Foundation
import LedgerKit

enum MoneyFormatter {
    /// 带货币符号（后缀 + 半宽空格隔开），保留两位小数，负数显示 −
    /// 例：`"198,432.18 ¥"` / `"−3,298.50 ¥"` / `"5,185.24 $"`
    static func format(_ amount: Double, currency: Currency) -> String {
        let symbol = symbol(for: currency)
        let sign = amount < 0 ? "−" : ""
        let value = String(format: "%.2f", abs(amount))
        return "\(sign)\(value) \(symbol)"
    }

    /// 不带符号，仅数字（表单输入回显等场景）
    static func formatAmount(_ amount: Double) -> String {
        String(format: "%.2f", amount)
    }

    private static func symbol(for currency: Currency) -> String {
        switch currency {
        case .cny: return "¥"
        case .usd: return "$"
        case .hkd: return "HK$"
        case .sgd: return "S$"
        case .jpy: return "JP¥"
        case .krw: return "₩"
        case .eur: return "€"
        }
    }
}

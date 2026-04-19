import SwiftUI
import LedgerKit
import struct LedgerKit.Category

/// 展开/收起的当天明细卡片。展示该天所有 entries 按 occurredAt 升序。
struct DayDetailCard: View {
    let day: Date
    let entries: [Entry]
    let accountsById: [String: Account]
    let categoriesById: [String: Category]
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(weekdayLabel)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.ledgerTextTertiary)
                    Text(titleText)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
                Spacer()
                Text("\(entries.count) 笔")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.ledgerTextSecondary)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.ledgerTextSecondary)
                        .padding(6)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
            }

            if entries.isEmpty {
                Text("这一天没有记录")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.ledgerTextTertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            } else {
                ForEach(entries) { e in
                    HStack(spacing: 10) {
                        Text(timeString(for: e.occurredAt))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Color.ledgerTextTertiary)
                            .frame(width: 44, alignment: .leading)
                        Text(categoryName(for: e))
                            .font(.system(size: 12))
                            .foregroundStyle(.white)
                        Spacer()
                        Text(amountText(for: e))
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(signColor(for: e))
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))
    }

    private var titleText: String {
        let f = DateFormatter()
        f.dateFormat = "M 月 d 日"
        f.locale = Locale(identifier: "zh_CN")
        return f.string(from: day)
    }

    private var weekdayLabel: String {
        let f = DateFormatter()
        f.dateFormat = "EEEE"
        f.locale = Locale(identifier: "zh_CN")
        return f.string(from: day)
    }

    private func timeString(for ts: Int) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    private func categoryName(for e: Entry) -> String {
        if let cid = e.categoryId, let c = categoriesById[cid] { return c.name }
        if e.type == .transfer { return "转账" }
        return "其他"
    }

    private func amountText(for e: Entry) -> String {
        let sign = e.type == .expense ? "−" : (e.type == .income ? "+" : "")
        let formatted = MoneyFormatter.format(e.amount, currency: e.currency)
        return "\(sign)\(formatted)"
    }

    private func signColor(for e: Entry) -> Color {
        switch e.type {
        case .expense:  return Color.ledgerDown
        case .income:   return Color.ledgerUp
        case .transfer: return Color.ledgerTextSecondary
        }
    }
}

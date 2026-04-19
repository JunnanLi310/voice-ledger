import SwiftUI
import LedgerKit

struct UndoToastView: View {
    let entries: [Entry]
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(summaryText)
                    .font(.footnote).bold()
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(undoLabel, action: onUndo)
                .font(.footnote).bold()
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Color.red.gradient, in: Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.quaternary))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .padding(.horizontal, 16)
    }

    // MARK: - Text

    private var summaryText: String {
        if entries.count == 1, let e = entries.first {
            return singleEntrySummary(e)
        }
        return "记了 \(entries.count) 笔（合计 \(totalText)）"
    }

    private var detail: String {
        if entries.contains(where: { $0.status == .pendingReview }) {
            return "含待处理条目，10 秒后消失"
        }
        return "10 秒内可撤销"
    }

    private var undoLabel: String {
        entries.count > 1 ? "撤销全部" : "撤销"
    }

    private func singleEntrySummary(_ entry: Entry) -> String {
        let verb: String = {
            switch entry.type {
            case .expense: return "已记 \(MoneyFormatter.format(entry.amount, currency: entry.currency)) 支出"
            case .income: return "已记 \(MoneyFormatter.format(entry.amount, currency: entry.currency)) 收入"
            case .transfer: return "已转 \(MoneyFormatter.format(entry.amount, currency: entry.currency))"
            }
        }()
        if let m = entry.merchant { return "\(verb) · \(m)" }
        return verb
    }

    /// 多笔合计按"支出负、收入正、转账 0"求和，用 CNY 折算（没 fxRate 的跳过）。
    private var totalText: String {
        var sum: Double = 0
        for e in entries {
            let rate = e.fxRateToBase ?? 0
            guard rate > 0 else { continue }
            let signed: Double
            switch e.type {
            case .expense: signed = -e.amount
            case .income:  signed = e.amount
            case .transfer: signed = 0
            }
            sum += signed * rate
        }
        return MoneyFormatter.format(sum, currency: .cny)
    }
}

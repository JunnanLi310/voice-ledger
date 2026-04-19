import SwiftUI
import struct LedgerKit.Category
import LedgerKit

/// 分类 TOP N 横条 list。点行触发 onTap(stat)。
struct CategoryBreakdownList: View {
    let title: String
    let stats: [CategoryStat]
    let currency: Currency
    let onTap: (CategoryStat) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.ledgerTextTertiary)
                .textCase(.uppercase)
                .tracking(1.5)

            if stats.isEmpty {
                Text("本区间暂无记录")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.ledgerTextTertiary)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                ForEach(stats.prefix(5), id: \.id) { stat in
                    Button {
                        onTap(stat)
                    } label: {
                        HStack(spacing: 10) {
                            Text(String(stat.category.name.prefix(1)))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(tintColor(for: stat)))

                            Text(stat.category.name)
                                .font(.system(size: 13))
                                .foregroundStyle(.white)

                            Spacer()

                            VStack(alignment: .trailing, spacing: 2) {
                                Text(amountText(stat))
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(stat.kind == .expense ? Color.ledgerDown : Color.ledgerUp)
                                Text("\(Int(stat.percent * 100))%")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(Color.ledgerTextTertiary)
                            }
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 12)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.04)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func tintColor(for stat: CategoryStat) -> Color {
        if let name = stat.category.iconColor, let c = colorFromToken(name) { return c }
        return stat.kind == .expense ? Color.ledgerDown.opacity(0.7) : Color.ledgerUp.opacity(0.7)
    }

    private func colorFromToken(_ token: String) -> Color? {
        switch token.lowercased() {
        case "red":    return .red
        case "orange": return .orange
        case "yellow": return .yellow
        case "green":  return .green
        case "blue":   return .blue
        case "indigo": return .indigo
        case "purple": return .purple
        case "pink":   return .pink
        case "gray":   return .gray
        default:       return nil
        }
    }

    private func amountText(_ stat: CategoryStat) -> String {
        let sign = stat.kind == .expense ? "−" : "+"
        return "\(sign)\(MoneyFormatter.format(stat.total, currency: currency))"
    }
}

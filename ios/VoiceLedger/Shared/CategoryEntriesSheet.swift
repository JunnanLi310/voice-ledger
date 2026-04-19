import SwiftUI
import struct LedgerKit.Category
import LedgerKit

/// 分类钻取 sheet。显示 category 在 [start, end] 内的所有 entries 按 occurredAt 降序。
struct CategoryEntriesSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    let category: Category
    let start: Date
    let end: Date
    let totalCNY: Double

    @State private var entries: [Entry] = []
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            ZStack {
                Color.ledgerBase.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        headerSection
                        entriesSection
                    }
                    .padding(16)
                }
            }
            .navigationTitle(category.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .task { await load() }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(rangeLabel)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.ledgerTextTertiary)
                .tracking(1.5)
                .textCase(.uppercase)
            Text(totalText)
                .font(.system(size: 30, weight: .light, design: .serif))
                .foregroundStyle(category.kind == .expense ? Color.ledgerDown : Color.ledgerUp)
        }
    }

    private var entriesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isLoading {
                ProgressView().frame(maxWidth: .infinity).padding()
            } else if entries.isEmpty {
                Text("本区间此分类无记录").foregroundStyle(Color.ledgerTextTertiary).padding()
            } else {
                ForEach(entries) { e in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(dateLabel(e.occurredAt))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.ledgerTextTertiary)
                            Text(e.merchant ?? e.note ?? e.rawText ?? "—")
                                .font(.system(size: 13))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(amountText(e))
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                            .foregroundStyle(category.kind == .expense ? Color.ledgerDown : Color.ledgerUp)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.04)))
                }
            }
        }
    }

    private var rangeLabel: String {
        let f = DateFormatter(); f.dateFormat = "M 月 d 日"
        return "\(f.string(from: start)) → \(f.string(from: end))"
    }

    private var totalText: String {
        let sign = category.kind == .expense ? "−" : "+"
        return "\(sign)\(MoneyFormatter.format(totalCNY, currency: .cny))"
    }

    private func dateLabel(_ ts: Int) -> String {
        let f = DateFormatter(); f.dateFormat = "M-d HH:mm"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    private func amountText(_ e: Entry) -> String {
        let sign = e.type == .expense ? "−" : (e.type == .income ? "+" : "")
        return "\(sign)\(MoneyFormatter.format(e.amount, currency: e.currency))"
    }

    @MainActor
    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let startTs = Int(start.timeIntervalSince1970)
            let endTs = Int(end.timeIntervalSince1970)
            let all = try env.store.listEntriesInRange(occurredAtStart: startTs, occurredAtEnd: endTs)
            let filtered = all
                .filter { $0.categoryId == category.id }
                .filter { $0.status != .failed }
                .filter { !$0.isPendingTrade }
                .sorted { $0.occurredAt > $1.occurredAt }
            entries = filtered
        } catch {
            entries = []
        }
    }
}

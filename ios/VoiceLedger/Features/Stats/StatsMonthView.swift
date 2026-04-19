import SwiftUI
import struct LedgerKit.Category
import LedgerKit

struct StatsMonthView: View {
    @Environment(AppEnvironment.self) private var env
    @Bindable var vm: StatsViewModel

    @State private var dayEntries: [Entry] = []
    @State private var accountsById: [String: Account] = [:]
    @State private var categoriesById: [String: Category] = [:]

    var body: some View {
        VStack(spacing: 14) {
            monthNav
            CalendarMonthGrid(
                month: vm.anchorDate,
                dailyTotals: vm.dailyTotals,
                expandedDay: vm.expandedDay,
                onTapDay: handleTapDay
            )

            if let expanded = vm.expandedDay {
                DayDetailCard(
                    day: expanded,
                    entries: dayEntries,
                    accountsById: accountsById,
                    categoriesById: categoriesById,
                    onClose: {
                        withAnimation(.spring(response: 0.3)) { vm.expandedDay = nil }
                    }
                )
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .move(edge: .top)),
                    removal: .opacity
                ))
            }

            totalsRow
            CategoryBreakdownList(
                title: "支出分类 TOP 5",
                stats: vm.expenseCategories, currency: .cny,
                onTap: { vm.selectedCategoryForSheet = $0 })
            CategoryBreakdownList(
                title: "收入分类 TOP 5",
                stats: vm.incomeCategories, currency: .cny,
                onTap: { vm.selectedCategoryForSheet = $0 })
        }
    }

    private var monthNav: some View {
        HStack {
            Button {
                Task {
                    let prev = Calendar.current.date(byAdding: .month, value: -1, to: vm.anchorDate)!
                    await vm.setMonth(prev, store: env.store)
                }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.ledgerTextSecondary)
                    .padding(8)
            }
            Spacer()
            Text(monthTitle)
                .font(.system(size: 20, weight: .light, design: .serif))
                .foregroundStyle(.white)
            Spacer()
            Button {
                Task {
                    let next = Calendar.current.date(byAdding: .month, value: 1, to: vm.anchorDate)!
                    await vm.setMonth(next, store: env.store)
                }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.ledgerTextSecondary)
                    .padding(8)
            }
        }
    }

    private var totalsRow: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("支出").font(.system(size: 10, weight: .medium))
                    .tracking(1.5).textCase(.uppercase)
                    .foregroundStyle(Color.ledgerTextTertiary)
                Text("−\(MoneyFormatter.format(vm.totalExpense, currency: .cny))")
                    .font(.system(size: 24, weight: .light, design: .serif))
                    .foregroundStyle(Color.ledgerDown)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("收入").font(.system(size: 10, weight: .medium))
                    .tracking(1.5).textCase(.uppercase)
                    .foregroundStyle(Color.ledgerTextTertiary)
                Text("+\(MoneyFormatter.format(vm.totalIncome, currency: .cny))")
                    .font(.system(size: 24, weight: .light, design: .serif))
                    .foregroundStyle(Color.ledgerUp)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))
    }

    private var monthTitle: String {
        let f = DateFormatter(); f.dateFormat = "yyyy 年 M 月"; f.locale = Locale(identifier: "zh_CN")
        return f.string(from: vm.anchorDate)
    }

    private func handleTapDay(_ day: Date) {
        withAnimation(.spring(response: 0.3)) {
            vm.toggleExpandedDay(day)
        }
        if let expanded = vm.expandedDay {
            Task { await loadDay(expanded) }
        }
    }

    @MainActor
    private func loadDay(_ day: Date) async {
        let cal = Calendar.current
        let startTs = Int(cal.startOfDay(for: day).timeIntervalSince1970)
        let endTs = startTs + 86_399
        do {
            let es = try env.store.listEntriesInRange(occurredAtStart: startTs, occurredAtEnd: endTs)
            dayEntries = es
                .filter { $0.status != .failed && !$0.isPendingTrade }
                .sorted { $0.occurredAt < $1.occurredAt }
            let accs = try env.store.listAccounts()
            accountsById = Dictionary(uniqueKeysWithValues: accs.map { ($0.id, $0) })
            let cats = try env.store.listCategories()
            categoriesById = Dictionary(uniqueKeysWithValues: cats.map { ($0.id, $0) })
        } catch {
            dayEntries = []
        }
    }
}

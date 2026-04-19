import SwiftUI
import LedgerKit

struct StatsYearView: View {
    @Environment(AppEnvironment.self) private var env
    @Bindable var vm: StatsViewModel

    var body: some View {
        VStack(spacing: 14) {
            yearNav
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3),
                spacing: 14
            ) {
                ForEach(1...12, id: \.self) { m in
                    MiniCalendarGrid(
                        year: currentYear, month: m,
                        dailyTotals: vm.dailyTotals,
                        onTapMonth: { tapMonth(m) },
                        isFutureMonth: isFuture(month: m)
                    )
                }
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

    private var yearNav: some View {
        HStack {
            Button {
                Task { await vm.setYear(currentYear - 1, store: env.store) }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.ledgerTextSecondary).padding(8)
            }
            Spacer()
            Text("\(String(currentYear)) 年")
                .font(.system(size: 20, weight: .light, design: .serif))
                .foregroundStyle(.white)
            Spacer()
            Button {
                Task { await vm.setYear(currentYear + 1, store: env.store) }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.ledgerTextSecondary).padding(8)
            }
            .disabled(currentYear >= Calendar.current.component(.year, from: Date()))
        }
    }

    private var totalsRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("年度支出").font(.system(size: 10, weight: .medium))
                    .tracking(1.5).textCase(.uppercase)
                    .foregroundStyle(Color.ledgerTextTertiary)
                Text("−\(MoneyFormatter.format(vm.totalExpense, currency: .cny))")
                    .font(.system(size: 22, weight: .light, design: .serif))
                    .foregroundStyle(Color.ledgerDown)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("年度收入").font(.system(size: 10, weight: .medium))
                    .tracking(1.5).textCase(.uppercase)
                    .foregroundStyle(Color.ledgerTextTertiary)
                Text("+\(MoneyFormatter.format(vm.totalIncome, currency: .cny))")
                    .font(.system(size: 22, weight: .light, design: .serif))
                    .foregroundStyle(Color.ledgerUp)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))
    }

    private var currentYear: Int {
        Calendar.current.component(.year, from: vm.anchorDate)
    }

    private func isFuture(month: Int) -> Bool {
        let now = Date()
        let nowYear = Calendar.current.component(.year, from: now)
        let nowMonth = Calendar.current.component(.month, from: now)
        if currentYear > nowYear { return true }
        if currentYear == nowYear && month > nowMonth { return true }
        return false
    }

    private func tapMonth(_ m: Int) {
        var c = DateComponents()
        c.year = currentYear; c.month = m; c.day = 1
        c.timeZone = TimeZone.current
        guard let d = Calendar.current.date(from: c) else { return }
        Task {
            vm.granularity = .month
            await vm.setMonth(d, store: env.store)
        }
    }
}

import SwiftUI
import LedgerKit

struct StatsRangeView: View {
    @Environment(AppEnvironment.self) private var env
    @Bindable var vm: StatsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            presetChips
            if vm.rangePreset == .custom {
                customPickers
            }
            rangeLabel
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

    private var presetChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(RangePreset.allCases, id: \.self) { preset in
                    Button {
                        Task { await vm.applyPreset(preset, store: env.store) }
                    } label: {
                        Text(preset.displayName)
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(
                                Capsule().fill(
                                    vm.rangePreset == preset
                                        ? Color.ledgerUp
                                        : Color.white.opacity(0.06)
                                )
                            )
                            .foregroundStyle(
                                vm.rangePreset == preset
                                    ? Color.white
                                    : Color.ledgerTextSecondary
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var customPickers: some View {
        VStack(spacing: 8) {
            DatePicker("起始", selection: Binding(
                get: { vm.customStart },
                set: { d in Task { await vm.setCustomRange(start: d, end: vm.customEnd, store: env.store) } }),
                displayedComponents: .date)
                .tint(Color.ledgerUp)
                .foregroundStyle(.white)
            DatePicker("结束", selection: Binding(
                get: { vm.customEnd },
                set: { d in Task { await vm.setCustomRange(start: vm.customStart, end: d, store: env.store) } }),
                displayedComponents: .date)
                .tint(Color.ledgerUp)
                .foregroundStyle(.white)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))
    }

    private var rangeLabel: some View {
        Text(rangeText)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(Color.ledgerTextTertiary)
            .tracking(1.2)
            .textCase(.uppercase)
    }

    private var rangeText: String {
        let f = DateFormatter(); f.dateFormat = "M 月 d 日"
        let days = (Calendar.current.dateComponents(
            [.day], from: vm.currentStart, to: vm.currentEnd).day ?? 0) + 1
        return "\(f.string(from: vm.currentStart)) → \(f.string(from: vm.currentEnd)) · 共 \(days) 天"
    }

    private var totalsRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("支出").font(.system(size: 10, weight: .medium))
                    .tracking(1.5).textCase(.uppercase)
                    .foregroundStyle(Color.ledgerTextTertiary)
                Text("−\(MoneyFormatter.format(vm.totalExpense, currency: .cny))")
                    .font(.system(size: 22, weight: .light, design: .serif))
                    .foregroundStyle(Color.ledgerDown)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("收入").font(.system(size: 10, weight: .medium))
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
}

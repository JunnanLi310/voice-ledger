import SwiftUI
import LedgerKit

struct StatsView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var vm = StatsViewModel()

    var body: some View {
        NavigationStack {
            ZStack {
                Color.ledgerBase.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 18) {
                        granularityPicker
                        content
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 80)
                }
                .refreshable {
                    await vm.reload(store: env.store)
                }
            }
            .navigationTitle("统计")
            .navigationBarTitleDisplayMode(.large)
            .sheet(item: Binding(
                get: { vm.selectedCategoryForSheet },
                set: { vm.selectedCategoryForSheet = $0 }
            )) { stat in
                CategoryEntriesSheet(
                    category: stat.category,
                    start: vm.currentStart,
                    end: vm.currentEnd,
                    totalCNY: stat.total
                )
                .environment(env)
            }
        }
        .task(id: env.dataVersion) {
            await vm.reload(store: env.store)
        }
    }

    private var granularityPicker: some View {
        Picker("粒度", selection: Binding(
            get: { vm.granularity },
            set: { new in
                vm.granularity = new
                Task { await vm.reload(store: env.store) }
            })
        ) {
            ForEach(StatsViewModel.Granularity.allCases, id: \.self) { g in
                Text(g.displayName).tag(g)
            }
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder
    private var content: some View {
        switch vm.granularity {
        case .month: StatsMonthView(vm: vm)
        case .year:  StatsYearView(vm: vm)
        case .range: StatsRangeView(vm: vm)
        }
    }
}

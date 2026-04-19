import Foundation
import LedgerKit
import Observation

@MainActor
@Observable
final class StatsViewModel {
    enum Granularity: String, CaseIterable, Sendable {
        case month, year, range
        var displayName: String {
            switch self {
            case .month: return "月"
            case .year:  return "年"
            case .range: return "自定义"
            }
        }
    }

    // MARK: State

    var granularity: Granularity = .month
    var anchorDate: Date = Date()
    var rangePreset: RangePreset = .thisMonth
    var customStart: Date = Calendar.current.date(byAdding: .day, value: -30, to: Date())!
    var customEnd: Date = Date()
    var expandedDay: Date? = nil
    var selectedCategoryForSheet: CategoryStat? = nil

    // MARK: Computed data (populated by reload)

    private(set) var dailyTotals: [Date: DailyTotal] = [:]
    private(set) var monthlyTotals: [Int: MonthlyTotal] = [:]
    private(set) var totalExpense: Double = 0
    private(set) var totalIncome: Double = 0
    private(set) var expenseCategories: [CategoryStat] = []
    private(set) var incomeCategories: [CategoryStat] = []
    private(set) var isLoading: Bool = false
    private(set) var errorMessage: String? = nil

    // MARK: Derived ranges

    var currentStart: Date {
        switch granularity {
        case .month: return startOfMonth(anchorDate)
        case .year:  return startOfYear(anchorDate)
        case .range: return Calendar.current.startOfDay(for: customStart)
        }
    }

    var currentEnd: Date {
        switch granularity {
        case .month: return endOfMonth(anchorDate)
        case .year:  return endOfYear(anchorDate)
        case .range: return endOfDay(customEnd)
        }
    }

    // MARK: Intents

    func toggleExpandedDay(_ day: Date) {
        let normalized = Calendar.current.startOfDay(for: day)
        if expandedDay == normalized {
            expandedDay = nil
        } else {
            expandedDay = normalized
        }
    }

    func setMonth(_ date: Date, store: LedgerStore) async {
        anchorDate = date
        await reload(store: store)
    }

    func setYear(_ year: Int, store: LedgerStore) async {
        var c = DateComponents()
        c.year = year; c.month = 1; c.day = 1
        c.timeZone = TimeZone.current
        anchorDate = Calendar.current.date(from: c) ?? anchorDate
        await reload(store: store)
    }

    func applyPreset(_ preset: RangePreset, store: LedgerStore) async {
        rangePreset = preset
        if preset != .custom {
            let (s, e) = preset.dateRange(reference: anchorDate)
            if let s { customStart = s }
            if let e { customEnd = e }
        }
        await reload(store: store)
    }

    func setCustomRange(start: Date, end: Date, store: LedgerStore) async {
        let (s, e) = start <= end ? (start, end) : (end, start)
        customStart = s
        customEnd = e
        rangePreset = .custom
        await reload(store: store)
    }

    func reload(store: LedgerStore) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        // Snapshot state to avoid races if caller mutates between suspension points
        let start = currentStart
        let end = currentEnd
        let currentGranularity = granularity
        let currentAnchor = anchorDate

        do {
            let (entries, categories) = try await Task.detached(priority: .userInitiated) {
                let startTs = Int(start.timeIntervalSince1970)
                let endTs = Int(end.timeIntervalSince1970)
                let es = try store.listEntriesInRange(occurredAtStart: startTs, occurredAtEnd: endTs)
                let cs = try store.listCategories()
                return (es, cs)
            }.value

            let daily = StatsAggregator.dailyTotals(entries: entries, start: start, end: end)
            let monthly: [Int: MonthlyTotal] = {
                guard currentGranularity == .year else { return [:] }
                let year = Calendar.current.component(.year, from: currentAnchor)
                return StatsAggregator.monthlyTotals(entries: entries, year: year)
            }()
            let totals = StatsAggregator.rangeTotals(entries: entries, start: start, end: end)
            let expCats = StatsAggregator.categoryBreakdown(
                entries: entries, categories: categories,
                start: start, end: end, kind: .expense)
            let incCats = StatsAggregator.categoryBreakdown(
                entries: entries, categories: categories,
                start: start, end: end, kind: .income)

            self.dailyTotals = daily
            self.monthlyTotals = monthly
            self.totalExpense = totals.expense
            self.totalIncome = totals.income
            self.expenseCategories = expCats
            self.incomeCategories = incCats
        } catch {
            errorMessage = "加载失败:\(error.localizedDescription)"
        }
    }

    // MARK: Date helpers

    private func startOfMonth(_ d: Date) -> Date {
        let c = Calendar.current.dateComponents([.year, .month], from: d)
        return Calendar.current.date(from: c)!
    }

    private func endOfMonth(_ d: Date) -> Date {
        let start = startOfMonth(d)
        let range = Calendar.current.range(of: .day, in: .month, for: start)!
        let lastDay = Calendar.current.date(byAdding: .day, value: range.count - 1, to: start)!
        return endOfDay(lastDay)
    }

    private func startOfYear(_ d: Date) -> Date {
        let c = Calendar.current.dateComponents([.year], from: d)
        return Calendar.current.date(from: c)!
    }

    private func endOfYear(_ d: Date) -> Date {
        var c = Calendar.current.dateComponents([.year], from: d)
        c.month = 12; c.day = 31
        return endOfDay(Calendar.current.date(from: c)!)
    }

    private func endOfDay(_ d: Date) -> Date {
        var c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        c.hour = 23; c.minute = 59; c.second = 59
        return Calendar.current.date(from: c)!
    }
}

import Foundation

public enum StatsAggregator {
    /// 按天聚合 [start, end] 区间的 confirmed non-transfer entries。
    /// - 排除 status = .failed
    /// - 排除 suggestedCategory = trade_pending
    /// - 排除 type = .transfer
    /// - 按本地时区 startOfDay 归桶
    /// - CNY 值 = amount × (fxRateToBase ?? 1.0)
    public static func dailyTotals(
        entries: [Entry], start: Date, end: Date,
        calendar: Calendar = .current
    ) -> [Date: DailyTotal] {
        let startTs = start.timeIntervalSince1970
        let endTs = end.timeIntervalSince1970

        var buckets: [Date: (expense: Double, income: Double, count: Int)] = [:]

        for e in entries where isEligibleFlow(e) {
            let ts = TimeInterval(e.occurredAt)
            guard ts >= startTs && ts <= endTs else { continue }

            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: ts))
            let cny = e.amount * (e.fxRateToBase ?? 1.0)

            var b = buckets[day] ?? (0, 0, 0)
            switch e.type {
            case .expense:  b.expense += cny
            case .income:   b.income  += cny
            case .transfer: break
            }
            b.count += 1
            buckets[day] = b
        }

        return buckets.reduce(into: [Date: DailyTotal]()) { result, pair in
            result[pair.key] = DailyTotal(
                date: pair.key,
                expense: pair.value.expense,
                income: pair.value.income,
                entryCount: pair.value.count
            )
        }
    }

    /// 按月聚合某一年全量 entries(本地时区)。不返回没记录的月份。
    public static func monthlyTotals(
        entries: [Entry], year: Int, calendar: Calendar = .current
    ) -> [Int: MonthlyTotal] {
        var buckets: [Int: (expense: Double, income: Double)] = [:]

        for e in entries where isEligibleFlow(e) {
            let date = Date(timeIntervalSince1970: TimeInterval(e.occurredAt))
            let comps = calendar.dateComponents([.year, .month], from: date)
            guard comps.year == year, let m = comps.month else { continue }

            let cny = e.amount * (e.fxRateToBase ?? 1.0)
            var b = buckets[m] ?? (0, 0)
            switch e.type {
            case .expense:  b.expense += cny
            case .income:   b.income  += cny
            case .transfer: break
            }
            buckets[m] = b
        }

        var out: [Int: MonthlyTotal] = [:]
        for (m, b) in buckets {
            out[m] = MonthlyTotal(
                year: year, month: m,
                expense: b.expense, income: b.income,
                hasAnyEntry: true
            )
        }
        return out
    }

    /// 区间总支出 / 总收入(CNY)。不分日期。
    public static func rangeTotals(
        entries: [Entry], start: Date, end: Date
    ) -> (expense: Double, income: Double) {
        let startTs = start.timeIntervalSince1970
        let endTs = end.timeIntervalSince1970
        var expense: Double = 0
        var income: Double = 0

        for e in entries where isEligibleFlow(e) {
            let ts = TimeInterval(e.occurredAt)
            guard ts >= startTs && ts <= endTs else { continue }
            let cny = e.amount * (e.fxRateToBase ?? 1.0)
            switch e.type {
            case .expense:  expense += cny
            case .income:   income  += cny
            case .transfer: break
            }
        }
        return (expense, income)
    }

    /// 按分类聚合 [start, end] 内匹配 `kind` 的 entries。
    /// - 按 total 降序
    /// - percent = total / 同 kind grand total(0..1,若 grand=0 返 0)
    /// - 未知 category(nil 或 id 不在 categories 列表) 归入 id="_other" name="其他"
    /// - 排除 transfer / failed / trade_pending
    public static func categoryBreakdown(
        entries: [Entry], categories: [Category],
        start: Date, end: Date, kind: CategoryKind
    ) -> [CategoryStat] {
        let startTs = start.timeIntervalSince1970
        let endTs = end.timeIntervalSince1970
        let catById: [String: Category] = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })

        var totals: [String: Double] = [:]

        for e in entries where isEligibleFlow(e) {
            let ts = TimeInterval(e.occurredAt)
            guard ts >= startTs && ts <= endTs else { continue }

            switch (kind, e.type) {
            case (.expense, .expense): break
            case (.income,  .income):  break
            default: continue
            }

            let catId = e.categoryId ?? "_other"
            let resolvedId = catById[catId] != nil ? catId : "_other"
            let cny = e.amount * (e.fxRateToBase ?? 1.0)
            totals[resolvedId, default: 0] += cny
        }

        let grand = totals.values.reduce(0, +)
        var stats: [CategoryStat] = []

        for (id, total) in totals {
            let resolved: Category = catById[id] ?? Category(
                id: "_other", name: "其他", kind: kind,
                isArchived: false, iconName: nil, iconColor: nil
            )
            let percent = grand > 0 ? (total / grand) : 0
            stats.append(CategoryStat(category: resolved, total: total, percent: percent, kind: kind))
        }

        stats.sort { $0.total > $1.total }
        return stats
    }

    /// 对 flow(支出/收入)类聚合有效的过滤
    static func isEligibleFlow(_ e: Entry) -> Bool {
        if e.status == .failed { return false }
        if e.suggestedCategory == Entry.pendingTradeSuggestedCategory { return false }
        if e.type == .transfer { return false }
        return true
    }
}

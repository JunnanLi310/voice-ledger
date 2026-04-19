import Foundation

public struct DailyTotal: Sendable, Equatable, Hashable {
    public let date: Date
    public let expense: Double
    public let income: Double
    public let entryCount: Int

    public init(date: Date, expense: Double, income: Double, entryCount: Int) {
        self.date = date
        self.expense = expense
        self.income = income
        self.entryCount = entryCount
    }

    public var hasAnyEntry: Bool { entryCount > 0 }
}

public struct MonthlyTotal: Sendable, Equatable, Hashable {
    public let year: Int
    public let month: Int
    public let expense: Double
    public let income: Double
    public let hasAnyEntry: Bool

    public init(year: Int, month: Int, expense: Double, income: Double, hasAnyEntry: Bool) {
        self.year = year; self.month = month
        self.expense = expense; self.income = income
        self.hasAnyEntry = hasAnyEntry
    }
}

public struct CategoryStat: Sendable, Equatable, Hashable, Identifiable {
    public let category: Category
    public let total: Double
    public let percent: Double
    public let kind: CategoryKind

    public init(category: Category, total: Double, percent: Double, kind: CategoryKind) {
        self.category = category
        self.total = total
        self.percent = percent
        self.kind = kind
    }

    public var id: String { "\(kind.rawValue):\(category.id)" }
}

public enum RangePreset: String, CaseIterable, Sendable, Hashable {
    case thisWeek
    case thisMonth
    case thisQuarter
    case thisYear
    case last7
    case last30
    case custom

    public var displayName: String {
        switch self {
        case .thisWeek:    return "本周"
        case .thisMonth:   return "本月"
        case .thisQuarter: return "本季"
        case .thisYear:    return "本年"
        case .last7:       return "近 7 天"
        case .last30:      return "近 30 天"
        case .custom:      return "自定义"
        }
    }

    public func dateRange(reference: Date = Date(), calendar: Calendar = .current) -> (start: Date?, end: Date?) {
        var cal = calendar
        cal.firstWeekday = 2
        let startOfToday = cal.startOfDay(for: reference)
        let endOfToday: Date = {
            var c = cal.dateComponents([.year, .month, .day], from: reference)
            c.hour = 23; c.minute = 59; c.second = 59
            return cal.date(from: c)!
        }()

        switch self {
        case .custom:
            return (nil, nil)

        case .thisWeek:
            let comps = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: reference)
            let weekStart = cal.date(from: comps)!
            let weekEnd = cal.date(byAdding: .day, value: 6, to: weekStart)!
            return (cal.startOfDay(for: weekStart), endOfDay(weekEnd, cal: cal))

        case .thisMonth:
            let comps = cal.dateComponents([.year, .month], from: reference)
            let monthStart = cal.date(from: comps)!
            let range = cal.range(of: .day, in: .month, for: monthStart)!
            let lastDay = cal.date(byAdding: .day, value: range.count - 1, to: monthStart)!
            return (monthStart, endOfDay(lastDay, cal: cal))

        case .thisQuarter:
            let comps = cal.dateComponents([.year, .month], from: reference)
            let m = comps.month!
            let quarterStartMonth = ((m - 1) / 3) * 3 + 1
            var start = DateComponents()
            start.year = comps.year; start.month = quarterStartMonth; start.day = 1
            let startDate = cal.date(from: start)!
            var end = DateComponents()
            end.year = comps.year; end.month = quarterStartMonth + 3; end.day = 0
            let endDate = cal.date(from: end)!
            return (startDate, endOfDay(endDate, cal: cal))

        case .thisYear:
            let comps = cal.dateComponents([.year], from: reference)
            let yearStart = cal.date(from: comps)!
            var end = DateComponents()
            end.year = comps.year; end.month = 12; end.day = 31
            let yearEnd = cal.date(from: end)!
            return (yearStart, endOfDay(yearEnd, cal: cal))

        case .last7:
            let start = cal.date(byAdding: .day, value: -6, to: startOfToday)!
            return (start, endOfToday)

        case .last30:
            let start = cal.date(byAdding: .day, value: -29, to: startOfToday)!
            return (start, endOfToday)
        }
    }

    private func endOfDay(_ date: Date, cal: Calendar) -> Date {
        var c = cal.dateComponents([.year, .month, .day], from: date)
        c.hour = 23; c.minute = 59; c.second = 59
        return cal.date(from: c)!
    }
}

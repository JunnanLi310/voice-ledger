import XCTest
@testable import LedgerKit

final class StatsTypesTests: XCTestCase {
    // MARK: DailyTotal

    func test_dailyTotal_equatable_and_init() {
        let d = Date(timeIntervalSince1970: 1_714_000_000)
        let t1 = DailyTotal(date: d, expense: 82.0, income: 0.0, entryCount: 1)
        let t2 = DailyTotal(date: d, expense: 82.0, income: 0.0, entryCount: 1)
        XCTAssertEqual(t1, t2)
    }

    // MARK: MonthlyTotal

    func test_monthlyTotal_hasAnyEntry_false_when_all_zero() {
        let m = MonthlyTotal(year: 2026, month: 4, expense: 0, income: 0, hasAnyEntry: false)
        XCTAssertFalse(m.hasAnyEntry)
    }

    // MARK: RangePreset.dateRange

    func test_rangePreset_thisMonth_returns_first_to_last_day_of_month() {
        let ref = dateFromYMD(2026, 4, 18)
        let (start, end) = RangePreset.thisMonth.dateRange(reference: ref)
        XCTAssertEqual(start, dateFromYMD(2026, 4, 1))
        XCTAssertEqual(end, endOfDay(dateFromYMD(2026, 4, 30)))
    }

    func test_rangePreset_last7_includes_today() {
        let ref = dateFromYMD(2026, 4, 18)
        let (start, end) = RangePreset.last7.dateRange(reference: ref)
        XCTAssertEqual(start, dateFromYMD(2026, 4, 12))
        XCTAssertEqual(end, endOfDay(ref))
    }

    func test_rangePreset_thisYear_returns_jan1_to_dec31() {
        let ref = dateFromYMD(2026, 4, 18)
        let (start, end) = RangePreset.thisYear.dateRange(reference: ref)
        XCTAssertEqual(start, dateFromYMD(2026, 1, 1))
        XCTAssertEqual(end, endOfDay(dateFromYMD(2026, 12, 31)))
    }

    func test_rangePreset_custom_returns_nil_range() {
        let (start, end) = RangePreset.custom.dateRange(reference: Date())
        XCTAssertNil(start)
        XCTAssertNil(end)
    }

    // MARK: Helpers

    private func dateFromYMD(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var c = DateComponents()
        c.year = y; c.month = m; c.day = d
        c.hour = 0; c.minute = 0; c.second = 0
        c.timeZone = TimeZone.current
        return Calendar.current.date(from: c)!
    }

    private func endOfDay(_ date: Date) -> Date {
        var c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        c.hour = 23; c.minute = 59; c.second = 59
        c.timeZone = TimeZone.current
        return Calendar.current.date(from: c)!
    }
}

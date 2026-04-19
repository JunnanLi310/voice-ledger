import XCTest
import struct LedgerKit.Category
@testable import LedgerKit

final class StatsAggregatorTests: XCTestCase {
    // MARK: Helpers

    func ts(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ mm: Int = 0) -> Int {
        var c = DateComponents()
        c.year = y; c.month = m; c.day = d; c.hour = h; c.minute = mm
        c.timeZone = TimeZone.current
        return Int(Calendar.current.date(from: c)!.timeIntervalSince1970)
    }

    func startOfDay(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var c = DateComponents()
        c.year = y; c.month = m; c.day = d
        c.timeZone = TimeZone.current
        return Calendar.current.date(from: c)!
    }

    func entry(
        id: String = UUID().uuidString,
        type: EntryType, amount: Double, currency: Currency = .cny,
        accountId: String = "a-1", categoryId: String? = "c-food",
        occurredAt: Int, status: EntryStatus = .confirmed,
        suggestedCategory: String? = nil, fxRate: Double? = 1.0
    ) -> Entry {
        Entry(
            id: id, type: type, amount: amount, currency: currency,
            accountId: accountId, categoryId: categoryId,
            occurredAt: occurredAt, createdAt: occurredAt,
            status: status, source: .manual,
            suggestedCategory: suggestedCategory,
            fxRateToBase: fxRate
        )
    }

    // MARK: dailyTotals

    func test_dailyTotals_aggregates_expense_and_income_per_day() {
        let entries = [
            entry(type: .expense, amount: 82.0, occurredAt: ts(2026, 4, 1, 9)),
            entry(type: .expense, amount: 25.5, occurredAt: ts(2026, 4, 1, 20)),
            entry(type: .income,  amount: 8000.0, occurredAt: ts(2026, 4, 6, 10)),
        ]
        let result = StatsAggregator.dailyTotals(
            entries: entries,
            start: startOfDay(2026, 4, 1),
            end: startOfDay(2026, 4, 30)
        )
        XCTAssertEqual(result[startOfDay(2026, 4, 1)]?.expense, 107.5)
        XCTAssertEqual(result[startOfDay(2026, 4, 1)]?.income, 0.0)
        XCTAssertEqual(result[startOfDay(2026, 4, 1)]?.entryCount, 2)
        XCTAssertEqual(result[startOfDay(2026, 4, 6)]?.expense, 0.0)
        XCTAssertEqual(result[startOfDay(2026, 4, 6)]?.income, 8000.0)
    }

    func test_dailyTotals_excludes_failed_status() {
        let entries = [
            entry(type: .expense, amount: 100, occurredAt: ts(2026, 4, 1), status: .failed),
            entry(type: .expense, amount: 50,  occurredAt: ts(2026, 4, 1), status: .confirmed),
        ]
        let r = StatsAggregator.dailyTotals(
            entries: entries, start: startOfDay(2026, 4, 1), end: startOfDay(2026, 4, 2))
        XCTAssertEqual(r[startOfDay(2026, 4, 1)]?.expense, 50)
        XCTAssertEqual(r[startOfDay(2026, 4, 1)]?.entryCount, 1)
    }

    func test_dailyTotals_excludes_trade_pending() {
        let entries = [
            entry(type: .expense, amount: 500, occurredAt: ts(2026, 4, 1),
                  suggestedCategory: Entry.pendingTradeSuggestedCategory),
            entry(type: .expense, amount: 50,  occurredAt: ts(2026, 4, 1)),
        ]
        let r = StatsAggregator.dailyTotals(
            entries: entries, start: startOfDay(2026, 4, 1), end: startOfDay(2026, 4, 2))
        XCTAssertEqual(r[startOfDay(2026, 4, 1)]?.expense, 50)
    }

    func test_dailyTotals_excludes_transfers() {
        let entries = [
            entry(type: .transfer, amount: 1000, categoryId: nil, occurredAt: ts(2026, 4, 1)),
            entry(type: .expense,  amount: 50,   occurredAt: ts(2026, 4, 1)),
        ]
        let r = StatsAggregator.dailyTotals(
            entries: entries, start: startOfDay(2026, 4, 1), end: startOfDay(2026, 4, 2))
        XCTAssertEqual(r[startOfDay(2026, 4, 1)]?.expense, 50)
        XCTAssertEqual(r[startOfDay(2026, 4, 1)]?.entryCount, 1)
    }

    func test_dailyTotals_applies_fx_rate_for_non_cny() {
        let entries = [
            entry(type: .expense, amount: 100, currency: .usd,
                  occurredAt: ts(2026, 4, 1), fxRate: 7.2),
        ]
        let r = StatsAggregator.dailyTotals(
            entries: entries, start: startOfDay(2026, 4, 1), end: startOfDay(2026, 4, 2))
        XCTAssertEqual(r[startOfDay(2026, 4, 1)]?.expense, 720)
    }

    func test_dailyTotals_fallback_to_raw_amount_when_fx_null() {
        let entries = [
            entry(type: .expense, amount: 100, currency: .usd,
                  occurredAt: ts(2026, 4, 1), fxRate: nil),
        ]
        let r = StatsAggregator.dailyTotals(
            entries: entries, start: startOfDay(2026, 4, 1), end: startOfDay(2026, 4, 2))
        XCTAssertEqual(r[startOfDay(2026, 4, 1)]?.expense, 100)
    }

    func test_dailyTotals_empty_range_returns_empty() {
        let r = StatsAggregator.dailyTotals(
            entries: [], start: startOfDay(2026, 4, 1), end: startOfDay(2026, 4, 30))
        XCTAssertTrue(r.isEmpty)
    }

    func test_dailyTotals_excludes_entries_outside_range() {
        let entries = [
            entry(type: .expense, amount: 999, occurredAt: ts(2026, 3, 31, 23, 59)),
            entry(type: .expense, amount: 50,  occurredAt: ts(2026, 4, 1)),
            entry(type: .expense, amount: 888, occurredAt: ts(2026, 5, 1, 0, 1)),
        ]
        let r = StatsAggregator.dailyTotals(
            entries: entries, start: startOfDay(2026, 4, 1), end: startOfDay(2026, 4, 30))
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[startOfDay(2026, 4, 1)]?.expense, 50)
    }

    // MARK: monthlyTotals

    func test_monthlyTotals_groups_by_month_of_year() {
        let entries = [
            entry(type: .expense, amount: 100, occurredAt: ts(2026, 1, 15)),
            entry(type: .expense, amount: 200, occurredAt: ts(2026, 1, 20)),
            entry(type: .income,  amount: 8000, occurredAt: ts(2026, 2, 5)),
            entry(type: .expense, amount: 50,  occurredAt: ts(2026, 4, 18)),
        ]
        let result = StatsAggregator.monthlyTotals(entries: entries, year: 2026)
        XCTAssertEqual(result[1]?.expense, 300)
        XCTAssertEqual(result[1]?.hasAnyEntry, true)
        XCTAssertEqual(result[2]?.income, 8000)
        XCTAssertEqual(result[4]?.expense, 50)
        XCTAssertNil(result[3])
        XCTAssertNil(result[12])
    }

    func test_monthlyTotals_excludes_other_years() {
        let entries = [
            entry(type: .expense, amount: 999, occurredAt: ts(2025, 4, 1)),
            entry(type: .expense, amount: 50,  occurredAt: ts(2026, 4, 1)),
        ]
        let r = StatsAggregator.monthlyTotals(entries: entries, year: 2026)
        XCTAssertEqual(r[4]?.expense, 50)
        XCTAssertEqual(r.count, 1)
    }

    // MARK: rangeTotals

    func test_rangeTotals_sums_expense_and_income() {
        let entries = [
            entry(type: .expense, amount: 100, occurredAt: ts(2026, 4, 1)),
            entry(type: .expense, amount: 50,  occurredAt: ts(2026, 4, 5)),
            entry(type: .income,  amount: 8000, occurredAt: ts(2026, 4, 6)),
        ]
        let r = StatsAggregator.rangeTotals(
            entries: entries, start: startOfDay(2026, 4, 1), end: startOfDay(2026, 4, 30))
        XCTAssertEqual(r.expense, 150)
        XCTAssertEqual(r.income, 8000)
    }

    func test_rangeTotals_empty_returns_zero() {
        let r = StatsAggregator.rangeTotals(
            entries: [], start: startOfDay(2026, 4, 1), end: startOfDay(2026, 4, 30))
        XCTAssertEqual(r.expense, 0)
        XCTAssertEqual(r.income, 0)
    }

    // MARK: monthlyTotals FX

    func test_monthlyTotals_applies_fx_rate_for_non_cny() {
        let entries = [
            entry(type: .expense, amount: 100, currency: .usd,
                  occurredAt: ts(2026, 4, 5), fxRate: 7.2),
        ]
        let r = StatsAggregator.monthlyTotals(entries: entries, year: 2026)
        XCTAssertEqual(r[4]?.expense, 720)
    }

    func test_monthlyTotals_fallback_to_raw_amount_when_fx_null() {
        let entries = [
            entry(type: .expense, amount: 100, currency: .usd,
                  occurredAt: ts(2026, 4, 5), fxRate: nil),
        ]
        let r = StatsAggregator.monthlyTotals(entries: entries, year: 2026)
        XCTAssertEqual(r[4]?.expense, 100)
    }

    // MARK: rangeTotals FX

    func test_rangeTotals_applies_fx_rate_for_non_cny() {
        let entries = [
            entry(type: .expense, amount: 100, currency: .usd,
                  occurredAt: ts(2026, 4, 5), fxRate: 7.2),
        ]
        let r = StatsAggregator.rangeTotals(
            entries: entries, start: startOfDay(2026, 4, 1), end: startOfDay(2026, 4, 30))
        XCTAssertEqual(r.expense, 720)
    }

    func test_rangeTotals_fallback_to_raw_amount_when_fx_null() {
        let entries = [
            entry(type: .expense, amount: 100, currency: .usd,
                  occurredAt: ts(2026, 4, 5), fxRate: nil),
        ]
        let r = StatsAggregator.rangeTotals(
            entries: entries, start: startOfDay(2026, 4, 1), end: startOfDay(2026, 4, 30))
        XCTAssertEqual(r.expense, 100)
    }

    // MARK: categoryBreakdown

    func makeCat(_ id: String, _ name: String, _ kind: CategoryKind) -> Category {
        Category(id: id, name: name, kind: kind, isArchived: false)
    }

    func test_categoryBreakdown_expense_sorted_desc_with_percent() {
        let cats = [
            makeCat("c-food", "餐饮", CategoryKind.expense),
            makeCat("c-rent", "房租", CategoryKind.expense),
            makeCat("c-cab",  "交通", CategoryKind.expense),
        ]
        let entries = [
            entry(type: .expense, amount: 2000, categoryId: "c-food", occurredAt: ts(2026, 4, 1)),
            entry(type: .expense, amount: 3000, categoryId: "c-rent", occurredAt: ts(2026, 4, 1)),
            entry(type: .expense, amount: 500,  categoryId: "c-cab",  occurredAt: ts(2026, 4, 1)),
        ]
        let r = StatsAggregator.categoryBreakdown(
            entries: entries, categories: cats,
            start: startOfDay(2026, 4, 1), end: startOfDay(2026, 4, 30),
            kind: .expense
        )
        XCTAssertEqual(r.count, 3)
        XCTAssertEqual(r[0].category.id, "c-rent")
        XCTAssertEqual(r[0].total, 3000)
        XCTAssertEqual(r[0].percent, 3000.0 / 5500.0, accuracy: 0.001)
        XCTAssertEqual(r[1].category.id, "c-food")
        XCTAssertEqual(r[2].category.id, "c-cab")
    }

    func test_categoryBreakdown_only_includes_matching_kind() {
        let cats = [
            makeCat("c-food", "餐饮", CategoryKind.expense),
            makeCat("c-salary", "工资", CategoryKind.income),
        ]
        let entries = [
            entry(type: .expense, amount: 100, categoryId: "c-food", occurredAt: ts(2026, 4, 1)),
            entry(type: .income,  amount: 8000, categoryId: "c-salary", occurredAt: ts(2026, 4, 1)),
        ]
        let r = StatsAggregator.categoryBreakdown(
            entries: entries, categories: cats,
            start: startOfDay(2026, 4, 1), end: startOfDay(2026, 4, 30),
            kind: .expense
        )
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].category.id, "c-food")
    }

    func test_categoryBreakdown_unknown_category_grouped_as_other() {
        let cats = [makeCat("c-food", "餐饮", CategoryKind.expense)]
        let entries = [
            entry(type: .expense, amount: 100, categoryId: "c-food", occurredAt: ts(2026, 4, 1)),
            entry(type: .expense, amount: 50,  categoryId: "c-deleted", occurredAt: ts(2026, 4, 1)),
            entry(type: .expense, amount: 30,  categoryId: nil, occurredAt: ts(2026, 4, 1)),
        ]
        let r = StatsAggregator.categoryBreakdown(
            entries: entries, categories: cats,
            start: startOfDay(2026, 4, 1), end: startOfDay(2026, 4, 30),
            kind: .expense
        )
        XCTAssertEqual(r.count, 2)
        let other = r.first { $0.category.id == "_other" }
        XCTAssertNotNil(other)
        XCTAssertEqual(other?.total, 80)
        XCTAssertEqual(other?.category.name, "其他")
    }

    func test_categoryBreakdown_empty_returns_empty() {
        let r = StatsAggregator.categoryBreakdown(
            entries: [], categories: [],
            start: startOfDay(2026, 4, 1), end: startOfDay(2026, 4, 30),
            kind: .expense
        )
        XCTAssertTrue(r.isEmpty)
    }

    func test_categoryBreakdown_excludes_transfers() {
        let cats = [makeCat("c-food", "餐饮", CategoryKind.expense)]
        let entries = [
            entry(type: .transfer, amount: 999, categoryId: nil, occurredAt: ts(2026, 4, 1)),
            entry(type: .expense,  amount: 50,  categoryId: "c-food", occurredAt: ts(2026, 4, 1)),
        ]
        let r = StatsAggregator.categoryBreakdown(
            entries: entries, categories: cats,
            start: startOfDay(2026, 4, 1), end: startOfDay(2026, 4, 30),
            kind: .expense
        )
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].total, 50)
    }
}

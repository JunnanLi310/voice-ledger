import XCTest
import LedgerKit
@testable import VoiceLedger

@MainActor
final class StatsViewModelTests: XCTestCase {
    var store: LedgerStore!

    override func setUpWithError() throws {
        store = try LedgerStore(path: ":memory:")
        try store.upsertAccount(Account(
            id: "a-1", name: "现金", type: .cash, currency: .cny,
            initialBalance: 0, isArchived: false, createdAt: 0, updatedAt: 0))
        try store.upsertCategory(Category(
            id: "c-food", name: "餐饮", kind: .expense, isArchived: false))
    }

    override func tearDown() { store = nil }

    // MARK: 默认状态

    func test_default_granularity_is_month_and_anchor_is_today() {
        let vm = StatsViewModel()
        XCTAssertEqual(vm.granularity, .month)
        XCTAssertEqual(
            Calendar.current.startOfDay(for: vm.anchorDate),
            Calendar.current.startOfDay(for: Date())
        )
    }

    func test_default_rangePreset_is_thisMonth() {
        let vm = StatsViewModel()
        XCTAssertEqual(vm.rangePreset, .thisMonth)
    }

    // MARK: currentStart / currentEnd

    func test_currentRange_month_returns_first_to_last_of_anchor_month() {
        let vm = StatsViewModel()
        vm.anchorDate = dateFromYMD(2026, 4, 18)
        vm.granularity = .month
        XCTAssertEqual(vm.currentStart, dateFromYMD(2026, 4, 1))
        XCTAssertEqual(startOfDay(vm.currentEnd), dateFromYMD(2026, 4, 30))
    }

    func test_currentRange_year_returns_jan1_to_dec31_of_anchor_year() {
        let vm = StatsViewModel()
        vm.anchorDate = dateFromYMD(2026, 4, 18)
        vm.granularity = .year
        XCTAssertEqual(vm.currentStart, dateFromYMD(2026, 1, 1))
        XCTAssertEqual(startOfDay(vm.currentEnd), dateFromYMD(2026, 12, 31))
    }

    func test_currentRange_custom_uses_customStartAndEnd() {
        let vm = StatsViewModel()
        vm.granularity = .range
        vm.rangePreset = .custom
        vm.customStart = dateFromYMD(2026, 3, 15)
        vm.customEnd = dateFromYMD(2026, 4, 18)
        XCTAssertEqual(vm.currentStart, dateFromYMD(2026, 3, 15))
        XCTAssertEqual(startOfDay(vm.currentEnd), dateFromYMD(2026, 4, 18))
    }

    // MARK: Preset 切换

    func test_applyPreset_thisMonth_sets_customDates_to_month_range() async {
        let vm = StatsViewModel()
        vm.anchorDate = dateFromYMD(2026, 4, 18)
        await vm.applyPreset(.thisMonth, store: store)
        XCTAssertEqual(vm.rangePreset, .thisMonth)
        XCTAssertEqual(vm.customStart, dateFromYMD(2026, 4, 1))
        XCTAssertEqual(startOfDay(vm.customEnd), dateFromYMD(2026, 4, 30))
    }

    func test_applyPreset_custom_keeps_existing_dates() async {
        let vm = StatsViewModel()
        vm.customStart = dateFromYMD(2026, 3, 1)
        vm.customEnd = dateFromYMD(2026, 3, 15)
        await vm.applyPreset(.custom, store: store)
        XCTAssertEqual(vm.rangePreset, .custom)
        XCTAssertEqual(vm.customStart, dateFromYMD(2026, 3, 1))
        XCTAssertEqual(vm.customEnd, dateFromYMD(2026, 3, 15))
    }

    // MARK: expandedDay toggle

    func test_toggleExpandedDay_sets_and_clears_same_day() {
        let vm = StatsViewModel()
        let day = dateFromYMD(2026, 4, 18)
        vm.toggleExpandedDay(day)
        XCTAssertEqual(vm.expandedDay, day)
        vm.toggleExpandedDay(day)
        XCTAssertNil(vm.expandedDay)
    }

    func test_toggleExpandedDay_different_day_replaces() {
        let vm = StatsViewModel()
        vm.toggleExpandedDay(dateFromYMD(2026, 4, 18))
        vm.toggleExpandedDay(dateFromYMD(2026, 4, 19))
        XCTAssertEqual(vm.expandedDay, dateFromYMD(2026, 4, 19))
    }

    // MARK: reload

    func test_reload_computes_totals_from_store() async throws {
        try store.upsertEntry(Entry(
            id: "e1", type: .expense, amount: 100, currency: .cny,
            accountId: "a-1", categoryId: "c-food",
            occurredAt: ts(2026, 4, 18), createdAt: ts(2026, 4, 18),
            status: .confirmed, source: .manual, fxRateToBase: 1.0))

        let vm = StatsViewModel()
        vm.anchorDate = dateFromYMD(2026, 4, 18)
        vm.granularity = .month
        await vm.reload(store: store)

        XCTAssertEqual(vm.totalExpense, 100, accuracy: 0.01)
        XCTAssertEqual(vm.totalIncome, 0)
        XCTAssertGreaterThanOrEqual(vm.expenseCategories.count, 1)
    }

    // MARK: Helpers

    private func dateFromYMD(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var c = DateComponents(); c.year = y; c.month = m; c.day = d
        c.timeZone = TimeZone.current
        return Calendar.current.date(from: c)!
    }
    private func startOfDay(_ d: Date) -> Date { Calendar.current.startOfDay(for: d) }
    private func ts(_ y: Int, _ m: Int, _ d: Int) -> Int {
        Int(dateFromYMD(y, m, d).timeIntervalSince1970) + 12 * 3600
    }
}

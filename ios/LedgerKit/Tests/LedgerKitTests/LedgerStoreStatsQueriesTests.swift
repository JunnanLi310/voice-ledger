import XCTest
@testable import LedgerKit

final class LedgerStoreStatsQueriesTests: XCTestCase {
    var store: LedgerStore!

    override func setUpWithError() throws {
        store = try LedgerStore(path: ":memory:")
        try store.upsertAccount(Account(
            id: "a-1", name: "现金", type: .cash, currency: .cny,
            initialBalance: 0, isArchived: false, createdAt: 0, updatedAt: 0))
        try store.upsertCategory(Category(
            id: "c-1", name: "餐饮", kind: .expense, isArchived: false))
    }

    override func tearDown() { store = nil }

    func test_listEntriesInRange_returns_only_entries_in_range() throws {
        try store.upsertEntry(e(id: "e1", amount: 10, occurredAt: 1_000))
        try store.upsertEntry(e(id: "e2", amount: 20, occurredAt: 2_000))
        try store.upsertEntry(e(id: "e3", amount: 30, occurredAt: 3_000))

        let result = try store.listEntriesInRange(occurredAtStart: 1_500, occurredAtEnd: 2_500)
        XCTAssertEqual(result.map(\.id).sorted(), ["e2"])
    }

    func test_listEntriesInRange_inclusive_bounds() throws {
        try store.upsertEntry(e(id: "e1", amount: 10, occurredAt: 1_000))
        try store.upsertEntry(e(id: "e2", amount: 20, occurredAt: 2_000))

        let r = try store.listEntriesInRange(occurredAtStart: 1_000, occurredAtEnd: 2_000)
        XCTAssertEqual(Set(r.map(\.id)), Set(["e1", "e2"]))
    }

    func test_listEntriesInRange_empty_when_no_match() throws {
        try store.upsertEntry(e(id: "e1", amount: 10, occurredAt: 1_000))
        let r = try store.listEntriesInRange(occurredAtStart: 5_000, occurredAtEnd: 9_000)
        XCTAssertTrue(r.isEmpty)
    }

    private func e(id: String, amount: Double, occurredAt: Int) -> Entry {
        Entry(
            id: id, type: .expense, amount: amount, currency: .cny,
            accountId: "a-1", categoryId: "c-1",
            occurredAt: occurredAt, createdAt: occurredAt,
            status: .confirmed, source: .manual,
            fxRateToBase: 1.0
        )
    }
}

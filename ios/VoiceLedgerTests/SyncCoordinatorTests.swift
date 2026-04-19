import XCTest
import LedgerKit
import struct LedgerKit.Category
@testable import VoiceLedger

final class SyncCoordinatorTests: XCTestCase {

    private var store: LedgerStore!

    override func setUpWithError() throws {
        store = try LedgerStore(path: ":memory:")
    }

    override func tearDown() { store = nil }

    // MARK: - Fake client

    final class FakeLedgerClient: SyncClient, @unchecked Sendable {
        var accounts: [Account] = []
        var categories: [Category] = []
        var entries: [Entry] = []
        var holdings: [Holding] = []
        var stockPrices: [StockPrice] = []
        var lastEntriesSince: Int? = nil

        func listAccounts() async throws -> [Account] { accounts }
        func listCategories() async throws -> [Category] { categories }
        func listEntries(since: Int, limit: Int) async throws -> [Entry] {
            lastEntriesSince = since
            return entries.filter { $0.createdAt >= since }
        }
        func listHoldings(accountId: String?) async throws -> [Holding] {
            if let accountId { return holdings.filter { $0.accountId == accountId } }
            return holdings
        }
        func latestStockPrices(symbols: [String]) async throws -> [StockPrice] {
            if symbols.isEmpty { return stockPrices }
            return stockPrices.filter { symbols.contains($0.symbol) }
        }
    }

    // MARK: - Tests

    func test_initial_sync_pulls_and_stores_everything() async throws {
        let fake = FakeLedgerClient()
        fake.accounts = [
            Account(id: "a1", name: "支付宝", type: .payment, currency: .cny,
                    initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1)
        ]
        fake.categories = [
            Category(id: "c1", name: "餐饮", kind: .expense, isArchived: false)
        ]
        fake.entries = [
            Entry(id: "e1", type: .expense, amount: 35, currency: .cny,
                  accountId: "a1", categoryId: "c1",
                  occurredAt: 100, createdAt: 100,
                  status: .confirmed, source: .manual, fxRateToBase: 1.0)
        ]

        let sut = SyncCoordinator(store: store, client: fake)
        try await sut.syncAll()

        XCTAssertEqual(try store.listAccounts().count, 1)
        XCTAssertEqual(try store.listCategories().count, 1)
        XCTAssertEqual(try store.listEntries(since: 0, limit: 10).count, 1)
        XCTAssertEqual(fake.lastEntriesSince, 0)
    }

    func test_incremental_sync_uses_local_max_created_at_as_since() async throws {
        try store.upsertAccount(Account(id: "a1", name: "x", type: .cash, currency: .cny,
                                         initialBalance: 0, isArchived: false,
                                         createdAt: 1, updatedAt: 1))
        try store.upsertCategory(Category(id: "c1", name: "x", kind: .expense, isArchived: false))
        try store.upsertEntry(Entry(
            id: "local-1", type: .expense, amount: 10, currency: .cny,
            accountId: "a1", categoryId: "c1",
            occurredAt: 100, createdAt: 100,
            status: .confirmed, source: .manual, fxRateToBase: 1.0
        ))

        let fake = FakeLedgerClient()
        fake.accounts = [Account(id: "a1", name: "x", type: .cash, currency: .cny,
                                  initialBalance: 0, isArchived: false,
                                  createdAt: 1, updatedAt: 1)]
        fake.categories = [Category(id: "c1", name: "x", kind: .expense, isArchived: false)]
        fake.entries = [Entry(
            id: "remote-1", type: .expense, amount: 20, currency: .cny,
            accountId: "a1", categoryId: "c1",
            occurredAt: 200, createdAt: 200,
            status: .confirmed, source: .voice, fxRateToBase: 1.0
        )]

        let sut = SyncCoordinator(store: store, client: fake)
        try await sut.syncAll()

        XCTAssertEqual(fake.lastEntriesSince, 100, "应以本地 max createdAt 作为 since")
        let local = try store.listEntries(since: 0, limit: 10)
        XCTAssertEqual(local.count, 2)
        XCTAssertTrue(local.contains(where: { $0.id == "remote-1" }))
    }

    func test_upsert_semantics_remote_entry_overwrites_local() async throws {
        let a1 = Account(id: "a1", name: "x", type: .cash, currency: .cny,
                         initialBalance: 0, isArchived: false,
                         createdAt: 1, updatedAt: 1)
        let c1 = Category(id: "c1", name: "x", kind: .expense, isArchived: false)
        try store.upsertAccount(a1)
        try store.upsertCategory(c1)
        try store.upsertEntry(Entry(
            id: "same-id", type: .expense, amount: 10, currency: .cny,
            accountId: "a1", categoryId: "c1",
            occurredAt: 100, createdAt: 100,
            status: .confirmed, source: .manual, fxRateToBase: 1.0
        ))

        // remote 必须同时包含 a1/c1 (否则新 syncAll 会删 a1 级联删 entry — 也是正确行为,
        // 因为 server 的 FK 不可能让 entry 引用一个不在 accounts 表里的 account)。
        let fake = FakeLedgerClient()
        fake.accounts = [a1]
        fake.categories = [c1]
        fake.entries = [Entry(
            id: "same-id", type: .expense, amount: 20, currency: .cny,
            accountId: "a1", categoryId: "c1",
            occurredAt: 100, createdAt: 100,
            status: .confirmed, source: .voice, fxRateToBase: 1.0
        )]

        let sut = SyncCoordinator(store: store, client: fake)
        try await sut.syncAll()

        let updated = try store.listEntries(since: 0, limit: 10).first
        XCTAssertEqual(updated?.amount, 20)
    }

    func test_syncAll_deletes_local_account_absent_from_remote() async throws {
        // 幽灵账户清理:本地有 "老的" a1, remote 只有 a2 → syncAll 后本地应只剩 a2。
        let oldGhost = Account(id: "ghost", name: "老账户", type: .payment, currency: .cny,
                                initialBalance: 0, isArchived: false,
                                createdAt: 1, updatedAt: 1)
        let keeper = Account(id: "a2", name: "新账户", type: .payment, currency: .cny,
                              initialBalance: 0, isArchived: false,
                              createdAt: 2, updatedAt: 2)
        try store.upsertAccount(oldGhost)

        let fake = FakeLedgerClient()
        fake.accounts = [keeper]

        try await SyncCoordinator(store: store, client: fake).syncAll()

        let remaining = try store.listAccounts().map(\.id)
        XCTAssertEqual(remaining, ["a2"])
    }
}

import XCTest
import LedgerKit
import struct LedgerKit.Category
@testable import VoiceLedger

@MainActor
final class ManualEntryViewModelTests: XCTestCase {

    private var store: LedgerStore!

    override func setUpWithError() throws {
        store = try LedgerStore(path: ":memory:")
    }
    override func tearDown() { store = nil }

    private func env() -> AppEnvironment {
        AppEnvironment(store: store, config: BackendConfig(defaults: UserDefaults(suiteName: "mvm-\(UUID().uuidString)")!))
    }

    final class FakeEntriesClient: ManualEntryClient, @unchecked Sendable {
        var sent: [EntryManualRequest] = []
        func createManualEntry(_ req: EntryManualRequest) async throws -> Entry {
            sent.append(req)
            return Entry(
                id: UUID().uuidString,
                type: req.type, amount: req.amount, currency: req.currency,
                accountId: req.accountId, counterAccountId: req.counterAccountId,
                categoryId: req.categoryId, merchant: req.merchant, note: req.note,
                occurredAt: req.occurredAt, createdAt: req.occurredAt,
                status: .confirmed, source: .manual, fxRateToBase: 1.0
            )
        }
    }

    private func seed() throws {
        try store.upsertAccount(Account(id: "a1", name: "支付宝", type: .payment, currency: .cny,
                                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertAccount(Account(id: "a2", name: "招行", type: .bank, currency: .cny,
                                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertCategory(Category(id: "c1", name: "餐饮", kind: .expense, isArchived: false))
    }

    func test_submit_expense_happy_path() async throws {
        try seed()
        let client = FakeEntriesClient()
        let vm = ManualEntryViewModel(env: env(), client: client)
        vm.type = .expense
        vm.amountText = "35.5"
        vm.accountId = "a1"
        vm.categoryId = "c1"
        vm.merchant = "星巴克"
        vm.occurredAt = Date(timeIntervalSince1970: 1_700_000_000)

        let ok = await vm.submit()
        XCTAssertTrue(ok, "error was: \(vm.lastError ?? "nil")")
        XCTAssertEqual(client.sent.first?.amount, 35.5)
        XCTAssertEqual(client.sent.first?.accountId, "a1")
        XCTAssertEqual(client.sent.first?.categoryId, "c1")
        XCTAssertEqual(try store.listEntries(since: 0, limit: 10).count, 1)
    }

    func test_submit_expense_rejects_when_category_missing() async throws {
        try seed()
        let vm = ManualEntryViewModel(env: env(), client: FakeEntriesClient())
        vm.type = .expense
        vm.amountText = "10"
        vm.accountId = "a1"
        vm.categoryId = nil
        let ok = await vm.submit()
        XCTAssertFalse(ok)
        XCTAssertNotNil(vm.lastError)
    }

    func test_submit_transfer_requires_distinct_counter() async throws {
        try seed()
        let vm = ManualEntryViewModel(env: env(), client: FakeEntriesClient())
        vm.type = .transfer
        vm.amountText = "100"
        vm.accountId = "a1"
        vm.counterAccountId = "a1"
        let ok = await vm.submit()
        XCTAssertFalse(ok)
        XCTAssertNotNil(vm.lastError)
    }

    func test_submit_transfer_happy_path() async throws {
        try seed()
        let client = FakeEntriesClient()
        let vm = ManualEntryViewModel(env: env(), client: client)
        vm.type = .transfer
        vm.amountText = "100"
        vm.accountId = "a1"
        vm.counterAccountId = "a2"
        vm.categoryId = nil
        let ok = await vm.submit()
        XCTAssertTrue(ok, "error: \(vm.lastError ?? "nil")")
        XCTAssertEqual(client.sent.first?.counterAccountId, "a2")
        XCTAssertNil(client.sent.first?.categoryId)
    }

    func test_submit_rejects_invalid_amount() async throws {
        try seed()
        let vm = ManualEntryViewModel(env: env(), client: FakeEntriesClient())
        vm.type = .expense
        vm.amountText = "abc"
        vm.accountId = "a1"
        vm.categoryId = "c1"
        let ok = await vm.submit()
        XCTAssertFalse(ok)
        XCTAssertNotNil(vm.lastError)
    }
}

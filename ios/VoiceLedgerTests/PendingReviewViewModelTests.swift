import XCTest
import LedgerKit
import struct LedgerKit.Category
@testable import VoiceLedger

@MainActor
final class PendingReviewViewModelTests: XCTestCase {

    private var store: LedgerStore!

    override func setUpWithError() throws { store = try LedgerStore(path: ":memory:") }
    override func tearDown() { store = nil }

    private func env() -> AppEnvironment {
        AppEnvironment(store: store, config: BackendConfig(defaults: UserDefaults(suiteName: "prvm-\(UUID().uuidString)")!))
    }

    final class FakePatchClient: EntryPatchClient, @unchecked Sendable {
        var sent: [(String, EntryPatchRequest)] = []
        var returnEntry: Entry?
        var deletedIds: [String] = []
        func patchEntry(id: String, _ req: EntryPatchRequest) async throws -> Entry {
            sent.append((id, req))
            return returnEntry ?? Entry.makeTest(type: .expense, amount: 1)
        }
        func deleteEntry(id: String) async throws {
            deletedIds.append(id)
        }
    }

    private func seed() throws {
        try store.upsertAccount(Account(id: "a1", name: "支付宝", type: .payment, currency: .cny,
                                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertCategory(Category(id: "c1", name: "餐饮", kind: .expense, isArchived: false))
        try store.upsertEntry(Entry(
            id: "e1", type: .expense, amount: 35, currency: .cny,
            accountId: "a1", categoryId: nil,  // 故意缺分类
            occurredAt: 1, createdAt: 1,
            status: .pendingReview, source: .voice, fxRateToBase: 1.0,
            issues: ["category not in list: '美食' (moved to suggested)"]
        ))
        try store.upsertEntry(Entry(
            id: "e2", type: .expense, amount: 10, currency: .cny,
            accountId: "a1", categoryId: "c1",
            occurredAt: 2, createdAt: 2,
            status: .confirmed, source: .manual, fxRateToBase: 1.0
        ))
    }

    func test_reload_filters_to_pending_review_only() throws {
        try seed()
        let vm = PendingReviewViewModel(env: env(), client: nil)
        vm.reload()
        XCTAssertEqual(vm.entries.count, 1)
        XCTAssertEqual(vm.entries[0].id, "e1")
    }

    func test_patch_updates_local_and_server() async throws {
        try seed()
        let client = FakePatchClient()
        client.returnEntry = Entry(
            id: "e1", type: .expense, amount: 35, currency: .cny,
            accountId: "a1", categoryId: "c1",
            occurredAt: 1, createdAt: 1,
            status: .confirmed, source: .voice, fxRateToBase: 1.0
        )
        let vm = PendingReviewViewModel(env: env(), client: client)
        let ok = await vm.patch(id: "e1", categoryId: "c1", status: .confirmed)
        XCTAssertTrue(ok)
        XCTAssertEqual(client.sent.first?.0, "e1")
        XCTAssertEqual(client.sent.first?.1.categoryId, "c1")
        XCTAssertEqual(client.sent.first?.1.status, .confirmed)

        // 本地 store 更新了状态 → reload 后 entries 列表空
        vm.reload()
        XCTAssertEqual(vm.entries.count, 0)
    }

    func test_patch_without_client_fails() async {
        let vm = PendingReviewViewModel(env: env(), client: nil)
        let ok = await vm.patch(id: "x", status: .confirmed)
        XCTAssertFalse(ok)
        XCTAssertNotNil(vm.lastError)
    }

    func test_delete_calls_server_and_removes_local() async throws {
        try seed()
        let client = FakePatchClient()
        let vm = PendingReviewViewModel(env: env(), client: client)
        vm.reload()
        XCTAssertEqual(vm.entries.count, 1)

        let ok = await vm.deleteEntry(id: "e1")
        XCTAssertTrue(ok)
        XCTAssertEqual(client.deletedIds, ["e1"])
        XCTAssertEqual(try store.listEntries(since: 0, limit: 100).map(\.id), ["e2"])

        vm.reload()
        XCTAssertEqual(vm.entries.count, 0)
    }
}

import XCTest
import LedgerKit
import struct LedgerKit.Category
@testable import VoiceLedger

@MainActor
final class AccountsViewModelTests: XCTestCase {

    private var store: LedgerStore!

    override func setUpWithError() throws {
        store = try LedgerStore(path: ":memory:")
    }
    override func tearDown() { store = nil }

    private func env() -> AppEnvironment {
        AppEnvironment(store: store, config: BackendConfig(defaults: UserDefaults(suiteName: "avm-\(UUID().uuidString)")!))
    }

    final class FakeAccountsClient: AccountsClient, @unchecked Sendable {
        var created: [AccountCreateRequest] = []
        var deletedIds: [String] = []
        var shouldFailDelete = false
        var returnAccount: Account = Account(
            id: "new-id", name: "PLACEHOLDER", type: .cash, currency: .cny,
            initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1
        )
        func createAccount(_ req: AccountCreateRequest) async throws -> Account {
            created.append(req)
            return Account(
                id: returnAccount.id,
                name: req.name, type: req.type, currency: req.currency,
                initialBalance: req.initialBalance, isArchived: req.isArchived,
                createdAt: returnAccount.createdAt, updatedAt: returnAccount.updatedAt
            )
        }
        func deleteAccount(id: String) async throws {
            if shouldFailDelete { throw LedgerClientError.notFound }
            deletedIds.append(id)
        }
    }

    func test_reload_reads_local_store() throws {
        try store.upsertAccount(Account(id: "a1", name: "支付宝", type: .payment, currency: .cny,
                                        initialBalance: 0, isArchived: false,
                                        createdAt: 1, updatedAt: 1))
        let vm = AccountsViewModel(env: env(), client: nil)
        vm.reload()
        XCTAssertEqual(vm.accounts.count, 1)
        XCTAssertEqual(vm.accounts[0].name, "支付宝")
    }

    func test_balance_lookup_includes_initial() throws {
        try store.upsertAccount(Account(id: "a1", name: "微信", type: .payment, currency: .cny,
                                        initialBalance: 777, isArchived: false,
                                        createdAt: 1, updatedAt: 1))
        let vm = AccountsViewModel(env: env(), client: nil)
        vm.reload()
        XCTAssertEqual(vm.balance(for: "a1"), 777)
    }

    func test_create_calls_client_and_upserts_local() async throws {
        let client = FakeAccountsClient()
        let vm = AccountsViewModel(env: env(), client: client)

        let ok = await vm.create(name: "招行", type: .bank, currency: .cny, initialBalance: 0)
        XCTAssertTrue(ok)
        XCTAssertEqual(client.created.first?.name, "招行")

        vm.reload()
        XCTAssertTrue(vm.accounts.contains(where: { $0.name == "招行" }))
    }

    func test_create_without_client_fails_with_error() async {
        let vm = AccountsViewModel(env: env(), client: nil)
        let ok = await vm.create(name: "x", type: .cash, currency: .cny, initialBalance: 0)
        XCTAssertFalse(ok)
        XCTAssertNotNil(vm.lastError)
    }

    func test_balance_refreshes_after_entry_upsert_then_reload() throws {
        // Bug 修复回归测试：之前 balance(for:) 是动态 DB 查询,SwiftUI 不追踪 DB 依赖,
        // 所以 entry 变化后余额不更新。现在 reload 时一次性算好并缓存,应能正确刷新。
        try store.upsertAccount(Account(id: "a1", name: "支付宝", type: .payment, currency: .cny,
                                        initialBalance: 0, isArchived: false,
                                        createdAt: 1, updatedAt: 1))
        try store.upsertCategory(Category(id: "c1", name: "工资", kind: .income, isArchived: false))
        let vm = AccountsViewModel(env: env(), client: nil)
        vm.reload()
        XCTAssertEqual(vm.balance(for: "a1"), 0)

        // 模拟语音入账一笔收入 4000
        try store.upsertEntry(Entry(
            id: "e1", type: .income, amount: 4000, currency: .cny,
            accountId: "a1", categoryId: "c1",
            occurredAt: 100, createdAt: 100,
            status: .confirmed, source: .voice, fxRateToBase: 1.0
        ))

        // 旧行为：直接调 vm.balance 应该能变（因为 reload 前是 stale）
        // 新行为：需要先 reload 才能看到变化
        vm.reload()
        XCTAssertEqual(vm.balance(for: "a1"), 4000)
    }

    func test_delete_account_cascades_locally_and_bumps_data_version() async throws {
        try store.upsertAccount(Account(id: "a1", name: "支付宝", type: .payment, currency: .cny,
                                        initialBalance: 0, isArchived: false,
                                        createdAt: 1, updatedAt: 1))
        try store.upsertAccount(Account(id: "a2", name: "其他", type: .bank, currency: .cny,
                                        initialBalance: 0, isArchived: false,
                                        createdAt: 1, updatedAt: 1))
        try store.upsertCategory(Category(id: "c1", name: "餐饮", kind: .expense, isArchived: false))
        try store.upsertEntry(Entry(
            id: "e1", type: .expense, amount: 30, currency: .cny,
            accountId: "a1", categoryId: "c1",
            occurredAt: 1, createdAt: 1,
            status: .confirmed, source: .voice, fxRateToBase: 1.0))
        try store.upsertEntry(Entry(
            id: "e2", type: .expense, amount: 40, currency: .cny,
            accountId: "a2", categoryId: "c1",
            occurredAt: 1, createdAt: 2,
            status: .confirmed, source: .voice, fxRateToBase: 1.0))

        let e = env()
        let client = FakeAccountsClient()
        let vm = AccountsViewModel(env: e, client: client)
        let beforeVersion = e.dataVersion

        let ok = await vm.deleteAccount(id: "a1")
        XCTAssertTrue(ok)
        XCTAssertEqual(client.deletedIds, ["a1"])
        // 本地 a1 和它的 entry 都没了,a2 的 entry 保留
        XCTAssertEqual(try store.listAccounts().map(\.id), ["a2"])
        XCTAssertEqual(try store.listEntries(since: 0, limit: 100).map(\.id), ["e2"])
        // dataVersion 被 bump
        XCTAssertGreaterThan(e.dataVersion, beforeVersion)
    }

    func test_referencingEntryCount_reads_store() throws {
        try store.upsertAccount(Account(id: "a1", name: "支付宝", type: .payment, currency: .cny,
                                        initialBalance: 0, isArchived: false,
                                        createdAt: 1, updatedAt: 1))
        try store.upsertCategory(Category(id: "c1", name: "餐饮", kind: .expense, isArchived: false))
        try store.upsertEntry(Entry(
            id: "e1", type: .expense, amount: 10, currency: .cny,
            accountId: "a1", categoryId: "c1",
            occurredAt: 1, createdAt: 1,
            status: .confirmed, source: .voice, fxRateToBase: 1.0))

        let vm = AccountsViewModel(env: env(), client: nil)
        XCTAssertEqual(vm.referencingEntryCount(for: "a1"), 1)
        XCTAssertEqual(vm.referencingEntryCount(for: "nonexistent"), 0)
    }

    func test_vm_picks_up_env_client_added_after_init() async throws {
        let e = env()
        // 首次装机：env.client 为 nil
        let vm = AccountsViewModel(env: e)
        let okBefore = await vm.create(name: "x", type: .cash, currency: .cny, initialBalance: 0)
        XCTAssertFalse(okBefore)  // 没有 client，失败

        // 模拟用户在 Settings 里保存后端配置 → env.client 被重建
        e.config.setBaseURLString("https://mac.test:8000")
        e.config.authToken = "secret"
        e.rebuildClient()
        XCTAssertNotNil(e.client)

        // VM 读取 env.client 应该拿到新的 client（不是构造时的 snapshot）
        // 走到 create 时 client 不再是 nil，应调用到真实 LedgerClient（这里由于不能真实发请求，
        // 期待的是 lastError 不再是"未连接后端"而是网络错误）
        let okAfter = await vm.create(name: "y", type: .cash, currency: .cny, initialBalance: 0)
        XCTAssertFalse(okAfter)  // 因为 mac.test 解析不了，会是网络错误
        XCTAssertFalse(vm.lastError?.contains("未连接后端") ?? true,
                       "应当读取到新 client（非 nil），而不是 snapshot 的 nil")
    }
}

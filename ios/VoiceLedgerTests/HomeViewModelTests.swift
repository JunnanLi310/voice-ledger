import XCTest
import LedgerKit
import struct LedgerKit.Category
@testable import VoiceLedger

@MainActor
final class HomeViewModelTests: XCTestCase {

    private var store: LedgerStore!

    override func setUpWithError() throws { store = try LedgerStore(path: ":memory:") }
    override func tearDown() { store = nil }

    private func env() -> AppEnvironment {
        AppEnvironment(store: store, config: BackendConfig(defaults: UserDefaults(suiteName: "hvm-\(UUID().uuidString)")!))
    }

    func test_total_assets_sums_cny_accounts() throws {
        try store.upsertAccount(Account(id: "a1", name: "支付宝", type: .payment, currency: .cny,
                                        initialBalance: 100, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertAccount(Account(id: "a2", name: "招行", type: .bank, currency: .cny,
                                        initialBalance: 500, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertAccount(Account(id: "a3", name: "美股账户", type: .investment, currency: .usd,
                                        initialBalance: 200, isArchived: false, createdAt: 1, updatedAt: 1))

        let vm = HomeViewModel(env: env())
        vm.reload()

        XCTAssertEqual(vm.totalAssetsCNY, 600, "M2b 阶段只把 CNY 账户相加，非 CNY 不计")
    }

    func test_recent_entries_returns_newest_first() throws {
        try store.upsertAccount(Account(id: "a1", name: "x", type: .cash, currency: .cny,
                                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertCategory(Category(id: "c1", name: "x", kind: .expense, isArchived: false))
        for i in 0..<15 {
            try store.upsertEntry(Entry(
                id: "e\(i)", type: .expense, amount: Double(10 + i), currency: .cny,
                accountId: "a1", categoryId: "c1",
                occurredAt: i, createdAt: i,
                status: .confirmed, source: .manual, fxRateToBase: 1.0
            ))
        }
        let vm = HomeViewModel(env: env())
        vm.reload()
        // M6 R2：扩大到 30 条支持 date-grouped UI 展示多天
        XCTAssertEqual(vm.recentEntries.count, 15, "15 条全部返回")
        XCTAssertEqual(vm.recentEntries.first?.id, "e14")
    }

    func test_pending_review_count_excludes_confirmed() throws {
        try store.upsertAccount(Account(id: "a1", name: "x", type: .cash, currency: .cny,
                                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertCategory(Category(id: "c1", name: "x", kind: .expense, isArchived: false))
        try store.upsertEntry(Entry(
            id: "e1", type: .expense, amount: 1, currency: .cny,
            accountId: "a1", categoryId: "c1", occurredAt: 1, createdAt: 1,
            status: .confirmed, source: .manual, fxRateToBase: 1.0
        ))
        try store.upsertEntry(Entry(
            id: "e2", type: .expense, amount: 2, currency: .cny,
            accountId: "a1", categoryId: "c1", occurredAt: 2, createdAt: 2,
            status: .pendingReview, source: .voice, fxRateToBase: 1.0
        ))

        let vm = HomeViewModel(env: env())
        vm.reload()
        XCTAssertEqual(vm.pendingReviewCount, 1)
    }

    func test_total_assets_includes_usd_account_at_latest_fx_rate() throws {
        try store.upsertAccount(Account(id: "a-cny", name: "招行", type: .bank, currency: .cny,
                                        initialBalance: 100, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertAccount(Account(id: "a-usd", name: "IBKR", type: .investment, currency: .usd,
                                        initialBalance: 1000, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertCategory(Category(id: "c", name: "投资", kind: .expense, isArchived: false))

        // 给 USD 账户一笔带 fx_rate=7.2 的交易（支出 50 USD），用于求账户"最新 fx_rate"
        try store.upsertEntry(Entry(
            id: "e1", type: .expense, amount: 50, currency: .usd,
            accountId: "a-usd", categoryId: "c",
            occurredAt: 1_000, createdAt: 1_000,
            status: .confirmed, source: .manual, fxRateToBase: 7.2
        ))

        let vm = HomeViewModel(env: env())
        vm.reload()
        // USD 账户余额：1000 - 50 = 950 USD；折算 = 950 * 7.2 = 6840
        // CNY 账户余额：100
        // 总计：100 + 6840 = 6940
        XCTAssertEqual(vm.totalAssetsCNY, 6940, accuracy: 0.01)
    }

    func test_total_assets_skips_usd_account_without_fx_rate() throws {
        // USD 账户但没有任何带 fx_rate 的 entry
        try store.upsertAccount(Account(id: "a-cny", name: "招行", type: .bank, currency: .cny,
                                        initialBalance: 100, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertAccount(Account(id: "a-usd", name: "IBKR", type: .investment, currency: .usd,
                                        initialBalance: 1000, isArchived: false, createdAt: 1, updatedAt: 1))
        let vm = HomeViewModel(env: env())
        vm.reload()
        XCTAssertEqual(vm.totalAssetsCNY, 100, accuracy: 0.01, "无 fx 数据的 USD 账户跳过")
    }
}

import XCTest
import LedgerKit
import struct LedgerKit.Category
@testable import VoiceLedger

@MainActor
final class CategoriesViewModelTests: XCTestCase {

    private var store: LedgerStore!

    override func setUpWithError() throws {
        store = try LedgerStore(path: ":memory:")
    }
    override func tearDown() { store = nil }

    private func env() -> AppEnvironment {
        AppEnvironment(store: store, config: BackendConfig(defaults: UserDefaults(suiteName: "cvm-\(UUID().uuidString)")!))
    }

    final class FakeCategoriesClient: CategoriesClient, @unchecked Sendable {
        var created: [CategoryCreateRequest] = []
        func createCategory(_ req: CategoryCreateRequest) async throws -> Category {
            created.append(req)
            return Category(id: UUID().uuidString, name: req.name, kind: req.kind, isArchived: req.isArchived)
        }
    }

    func test_reload_groups_by_kind() throws {
        try store.upsertCategory(Category(id: "c1", name: "餐饮", kind: .expense, isArchived: false))
        try store.upsertCategory(Category(id: "c2", name: "工资", kind: .income, isArchived: false))
        try store.upsertCategory(Category(id: "c3", name: "交通", kind: .expense, isArchived: false))

        let vm = CategoriesViewModel(env: env(), client: nil)
        vm.reload()
        XCTAssertEqual(vm.expense.map(\.name).sorted(), ["交通", "餐饮"])
        XCTAssertEqual(vm.income.map(\.name), ["工资"])
    }

    func test_create_round_trips() async throws {
        let client = FakeCategoriesClient()
        let vm = CategoriesViewModel(env: env(), client: client)
        let ok = await vm.create(name: "购物", kind: .expense)
        XCTAssertTrue(ok)
        XCTAssertEqual(client.created.first?.name, "购物")
        vm.reload()
        XCTAssertTrue(vm.expense.contains(where: { $0.name == "购物" }))
    }

    func test_create_without_client_fails() async {
        let vm = CategoriesViewModel(env: env(), client: nil)
        let ok = await vm.create(name: "x", kind: .expense)
        XCTAssertFalse(ok)
        XCTAssertNotNil(vm.lastError)
    }

    // MARK: - Editorial Finance Redesign (2026-04-18): hero stats

    private func seedMonthEntries(_ store: LedgerStore) throws {
        let now = Int(Date().timeIntervalSince1970)
        let oneDay = 86400
        try store.upsertAccount(Account(id: "a1", name: "招行", type: .bank, currency: .cny,
                                        initialBalance: 10000, isArchived: false,
                                        createdAt: 1, updatedAt: 1))
        try store.upsertCategory(Category(id: "c-food", name: "餐饮", kind: .expense, isArchived: false))
        try store.upsertCategory(Category(id: "c-wage", name: "工资", kind: .income, isArchived: false))
        try store.upsertEntry(Entry(
            id: "e1", type: .expense, amount: 35, currency: .cny, accountId: "a1",
            categoryId: "c-food", occurredAt: now - oneDay, createdAt: now
        ))
        try store.upsertEntry(Entry(
            id: "e2", type: .expense, amount: 65, currency: .cny, accountId: "a1",
            categoryId: "c-food", occurredAt: now - 2 * oneDay, createdAt: now
        ))
        try store.upsertEntry(Entry(
            id: "e3", type: .income, amount: 5000, currency: .cny, accountId: "a1",
            categoryId: "c-wage", occurredAt: now - 3 * oneDay, createdAt: now
        ))
    }

    func test_monthlyTotal_sums_current_month_by_kind() throws {
        try seedMonthEntries(store)
        let vm = CategoriesViewModel(env: env(), client: nil)
        vm.reload()
        XCTAssertEqual(vm.monthlyTotal(kind: .expense), 100, accuracy: 0.001)
        XCTAssertEqual(vm.monthlyTotal(kind: .income), 5000, accuracy: 0.001)
    }

    func test_distinctCategoriesUsed_unique_by_kind() throws {
        try seedMonthEntries(store)
        let vm = CategoriesViewModel(env: env(), client: nil)
        vm.reload()
        XCTAssertEqual(vm.distinctCategoriesUsed(kind: .expense), 1)
        XCTAssertEqual(vm.distinctCategoriesUsed(kind: .income), 1)
    }

    func test_monthEntryCount_counts_by_kind() throws {
        try seedMonthEntries(store)
        let vm = CategoriesViewModel(env: env(), client: nil)
        vm.reload()
        XCTAssertEqual(vm.monthEntryCount(kind: .expense), 2)
        XCTAssertEqual(vm.monthEntryCount(kind: .income), 1)
    }

    func test_create_with_icon_and_color_passes_through() async throws {
        let client = FakeCategoriesClient()
        let vm = CategoriesViewModel(env: env(), client: client)
        let ok = await vm.create(name: "健身", kind: .expense, iconName: "figure.run", iconColor: "green")
        XCTAssertTrue(ok)
        XCTAssertEqual(client.created.first?.iconName, "figure.run")
        XCTAssertEqual(client.created.first?.iconColor, "green")
    }
}

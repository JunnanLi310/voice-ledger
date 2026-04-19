import XCTest
import GRDB
@testable import LedgerKit

final class LedgerStoreTests: XCTestCase {
    var store: LedgerStore!

    override func setUpWithError() throws {
        store = try LedgerStore(path: ":memory:")
    }

    override func tearDown() {
        store = nil
    }

    // MARK: Accounts

    func test_insert_and_list_account() throws {
        let a = Account(
            id: "a-1", name: "支付宝", type: .payment, currency: .cny,
            initialBalance: 0, isArchived: false,
            createdAt: 1, updatedAt: 1
        )
        try store.upsertAccount(a)
        let all = try store.listAccounts()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].name, "支付宝")
    }

    func test_upsert_updates_existing() throws {
        let a = Account(id: "a-1", name: "支付宝", type: .payment, currency: .cny,
                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1)
        try store.upsertAccount(a)
        var updated = a
        updated.initialBalance = 500
        updated.updatedAt = 2
        try store.upsertAccount(updated)
        let all = try store.listAccounts()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].initialBalance, 500)
    }

    func test_get_account_by_id() throws {
        let a = Account(id: "a-1", name: "微信", type: .payment, currency: .cny,
                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1)
        try store.upsertAccount(a)
        let found = try store.getAccount(id: "a-1")
        XCTAssertEqual(found?.name, "微信")
        XCTAssertNil(try store.getAccount(id: "does-not-exist"))
    }

    func test_delete_account() throws {
        let a = Account(id: "a-1", name: "临时", type: .cash, currency: .cny,
                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1)
        try store.upsertAccount(a)
        try store.deleteAccount(id: "a-1")
        XCTAssertEqual(try store.listAccounts().count, 0)
    }

    func test_delete_account_cascades_referencing_entries() throws {
        // M5b：删账户要级联删 entries（account_id 或 counter_account_id）。
        let a = Account(id: "a-1", name: "A", type: .payment, currency: .cny,
                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1)
        let b = Account(id: "a-2", name: "B", type: .bank, currency: .cny,
                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1)
        try store.upsertAccount(a)
        try store.upsertAccount(b)
        try store.upsertCategory(Category(id: "c-1", name: "餐饮", kind: .expense, isArchived: false))

        // a 作为 account_id 的 expense
        try store.upsertEntry(Entry(
            id: "e1", type: .expense, amount: 10, currency: .cny,
            accountId: "a-1", categoryId: "c-1",
            occurredAt: 1, createdAt: 1,
            status: .confirmed, source: .voice, fxRateToBase: 1.0))
        // a→b 的 transfer（a 作为 account_id）
        try store.upsertEntry(Entry(
            id: "e2", type: .transfer, amount: 50, currency: .cny,
            accountId: "a-1", counterAccountId: "a-2",
            occurredAt: 1, createdAt: 2,
            status: .confirmed, source: .voice, fxRateToBase: 1.0))
        // b→a 的 transfer（a 作为 counter_account_id）
        try store.upsertEntry(Entry(
            id: "e3", type: .transfer, amount: 20, currency: .cny,
            accountId: "a-2", counterAccountId: "a-1",
            occurredAt: 1, createdAt: 3,
            status: .confirmed, source: .voice, fxRateToBase: 1.0))
        // b 独立的 entry（不应被删）
        try store.upsertEntry(Entry(
            id: "e4", type: .expense, amount: 77, currency: .cny,
            accountId: "a-2", categoryId: "c-1",
            occurredAt: 1, createdAt: 4,
            status: .confirmed, source: .voice, fxRateToBase: 1.0))

        XCTAssertEqual(try store.entriesReferencingAccount(id: "a-1"), 3)
        XCTAssertEqual(try store.entriesReferencingAccount(id: "a-2"), 3)

        try store.deleteAccount(id: "a-1")

        let remaining = try store.listEntries(since: 0, limit: 100)
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining[0].id, "e4")

        XCTAssertEqual(try store.listAccounts().count, 1)
        XCTAssertEqual(try store.listAccounts()[0].id, "a-2")
    }

    func test_entriesReferencingAccount_zero_for_unused_account() throws {
        try store.upsertAccount(Account(id: "a-1", name: "未使用", type: .cash, currency: .cny,
                                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1))
        XCTAssertEqual(try store.entriesReferencingAccount(id: "a-1"), 0)
    }

    // MARK: - Holdings (M5d)

    func test_upsert_and_list_holding() throws {
        try store.upsertAccount(Account(id: "a-1", name: "IBKR", type: .investment, currency: .usd,
                                        initialBalance: 10000, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertHolding(Holding(
            id: "h-1", accountId: "a-1", symbol: "AAPL",
            name: "苹果",
            quantity: 100, avgCost: 200,
            currency: .usd, market: .us,
            createdAt: 1, updatedAt: 1
        ))

        let all = try store.listHoldings()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].symbol, "AAPL")
        XCTAssertEqual(all[0].name, "苹果")
        XCTAssertEqual(all[0].displayName, "苹果")
        XCTAssertEqual(all[0].quantity, 100)
    }

    func test_listHoldings_filtered_by_account() throws {
        try store.upsertAccount(Account(id: "a-1", name: "IBKR", type: .investment, currency: .usd,
                                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertAccount(Account(id: "a-2", name: "老虎", type: .investment, currency: .usd,
                                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertHolding(Holding(
            id: "h-1", accountId: "a-1", symbol: "AAPL",
            quantity: 10, avgCost: 200, currency: .usd, market: .us, createdAt: 1, updatedAt: 1))
        try store.upsertHolding(Holding(
            id: "h-2", accountId: "a-2", symbol: "TSLA",
            quantity: 5, avgCost: 300, currency: .usd, market: .us, createdAt: 1, updatedAt: 1))

        XCTAssertEqual(try store.listHoldings(accountId: "a-1").count, 1)
        XCTAssertEqual(try store.listHoldings(accountId: "a-1")[0].symbol, "AAPL")
        XCTAssertEqual(try store.listHoldings().count, 2)
    }

    func test_deleteAccount_cascades_holdings() throws {
        try store.upsertAccount(Account(id: "a-1", name: "IBKR", type: .investment, currency: .usd,
                                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertHolding(Holding(
            id: "h-1", accountId: "a-1", symbol: "AAPL",
            quantity: 10, avgCost: 200, currency: .usd, market: .us, createdAt: 1, updatedAt: 1))

        try store.deleteAccount(id: "a-1")
        XCTAssertEqual(try store.listHoldings().count, 0, "FK ON DELETE CASCADE 应连带删 holdings")
    }

    // MARK: - Stock prices

    func test_latest_stock_prices_per_symbol() throws {
        try store.upsertStockPrice(StockPrice(
            symbol: "AAPL", price: 200, currency: .usd,
            changePct: 1.5, fetchedAt: 100, source: "test"))
        try store.upsertStockPrice(StockPrice(
            symbol: "AAPL", price: 210, currency: .usd,
            changePct: 5.0, fetchedAt: 200, source: "test"))
        try store.upsertStockPrice(StockPrice(
            symbol: "TSLA", price: 300, currency: .usd,
            changePct: -1.0, fetchedAt: 100, source: "test"))

        let all = try store.latestStockPrices()
        XCTAssertEqual(all.count, 2)
        let aaplPrice = all.first(where: { $0.symbol == "AAPL" })
        XCTAssertEqual(aaplPrice?.price, 210, "应取最新那条 (fetchedAt=200)")
    }

    // MARK: Categories

    func test_insert_and_list_category() throws {
        try store.upsertCategory(Category(id: "c-1", name: "餐饮", kind: .expense, isArchived: false))
        try store.upsertCategory(Category(id: "c-2", name: "工资", kind: .income, isArchived: false))
        let all = try store.listCategories()
        XCTAssertEqual(all.count, 2)
        XCTAssertTrue(all.contains(where: { $0.name == "餐饮" && $0.kind == .expense }))
    }

    func test_upsert_updates_category() throws {
        try store.upsertCategory(Category(id: "c-1", name: "餐饮", kind: .expense, isArchived: false))
        try store.upsertCategory(Category(id: "c-1", name: "餐饮", kind: .expense, isArchived: true))
        let all = try store.listCategories()
        XCTAssertEqual(all.count, 1)
        XCTAssertTrue(all[0].isArchived)
    }

    func test_get_category_by_id() throws {
        try store.upsertCategory(Category(id: "c-1", name: "餐饮", kind: .expense, isArchived: false))
        let found = try store.getCategory(id: "c-1")
        XCTAssertEqual(found?.name, "餐饮")
        XCTAssertNil(try store.getCategory(id: "missing"))
    }

    func test_delete_category() throws {
        try store.upsertCategory(Category(id: "c-1", name: "餐饮", kind: .expense, isArchived: false))
        try store.deleteCategory(id: "c-1")
        XCTAssertEqual(try store.listCategories().count, 0)
    }

    // MARK: Category icons (M6 R1)

    func test_upsert_category_roundtrips_icons() throws {
        let cat = Category(id: "c-food", name: "餐饮", kind: .expense, isArchived: false,
                           iconName: "fork.knife", iconColor: "orange")
        try store.upsertCategory(cat)
        let fetched = try store.getCategory(id: "c-food")
        XCTAssertEqual(fetched?.iconName, "fork.knife")
        XCTAssertEqual(fetched?.iconColor, "orange")
    }

    func test_list_categories_preserves_icons() throws {
        try store.upsertCategory(Category(id: "c-1", name: "餐饮", kind: .expense, isArchived: false,
                                          iconName: "fork.knife", iconColor: "orange"))
        try store.upsertCategory(Category(id: "c-2", name: "工资", kind: .income, isArchived: false,
                                          iconName: "dollarsign.circle.fill", iconColor: "green"))
        let all = try store.listCategories()
        let food = all.first { $0.id == "c-1" }
        let salary = all.first { $0.id == "c-2" }
        XCTAssertEqual(food?.iconName, "fork.knife")
        XCTAssertEqual(food?.iconColor, "orange")
        XCTAssertEqual(salary?.iconName, "dollarsign.circle.fill")
        XCTAssertEqual(salary?.iconColor, "green")
    }

    func test_upsert_category_overwrites_icons() throws {
        try store.upsertCategory(Category(id: "c-1", name: "餐饮", kind: .expense, isArchived: false,
                                          iconName: "fork.knife", iconColor: "orange"))
        try store.upsertCategory(Category(id: "c-1", name: "餐饮", kind: .expense, isArchived: false,
                                          iconName: "cup.and.saucer.fill", iconColor: "red"))
        let fetched = try store.getCategory(id: "c-1")
        XCTAssertEqual(fetched?.iconName, "cup.and.saucer.fill")
        XCTAssertEqual(fetched?.iconColor, "red")
    }

    func test_category_icons_optional() throws {
        try store.upsertCategory(Category(id: "c-old", name: "Old", kind: .expense, isArchived: false))
        let fetched = try store.getCategory(id: "c-old")
        XCTAssertNil(fetched?.iconName)
        XCTAssertNil(fetched?.iconColor)
    }

    // MARK: Entries

    private func seedAccounts() throws {
        try store.upsertAccount(Account(id: "a-1", name: "支付宝", type: .payment, currency: .cny,
                                        initialBalance: 1000, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertAccount(Account(id: "a-2", name: "招行", type: .bank, currency: .cny,
                                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertCategory(Category(id: "c-1", name: "餐饮", kind: .expense, isArchived: false))
    }

    func test_insert_and_list_entry() throws {
        try seedAccounts()
        let e = Entry(
            id: "e-1", type: .expense, amount: 35, currency: .cny,
            accountId: "a-1", categoryId: "c-1",
            occurredAt: 1_700_000_000, createdAt: 1_700_000_010,
            status: .confirmed, source: .manual, fxRateToBase: 1.0
        )
        try store.upsertEntry(e)
        let all = try store.listEntries(since: 0, limit: 10)
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].id, "e-1")
    }

    func test_delete_entry() throws {
        try seedAccounts()
        let e = Entry(
            id: "e-1", type: .expense, amount: 35, currency: .cny,
            accountId: "a-1", categoryId: "c-1",
            occurredAt: 1, createdAt: 1,
            status: .confirmed, source: .manual, fxRateToBase: 1.0
        )
        try store.upsertEntry(e)
        try store.deleteEntry(id: "e-1")
        XCTAssertEqual(try store.listEntries(since: 0, limit: 10).count, 0)
    }

    func test_balance_expense_reduces_account() throws {
        try seedAccounts()  // a-1 initial_balance = 1000
        try store.upsertEntry(Entry(
            id: "e-1", type: .expense, amount: 200, currency: .cny,
            accountId: "a-1", categoryId: "c-1",
            occurredAt: 1, createdAt: 1,
            status: .confirmed, source: .manual, fxRateToBase: 1.0
        ))
        let balance = try store.balance(accountId: "a-1")
        XCTAssertEqual(balance, 800)
    }

    func test_balance_income_increases_account() throws {
        try seedAccounts()
        try store.upsertCategory(Category(id: "c-inc", name: "工资", kind: .income, isArchived: false))
        try store.upsertEntry(Entry(
            id: "e-1", type: .income, amount: 5000, currency: .cny,
            accountId: "a-2", categoryId: "c-inc",
            occurredAt: 1, createdAt: 1,
            status: .confirmed, source: .manual, fxRateToBase: 1.0
        ))
        XCTAssertEqual(try store.balance(accountId: "a-2"), 5000)
    }

    func test_balance_transfer_moves_between_accounts() throws {
        try seedAccounts()
        try store.upsertEntry(Entry(
            id: "e-1", type: .transfer, amount: 300, currency: .cny,
            accountId: "a-1", counterAccountId: "a-2",
            occurredAt: 1, createdAt: 1,
            status: .confirmed, source: .manual, fxRateToBase: 1.0
        ))
        XCTAssertEqual(try store.balance(accountId: "a-1"), 700)  // 1000 - 300
        XCTAssertEqual(try store.balance(accountId: "a-2"), 300)  // 0 + 300
    }

    func test_list_recent_entries_returns_newest_first_and_respects_limit() throws {
        try seedAccounts()
        for i in 0..<15 {
            try store.upsertEntry(Entry(
                id: "e\(i)", type: .expense, amount: Double(i + 1), currency: .cny,
                accountId: "a-1", categoryId: "c-1",
                occurredAt: i, createdAt: i,
                status: .confirmed, source: .manual, fxRateToBase: 1.0
            ))
        }
        let recent = try store.listRecentEntries(limit: 3)
        XCTAssertEqual(recent.count, 3)
        XCTAssertEqual(recent.map(\.id), ["e14", "e13", "e12"])
    }

    func test_pending_review_count() throws {
        try seedAccounts()
        try store.upsertEntry(Entry(id: "e1", type: .expense, amount: 1, currency: .cny,
                                    accountId: "a-1", categoryId: "c-1",
                                    occurredAt: 1, createdAt: 1,
                                    status: .confirmed, source: .manual, fxRateToBase: 1.0))
        try store.upsertEntry(Entry(id: "e2", type: .expense, amount: 2, currency: .cny,
                                    accountId: "a-1", categoryId: "c-1",
                                    occurredAt: 2, createdAt: 2,
                                    status: .pendingReview, source: .voice, fxRateToBase: 1.0))
        try store.upsertEntry(Entry(id: "e3", type: .expense, amount: 3, currency: .cny,
                                    accountId: "a-1", categoryId: "c-1",
                                    occurredAt: 3, createdAt: 3,
                                    status: .pendingReview, source: .voice, fxRateToBase: 1.0))
        XCTAssertEqual(try store.pendingReviewCount(), 2)
    }

    // MARK: Offline Queue

    func test_enqueue_returns_id_and_persists() throws {
        let id = try store.enqueue(rawText: "今天花了35", recordedAt: 1_700_000_000)
        XCTAssertFalse(id.isEmpty)
        let items = try store.pendingQueueItems()
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].id, id)
        XCTAssertEqual(items[0].rawText, "今天花了35")
        XCTAssertEqual(items[0].recordedAt, 1_700_000_000)
        XCTAssertEqual(items[0].retryCount, 0)
        XCTAssertNil(items[0].lastError)
    }

    func test_pending_queue_items_orders_by_recorded_at_asc() throws {
        let b = try store.enqueue(rawText: "later", recordedAt: 2_000)
        let a = try store.enqueue(rawText: "early", recordedAt: 1_000)
        let items = try store.pendingQueueItems()
        XCTAssertEqual(items.map(\.id), [a, b])
    }

    func test_markFailure_increments_retry_and_stores_error() throws {
        let id = try store.enqueue(rawText: "x", recordedAt: 1)
        try store.markFailure(id: id, error: "network timeout")
        try store.markFailure(id: id, error: "500 server")
        let items = try store.pendingQueueItems()
        XCTAssertEqual(items[0].retryCount, 2)
        XCTAssertEqual(items[0].lastError, "500 server")
    }

    func test_removeFromQueue_removes_only_target() throws {
        let a = try store.enqueue(rawText: "a", recordedAt: 1)
        _ = try store.enqueue(rawText: "b", recordedAt: 2)
        try store.removeFromQueue(id: a)
        let items = try store.pendingQueueItems()
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].rawText, "b")
    }

    func test_items_reaching_maxRetries_drop_out_of_pending() throws {
        let id = try store.enqueue(rawText: "poison", recordedAt: 1)
        for _ in 0..<LedgerStore.maxQueueRetries {
            try store.markFailure(id: id, error: "mock")
        }
        XCTAssertEqual(try store.pendingQueueItems().count, 0,
                       "retryCount == maxQueueRetries → 不再列为 pending")
        let poisoned = try store.poisonedQueueItems()
        XCTAssertEqual(poisoned.count, 1)
        XCTAssertEqual(poisoned[0].id, id)
        XCTAssertEqual(poisoned[0].retryCount, LedgerStore.maxQueueRetries)
    }

    func test_requeue_resets_retry_count_and_clears_error() throws {
        let id = try store.enqueue(rawText: "poison", recordedAt: 1)
        for _ in 0..<LedgerStore.maxQueueRetries {
            try store.markFailure(id: id, error: "mock")
        }
        XCTAssertEqual(try store.poisonedQueueItems().count, 1)

        try store.requeue(id: id)

        // 现在该回到 pending,retry_count = 0,last_error = nil
        XCTAssertEqual(try store.poisonedQueueItems().count, 0)
        let pending = try store.pendingQueueItems()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending[0].id, id)
        XCTAssertEqual(pending[0].retryCount, 0)
        XCTAssertNil(pending[0].lastError)
    }
}

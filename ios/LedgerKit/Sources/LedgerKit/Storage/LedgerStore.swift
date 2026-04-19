import Foundation
import GRDB

/// 本地 SQLite 存储，线程安全（内部用 DatabaseQueue）。
///
/// Thread-safe local store backed by a GRDB `DatabaseQueue`.
///
/// Marked `@unchecked Sendable` because:
/// - All stored properties are `let`
/// - `DatabaseQueue` serializes all DB access internally
/// - No shared mutable state in this type
public final class LedgerStore: @unchecked Sendable {
    let dbQueue: DatabaseQueue

    /// - Parameter path: 文件路径；传 `":memory:"` 得到内存 DB（仅测试用）
    public init(path: String) throws {
        var config = Configuration()
        config.foreignKeysEnabled = true
        if path == ":memory:" {
            self.dbQueue = try DatabaseQueue(configuration: config)
        } else {
            self.dbQueue = try DatabaseQueue(path: path, configuration: config)
        }
        try Schema.migrator().migrate(dbQueue)
    }

    // MARK: - Account CRUD

    public func upsertAccount(_ a: Account) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO accounts (id, name, type, currency, initial_balance, is_archived, created_at, updated_at)
                VALUES (?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    type = excluded.type,
                    currency = excluded.currency,
                    initial_balance = excluded.initial_balance,
                    is_archived = excluded.is_archived,
                    updated_at = excluded.updated_at
                """, arguments: [
                    a.id, a.name, a.type.rawValue, a.currency.rawValue,
                    a.initialBalance, a.isArchived ? 1 : 0,
                    a.createdAt, a.updatedAt
                ])
        }
    }

    public func listAccounts() throws -> [Account] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM accounts ORDER BY created_at ASC")
            return try rows.map(Self.rowToAccount(_:))
        }
    }

    public func getAccount(id: String) throws -> Account? {
        try dbQueue.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM accounts WHERE id = ?", arguments: [id]) else {
                return nil
            }
            return try Self.rowToAccount(row)
        }
    }

    /// M5b：级联删除。先删所有引用该账户的 entries（作为 account_id 或 counter_account_id），
    /// 再删账户本身。事务内完成；FK 约束（RESTRICT）会在顺序不对时阻止。
    public func deleteAccount(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
                DELETE FROM entries
                WHERE account_id = ? OR counter_account_id = ?
                """, arguments: [id, id])
            try db.execute(sql: "DELETE FROM accounts WHERE id = ?", arguments: [id])
        }
    }

    /// 返回有多少 entries 引用了该账户（account_id 或 counter_account_id）。
    /// 用于删除确认对话框显示"将一并删除 N 条相关记录"。
    public func entriesReferencingAccount(id: String) throws -> Int {
        try dbQueue.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM entries
                WHERE account_id = ? OR counter_account_id = ?
                """, arguments: [id, id]) ?? 0
        }
    }

    // MARK: - Category CRUD

    public func upsertCategory(_ c: Category) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO categories (id, name, kind, is_archived, icon_name, icon_color)
                VALUES (?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    kind = excluded.kind,
                    is_archived = excluded.is_archived,
                    icon_name = excluded.icon_name,
                    icon_color = excluded.icon_color
                """, arguments: [
                    c.id, c.name, c.kind.rawValue, c.isArchived ? 1 : 0,
                    c.iconName, c.iconColor,
                ])
        }
    }

    public func listCategories() throws -> [Category] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM categories ORDER BY kind, name")
            return try rows.map(Self.rowToCategory(_:))
        }
    }

    public func getCategory(id: String) throws -> Category? {
        try dbQueue.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM categories WHERE id = ?", arguments: [id]) else {
                return nil
            }
            return try Self.rowToCategory(row)
        }
    }

    static func rowToCategory(_ row: Row) throws -> Category {
        guard let kindRaw: String = row["kind"], let kind = CategoryKind(rawValue: kindRaw) else {
            throw LedgerStoreError.decode("invalid kind in categories row")
        }
        return Category(
            id: row["id"], name: row["name"], kind: kind,
            isArchived: (row["is_archived"] as Int) != 0,
            iconName: row["icon_name"],
            iconColor: row["icon_color"]
        )
    }

    public func deleteCategory(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM categories WHERE id = ?", arguments: [id])
        }
    }

    // MARK: - Entry CRUD

    private static let entryColumns = """
        id, type, amount, currency, account_id, counter_account_id, category_id,
        merchant, note, occurred_at, created_at, status, source,
        suggested_category, raw_text, llm_meta, fx_rate_to_base, holding_ref_id,
        holding_delta_qty, holding_unit_price
        """

    public func upsertEntry(_ e: Entry) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO entries (\(Self.entryColumns))
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET
                    type = excluded.type, amount = excluded.amount, currency = excluded.currency,
                    account_id = excluded.account_id, counter_account_id = excluded.counter_account_id,
                    category_id = excluded.category_id,
                    merchant = excluded.merchant, note = excluded.note,
                    occurred_at = excluded.occurred_at, status = excluded.status,
                    source = excluded.source, suggested_category = excluded.suggested_category,
                    raw_text = excluded.raw_text, llm_meta = excluded.llm_meta,
                    fx_rate_to_base = excluded.fx_rate_to_base,
                    holding_ref_id = excluded.holding_ref_id,
                    holding_delta_qty = excluded.holding_delta_qty,
                    holding_unit_price = excluded.holding_unit_price
                """, arguments: [
                    e.id, e.type.rawValue, e.amount, e.currency.rawValue,
                    e.accountId, e.counterAccountId, e.categoryId,
                    e.merchant, e.note, e.occurredAt, e.createdAt,
                    e.status.rawValue, e.source.rawValue,
                    e.suggestedCategory, e.rawText, e.llmMeta, e.fxRateToBase,
                    e.holdingRefId,
                    e.holdingDeltaQty, e.holdingUnitPrice,
                ])
        }
    }

    public func listEntries(since: Int, limit: Int) throws -> [Entry] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT \(Self.entryColumns) FROM entries
                WHERE created_at >= ? ORDER BY created_at ASC LIMIT ?
                """, arguments: [since, limit])
            return try rows.map(Self.rowToEntry(_:))
        }
    }

    /// Stats: 按 occurred_at 区间取 entries (inclusive bounds), 按 occurredAt 升序。
    /// 不加 limit ——统计场景需要全量聚合。
    public func listEntriesInRange(occurredAtStart start: Int, occurredAtEnd end: Int) throws -> [Entry] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT \(Self.entryColumns) FROM entries
                WHERE occurred_at >= ? AND occurred_at <= ?
                ORDER BY occurred_at ASC
                """, arguments: [start, end])
            return try rows.map(Self.rowToEntry(_:))
        }
    }

    public func deleteEntry(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM entries WHERE id = ?", arguments: [id])
        }
    }

    /// 拉最近 N 条条目（按 createdAt 降序）。比 listEntries(since:limit:) 更适合首页展示。
    public func listRecentEntries(limit: Int) throws -> [Entry] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT \(Self.entryColumns) FROM entries
                ORDER BY created_at DESC LIMIT ?
                """, arguments: [limit])
            return try rows.map(Self.rowToEntry(_:))
        }
    }

    /// 统计处于 pending_review 状态的条目数。
    public func pendingReviewCount() throws -> Int {
        try dbQueue.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM entries WHERE status = 'pending_review'
                """) ?? 0
        }
    }

    /// 账户当前余额 = 账户 initial_balance + 所有相关 entries 的 signedAmount 累加。
    /// 排除 status='failed' (LLM 兜底条目) 和 suggested_category=pendingTrade
    /// (trade 缺账户挂的占位 entry;amount 是 trade 总价但账户还没确认,算进去会让
    /// fallback 账户假性扣钱)。
    public func balance(accountId: String) throws -> Double {
        try dbQueue.read { db in
            let initial: Double = try Double.fetchOne(
                db, sql: "SELECT initial_balance FROM accounts WHERE id = ?",
                arguments: [accountId]
            ) ?? 0

            let exclude = "status != 'failed' AND COALESCE(suggested_category, '') != '\(Entry.pendingTradeSuggestedCategory)'"

            let expense: Double = try Double.fetchOne(db, sql: """
                SELECT COALESCE(SUM(amount), 0) FROM entries
                WHERE type = 'expense' AND account_id = ? AND \(exclude)
                """, arguments: [accountId]) ?? 0

            let income: Double = try Double.fetchOne(db, sql: """
                SELECT COALESCE(SUM(amount), 0) FROM entries
                WHERE type = 'income' AND account_id = ? AND \(exclude)
                """, arguments: [accountId]) ?? 0

            let transferOut: Double = try Double.fetchOne(db, sql: """
                SELECT COALESCE(SUM(amount), 0) FROM entries
                WHERE type = 'transfer' AND account_id = ? AND \(exclude)
                """, arguments: [accountId]) ?? 0

            let transferIn: Double = try Double.fetchOne(db, sql: """
                SELECT COALESCE(SUM(amount), 0) FROM entries
                WHERE type = 'transfer' AND counter_account_id = ? AND \(exclude)
                """, arguments: [accountId]) ?? 0

            return initial - expense + income - transferOut + transferIn
        }
    }

    // MARK: - Entry row mapping

    static func rowToEntry(_ row: Row) throws -> Entry {
        guard
            let typeRaw: String = row["type"], let type = EntryType(rawValue: typeRaw),
            let currencyRaw: String = row["currency"], let currency = Currency(rawValue: currencyRaw),
            let statusRaw: String = row["status"], let status = EntryStatus(rawValue: statusRaw),
            let sourceRaw: String = row["source"], let source = EntrySource(rawValue: sourceRaw)
        else {
            throw LedgerStoreError.decode("invalid enum in entries row")
        }
        return Entry(
            id: row["id"], type: type, amount: row["amount"], currency: currency,
            accountId: row["account_id"], counterAccountId: row["counter_account_id"],
            categoryId: row["category_id"], merchant: row["merchant"], note: row["note"],
            occurredAt: row["occurred_at"], createdAt: row["created_at"],
            status: status, source: source,
            suggestedCategory: row["suggested_category"],
            rawText: row["raw_text"],
            llmMeta: row["llm_meta"],
            fxRateToBase: row["fx_rate_to_base"],
            holdingRefId: row["holding_ref_id"],
            holdingDeltaQty: row["holding_delta_qty"],
            holdingUnitPrice: row["holding_unit_price"]
        )
    }

    // MARK: - Holdings (M5d)

    public func upsertHolding(_ h: Holding) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO holdings (id, account_id, symbol, name, quantity, avg_cost, currency, market, created_at, updated_at, init_qty, init_cost)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    quantity = excluded.quantity,
                    avg_cost = excluded.avg_cost,
                    currency = excluded.currency,
                    market = excluded.market,
                    updated_at = excluded.updated_at,
                    init_qty = excluded.init_qty,
                    init_cost = excluded.init_cost
                """, arguments: [
                    h.id, h.accountId, h.symbol, h.name, h.quantity, h.avgCost,
                    h.currency.rawValue, h.market.rawValue,
                    h.createdAt, h.updatedAt,
                    h.initQty, h.initCost,
                ])
        }
    }

    public func deleteHolding(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM holdings WHERE id = ?", arguments: [id])
        }
    }

    public func listHoldings(accountId: String? = nil) throws -> [Holding] {
        try dbQueue.read { db in
            let rows: [Row]
            if let accountId {
                rows = try Row.fetchAll(db,
                    sql: "SELECT * FROM holdings WHERE account_id = ? ORDER BY symbol",
                    arguments: [accountId])
            } else {
                rows = try Row.fetchAll(db,
                    sql: "SELECT * FROM holdings ORDER BY account_id, symbol")
            }
            return try rows.map(Self.rowToHolding)
        }
    }

    static func rowToHolding(_ row: Row) throws -> Holding {
        guard
            let currencyRaw: String = row["currency"], let currency = Currency(rawValue: currencyRaw),
            let marketRaw: String = row["market"], let market = Market(rawValue: marketRaw)
        else {
            throw LedgerStoreError.decode("invalid enum in holdings row")
        }
        return Holding(
            id: row["id"],
            accountId: row["account_id"],
            symbol: row["symbol"],
            name: row["name"],
            quantity: row["quantity"],
            avgCost: row["avg_cost"],
            currency: currency,
            market: market,
            createdAt: row["created_at"],
            updatedAt: row["updated_at"],
            initQty: row["init_qty"],
            initCost: row["init_cost"]
        )
    }

    // MARK: - Stock Prices (M5d)

    public func upsertStockPrice(_ p: StockPrice) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO stock_prices
                (symbol, price, currency, change_pct, fetched_at, source)
                VALUES (?,?,?,?,?,?)
                """, arguments: [
                    p.symbol, p.price, p.currency.rawValue,
                    p.changePct, p.fetchedAt, p.source,
                ])
        }
    }

    /// 取每个 symbol 最新一条。symbols 空则返回所有。
    public func latestStockPrices(symbols: [String] = []) throws -> [StockPrice] {
        try dbQueue.read { db in
            let rows: [Row]
            if symbols.isEmpty {
                rows = try Row.fetchAll(db, sql: """
                    SELECT * FROM stock_prices s
                    WHERE s.fetched_at = (
                        SELECT MAX(fetched_at) FROM stock_prices WHERE symbol = s.symbol
                    )
                    """)
            } else {
                let placeholders = symbols.map { _ in "?" }.joined(separator: ",")
                rows = try Row.fetchAll(db, sql: """
                    SELECT * FROM stock_prices s
                    WHERE s.symbol IN (\(placeholders))
                      AND s.fetched_at = (
                          SELECT MAX(fetched_at) FROM stock_prices WHERE symbol = s.symbol
                      )
                    """, arguments: StatementArguments(symbols))
            }
            return try rows.map(Self.rowToStockPrice)
        }
    }

    static func rowToStockPrice(_ row: Row) throws -> StockPrice {
        guard let currencyRaw: String = row["currency"],
              let currency = Currency(rawValue: currencyRaw) else {
            throw LedgerStoreError.decode("invalid currency in stock_prices row")
        }
        return StockPrice(
            symbol: row["symbol"],
            price: row["price"],
            currency: currency,
            changePct: row["change_pct"],
            fetchedAt: row["fetched_at"],
            source: row["source"]
        )
    }

    // MARK: - Row mapping

    // MARK: - Offline Queue

    public struct QueueItem: Equatable, Hashable, Identifiable, Sendable {
        public let id: String
        public var rawText: String
        public var recordedAt: Int
        public var retryCount: Int
        public var lastError: String?
    }

    /// 队列里每条最多重试 5 次。超过就"毒丸"化，停出队列。
    /// M5 可以加 UI 让用户手动清理或标记这些条目。
    public static let maxQueueRetries = 5

    @discardableResult
    public func enqueue(rawText: String, recordedAt: Int) throws -> String {
        let id = UUID().uuidString
        try dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO offline_queue (id, raw_text, recorded_at, retry_count, last_error)
                VALUES (?,?,?,0,NULL)
                """, arguments: [id, rawText, recordedAt])
        }
        return id
    }

    public func pendingQueueItems() throws -> [QueueItem] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, raw_text, recorded_at, retry_count, last_error
                FROM offline_queue
                WHERE retry_count < \(Self.maxQueueRetries)
                ORDER BY recorded_at ASC
                """)
            return rows.map { row in
                QueueItem(
                    id: row["id"],
                    rawText: row["raw_text"],
                    recordedAt: row["recorded_at"],
                    retryCount: row["retry_count"],
                    lastError: row["last_error"]
                )
            }
        }
    }

    public func markFailure(id: String, error: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
                UPDATE offline_queue
                SET retry_count = retry_count + 1, last_error = ?
                WHERE id = ?
                """, arguments: [error, id])
        }
    }

    public func removeFromQueue(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM offline_queue WHERE id = ?", arguments: [id])
        }
    }

    /// 把一条已"毒丸"的 queue item 重置 retry_count = 0，下次 OfflineQueueService.drain 会再尝试。
    public func requeue(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
                UPDATE offline_queue
                SET retry_count = 0, last_error = NULL
                WHERE id = ?
                """, arguments: [id])
        }
    }

    /// 达到重试上限、不再自动重试的"毒丸"条目。留给 UI 展示 + 手动处理。
    public func poisonedQueueItems() throws -> [QueueItem] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, raw_text, recorded_at, retry_count, last_error
                FROM offline_queue
                WHERE retry_count >= \(Self.maxQueueRetries)
                ORDER BY recorded_at ASC
                """)
            return rows.map { row in
                QueueItem(
                    id: row["id"],
                    rawText: row["raw_text"],
                    recordedAt: row["recorded_at"],
                    retryCount: row["retry_count"],
                    lastError: row["last_error"]
                )
            }
        }
    }

    // MARK: - Row mapping (Account)

    static func rowToAccount(_ row: Row) throws -> Account {
        guard
            let typeRaw: String = row["type"], let type = AccountType(rawValue: typeRaw),
            let currencyRaw: String = row["currency"], let currency = Currency(rawValue: currencyRaw)
        else {
            throw LedgerStoreError.decode("invalid enum in accounts row")
        }
        return Account(
            id: row["id"],
            name: row["name"],
            type: type,
            currency: currency,
            initialBalance: row["initial_balance"],
            isArchived: (row["is_archived"] as Int) != 0,
            createdAt: row["created_at"],
            updatedAt: row["updated_at"]
        )
    }
}

public enum LedgerStoreError: Error, Equatable {
    case decode(String)
}

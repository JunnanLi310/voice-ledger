import Foundation
import LedgerKit
import struct LedgerKit.Category

/// `LedgerClient` 所需的最小接口子集，便于单测 mock。
public protocol SyncClient: Sendable {
    func listAccounts() async throws -> [Account]
    func listCategories() async throws -> [Category]
    func listEntries(since: Int, limit: Int) async throws -> [Entry]
    func listHoldings(accountId: String?) async throws -> [Holding]
    func latestStockPrices(symbols: [String]) async throws -> [StockPrice]
}

/// 让真实 LedgerClient 无参满足 SyncClient 协议。
extension LedgerClient: SyncClient {}

public final class SyncCoordinator: Sendable {
    private let store: LedgerStore
    private let client: SyncClient

    public init(store: LedgerStore, client: SyncClient) {
        self.store = store
        self.client = client
    }

    /// 全量拉取 accounts/categories；基于本地 max(createdAt) 做 entries 增量拉取。
    /// 首装时本地 max 为 0，相当于全量。
    ///
    /// accounts/categories/holdings 三路都做"upsert + 删服务端没有的"
    /// — 否则服务端重建账户或删账户后, iOS 本地会留幽灵 id, 用户点到就拿
    /// 404 (比如 /holdings/init 用老账户 id 调服务端)。entries 不删, 因为
    /// 增量 since 机制依赖 createdAt 时序, 正常流程里用户删 entry 走 /entries
    /// 的专属 DELETE 路径, 同步时不会"漏删"。
    public func syncAll(pageLimit: Int = 500) async throws {
        let remoteAccounts = try await client.listAccounts()
        let remoteAccountIds = Set(remoteAccounts.map(\.id))
        for a in remoteAccounts {
            try store.upsertAccount(a)
        }
        let localAccounts = try store.listAccounts()
        for local in localAccounts where !remoteAccountIds.contains(local.id) {
            try store.deleteAccount(id: local.id)
        }

        let remoteCategories = try await client.listCategories()
        let remoteCategoryIds = Set(remoteCategories.map(\.id))
        for c in remoteCategories {
            try store.upsertCategory(c)
        }
        let localCategories = try store.listCategories()
        for local in localCategories where !remoteCategoryIds.contains(local.id) {
            try store.deleteCategory(id: local.id)
        }

        let localMax = try Self.localMaxEntryCreatedAt(store: store)
        let remoteEntries = try await client.listEntries(since: localMax, limit: pageLimit)
        for e in remoteEntries {
            try store.upsertEntry(e)
        }

        // M5d: holdings + stock_prices
        let remoteHoldings = try await client.listHoldings(accountId: nil)
        // 本地先按 id 全删再全 upsert 有点重。简化：upsert 后清理"服务端没有但本地有"的。
        let remoteIds = Set(remoteHoldings.map(\.id))
        for h in remoteHoldings {
            try store.upsertHolding(h)
        }
        let localHoldings = try store.listHoldings()
        for local in localHoldings where !remoteIds.contains(local.id) {
            try store.deleteHolding(id: local.id)
        }

        let prices = try await client.latestStockPrices(symbols: [])
        for p in prices {
            try store.upsertStockPrice(p)
        }
    }

    /// 返回本地最新一条 entry 的 created_at；本地为空时返回 0。
    static func localMaxEntryCreatedAt(store: LedgerStore) throws -> Int {
        let all = try store.listEntries(since: 0, limit: 100_000)
        return all.map(\.createdAt).max() ?? 0
    }
}

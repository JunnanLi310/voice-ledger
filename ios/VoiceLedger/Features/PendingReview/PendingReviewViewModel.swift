import Foundation
import Observation
import LedgerKit

protocol EntryPatchClient: Sendable {
    func patchEntry(id: String, _ req: EntryPatchRequest) async throws -> Entry
    func deleteEntry(id: String) async throws
}

protocol TradeConfirmClient: Sendable {
    func buyHolding(_ req: TradeRequest) async throws -> TradeResult
    func sellHolding(_ req: TradeRequest) async throws -> TradeResult
}

extension LedgerClient: EntryPatchClient, TradeConfirmClient {}

/// 解析 trade_pending 占位 entry 的 llm_meta — 审批页展示交易摘要 + 调真实 buy/sell。
struct PendingTradeInfo: Equatable {
    let action: String   // "buy" | "sell"
    let symbol: String
    let quantity: Double
    let price: Double
    let currency: String
    let market: String
    /// 业务校验失败(超卖/账户不存在)时服务端写入的原因提示;纯"缺账户"场景为 nil。
    let errorHint: String?

    init?(llmMeta: String?) {
        guard let s = llmMeta,
              let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pt = obj["pending_trade"] as? [String: Any],
              let action = pt["action"] as? String,
              let symbol = pt["symbol"] as? String,
              let qty = pt["quantity"] as? Double,
              let price = pt["price"] as? Double
        else { return nil }
        self.action = action
        self.symbol = symbol
        self.quantity = qty
        self.price = price
        self.currency = (pt["currency"] as? String) ?? "CNY"
        self.market = (pt["market"] as? String) ?? "cn"
        self.errorHint = pt["error_hint"] as? String
    }

    var verb: String { action == "buy" ? "买入" : "卖出" }
    var total: Double { quantity * price }
}

@Observable
@MainActor
final class PendingReviewViewModel {
    var entries: [Entry] = []
    var lastError: String?

    private let env: AppEnvironment
    private let clientOverride: EntryPatchClient?

    init(env: AppEnvironment, client: EntryPatchClient? = nil) {
        self.env = env
        self.clientOverride = client
    }

    private var client: EntryPatchClient? { clientOverride ?? env.client }

    func reload() {
        do {
            let all = try env.store.listEntries(since: 0, limit: 100_000)
            entries = all.filter { $0.status == .pendingReview }
                         .sorted(by: { $0.createdAt > $1.createdAt })
        } catch {
            lastError = "读取本地失败：\(error)"
        }
    }

    @discardableResult
    func patch(
        id: String,
        amount: Double? = nil,
        categoryId: String? = nil,
        merchant: String? = nil,
        status: EntryStatus? = nil
    ) async -> Bool {
        lastError = nil
        guard let client else {
            lastError = "未连接后端，请先在设置里配置"
            return false
        }
        do {
            let updated = try await client.patchEntry(id: id, EntryPatchRequest(
                amount: amount, categoryId: categoryId, merchant: merchant, status: status
            ))
            try env.store.upsertEntry(updated)
            reload()
            env.bumpDataVersion()
            return true
        } catch {
            lastError = "保存失败：\(error)"
            return false
        }
    }

    @discardableResult
    func deleteEntry(id: String) async -> Bool {
        lastError = nil
        guard let client else {
            lastError = "未连接后端，无法删除"
            return false
        }
        do {
            try await client.deleteEntry(id: id)
        } catch LedgerClientError.notFound {
            // 服务端已经没了 → 幽灵副本,只删本地
        } catch {
            lastError = "删除失败：\(error)"
            return false
        }
        try? env.store.deleteEntry(id: id)
        reload()
        env.bumpDataVersion()
        return true
    }

    /// 用户在审批页选了付钱账户后,把 trade_pending 占位 entry 转成真实 buy/sell,完了删占位。
    /// holding 挂到 holdingAccountId (metal/investment),钱挂到 cashAccountId (支付宝/银行)。
    @discardableResult
    func confirmTrade(entry: Entry, cashAccountId: String) async -> Bool {
        lastError = nil
        guard let client = (env.client as TradeConfirmClient?) else {
            lastError = "未连接后端"
            return false
        }
        guard let info = PendingTradeInfo(llmMeta: entry.llmMeta) else {
            lastError = "解析 trade 信息失败,请删除这条手动重新录入"
            return false
        }
        // 找 holding 应该挂的账户:已有同 symbol 的 → 那个;否则 metal(if AU9999) → investment → fallback
        let holdingAccountId = resolveHoldingAccount(symbol: info.symbol)
        guard let holdingAcct = holdingAccountId else {
            lastError = "找不到合适的持仓账户(请先建一个 metal 或 investment 账户)"
            return false
        }
        let currency = Currency(rawValue: info.currency) ?? .cny
        let market = Market(rawValue: info.market) ?? .cn
        let req = TradeRequest(
            accountId: holdingAcct,           // 持仓归属
            cashAccountId: cashAccountId,     // 付/收钱账户
            symbol: info.symbol,
            quantity: info.quantity, price: info.price,
            currency: currency, market: market,
            occurredAt: entry.occurredAt
        )
        do {
            let result: TradeResult
            if info.action == "buy" {
                result = try await client.buyHolding(req)
            } else {
                result = try await client.sellHolding(req)
            }
            // 写入本地: holding + 真实 entry
            if let h = result.holding { try? env.store.upsertHolding(h) }
            try? env.store.upsertEntry(result.entry)
            // 删 pending 占位 entry
            try? await deletePendingPlaceholder(id: entry.id)
            reload()
            env.bumpDataVersion()
            return true
        } catch {
            lastError = "执行交易失败：\(error)"
            return false
        }
    }

    private func deletePendingPlaceholder(id: String) async throws {
        guard let client else { return }
        do {
            try await client.deleteEntry(id: id)
        } catch LedgerClientError.notFound {
            // 已经没了
        }
        try? env.store.deleteEntry(id: id)
    }

    /// 找 holding 应该挂的账户:同 symbol 已有 → 那个;否则 metal/investment fallback。
    private func resolveHoldingAccount(symbol: String) -> String? {
        let holdings = (try? env.store.listHoldings()) ?? []
        if let existing = holdings.first(where: { $0.symbol == symbol }) {
            return existing.accountId
        }
        let accounts = (try? env.store.listAccounts()) ?? []
        let isGold = symbol == "AU9999" || symbol.contains("金")
        if isGold, let metal = accounts.first(where: { !$0.isArchived && $0.type == .metal }) {
            return metal.id
        }
        if let inv = accounts.first(where: { !$0.isArchived && $0.type == .investment }) {
            return inv.id
        }
        return nil
    }
}

import Foundation
import Observation
import LedgerKit

public protocol AccountsClient: Sendable {
    func createAccount(_ req: AccountCreateRequest) async throws -> Account
    func deleteAccount(id: String) async throws
}

extension LedgerClient: AccountsClient {}

@Observable
@MainActor
final class AccountsViewModel {
    var accounts: [Account] = []
    /// M5a：balance 缓存到 @Observable 字典，消除"动态 DB 查询 SwiftUI 不跟踪"的 bug。
    /// reload() 时一次性算好；各 Tab 通过 env.dataVersion 驱动 reload。
    var balances: [String: Double] = [:]
    var lastError: String?

    private let env: AppEnvironment
    private let clientOverride: AccountsClient?

    init(env: AppEnvironment, client: AccountsClient? = nil) {
        self.env = env
        self.clientOverride = client
    }

    private var client: AccountsClient? {
        clientOverride ?? env.client
    }

    func reload() {
        do {
            let accs = try env.store.listAccounts()
            // 一次性拉所有 holdings 和最新价,按 symbol 查
            let allHoldings = (try? env.store.listHoldings()) ?? []
            let priceBySymbol = Self.priceMap(store: env.store)

            var b: [String: Double] = [:]
            for a in accs {
                let marketValue = Self.holdingsMarketValue(
                    for: a,
                    holdings: allHoldings.filter { $0.accountId == a.id },
                    priceBySymbol: priceBySymbol
                )
                // metal 账户纯粹是持仓容器:价值 = 克数 × 最新金价, 不参与任何现金流。
                // 服务端硬约束 initial_balance=0 + buy/sell 的 cash_account_id != account_id,
                // 理论上 balance() 也是 0,但这里显式跳过保险。
                if a.type == .metal {
                    b[a.id] = marketValue
                } else {
                    let cash = (try? env.store.balance(accountId: a.id)) ?? 0
                    b[a.id] = cash + marketValue
                }
            }
            accounts = accs
            balances = b
        } catch {
            lastError = "读取本地账户失败: \(error)"
        }
    }

    /// 计算某账户的持仓市值（折算到账户币种）。没有最新价的持仓退化为 avg_cost * quantity。
    static func holdingsMarketValue(
        for account: Account,
        holdings: [Holding],
        priceBySymbol: [String: StockPrice]
    ) -> Double {
        var sum = 0.0
        for h in holdings {
            let unitPrice: Double
            if let sp = priceBySymbol[h.symbol] {
                unitPrice = sp.price
            } else {
                unitPrice = h.avgCost
            }
            var value = h.quantity * unitPrice
            // 币种折算到账户币种（H.currency → account.currency）
            // 简化：如果持仓币种和账户币种一致,直接用；否则暂时按 1:1（FX 后续接入账户级汇率）
            // M5d MVP：只把 marketValue 当成账户币种值。未来可加 FX。
            if h.currency != account.currency {
                // 先简单直连——用户当前场景 IBKR USD 账户主要持 USD 股票
                // 跨币种持仓留给下一版本
                value = h.quantity * unitPrice
            }
            sum += value
        }
        return sum
    }

    private static func priceMap(store: LedgerStore) -> [String: StockPrice] {
        let prices = (try? store.latestStockPrices()) ?? []
        return Dictionary(uniqueKeysWithValues: prices.map { ($0.symbol, $0) })
    }

    func balance(for accountId: String) -> Double {
        balances[accountId] ?? 0
    }

    /// 账户余额折算到 CNY 的合计（给 AccountsView hero 用）。
    /// 复用 HomeViewModel 的策略：非 CNY 账户的汇率 = 该账户最近一条 fx_rate_to_base 非空的 entry 的 rate。
    /// 没有历史汇率的账户从总资产里跳过（不假设 1:1）。
    func totalAssetsCNY() -> Double {
        let rateByAccount = (try? Self.latestFXRateByAccount(store: env.store)) ?? [:]
        var sum = 0.0
        for a in accounts where !a.isArchived {
            let value = balance(for: a.id)
            if a.currency == .cny {
                sum += value
            } else if let r = rateByAccount[a.id] {
                sum += value * r
            }
        }
        return sum
    }

    /// 扫一遍 entries，按账户聚合出该账户最新一条 fx_rate_to_base 非空的 rate。
    /// 和 HomeViewModel.allEntriesLatestFXRatesByAccount 行为一致，简化复制以避免跨模块耦合。
    private static func latestFXRateByAccount(store: LedgerStore) throws -> [String: Double] {
        let entries = try store.listEntries(since: 0, limit: 100_000)
        var byAccount: [String: (ts: Int, rate: Double)] = [:]
        for e in entries {
            guard let r = e.fxRateToBase else { continue }
            if let cur = byAccount[e.accountId], cur.ts >= e.occurredAt { continue }
            byAccount[e.accountId] = (e.occurredAt, r)
        }
        return byAccount.mapValues { $0.rate }
    }

    /// 查询一个账户有多少条相关 entries（作为 account_id 或 counter_account_id）。
    /// 用于删除确认对话框显示"将一并删除 N 条记录"。
    func referencingEntryCount(for accountId: String) -> Int {
        (try? env.store.entriesReferencingAccount(id: accountId)) ?? 0
    }

    /// 级联删账户：服务端先级联删（事务），本地再级联删，最后 bump dataVersion 让 UI 刷新。
    @discardableResult
    func deleteAccount(id: String) async -> Bool {
        lastError = nil
        guard let client else {
            lastError = "未连接后端，无法删除"
            return false
        }
        do {
            try await client.deleteAccount(id: id)
            try env.store.deleteAccount(id: id)  // 本地也级联
            reload()
            env.bumpDataVersion()
            return true
        } catch {
            lastError = "删除失败：\(error)"
            return false
        }
    }

    @discardableResult
    func create(name: String, type: AccountType, currency: Currency, initialBalance: Double) async -> Bool {
        lastError = nil
        guard let client else {
            lastError = "未连接后端，请先在设置里配置"
            return false
        }
        do {
            let created = try await client.createAccount(
                AccountCreateRequest(name: name, type: type, currency: currency,
                                     initialBalance: initialBalance)
            )
            try env.store.upsertAccount(created)
            reload()
            env.bumpDataVersion()
            return true
        } catch {
            lastError = "创建失败: \(error)"
            return false
        }
    }
}

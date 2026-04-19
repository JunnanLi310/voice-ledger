import Foundation
import Observation
import LedgerKit

/// M6 R2: HomeView 重构用——每个账户一个摘要卡
struct HomeAccountSummary: Identifiable, Hashable {
    let account: Account
    let balance: Double        // 账户币种原币（cash + 持仓市值）
    let balanceCNY: Double     // 折算到 CNY
    /// M8: 该账户所有持仓的未实现盈亏（账户币种,绝对额）。无持仓时 0。
    let unrealizedPnL: Double
    /// M8: 加权未实现盈亏百分比 = totalPnL / totalCost。无持仓 / cost=0 时 nil。
    let unrealizedPnLPct: Double?
    var id: String { account.id }
    var isInvestment: Bool { account.type == .investment }
    /// 投资 + 贵金属 都算"持仓型账户",卡片上要显示 PnL。
    var isHoldingAccount: Bool { account.type == .investment || account.type == .metal }
}

@Observable
@MainActor
final class HomeViewModel {
    var totalAssetsCNY: Double = 0
    var recentEntries: [Entry] = []
    var pendingReviewCount: Int = 0
    var lastError: String?

    // M6 R2 扩展
    var accountSummaries: [HomeAccountSummary] = []
    var todayDeltaCNY: Double = 0          // 今日现金流净变化（收入 - 支出，折算 CNY）
    var sevenDayAssetTrend: [Double] = []   // 最近 7 日总资产近似（cash-flow 回溯；实时价格变动未计入）
    /// 日期 → 当天 entries（按 occurred_at 分组）。UI 按 key 降序渲染 date chip + rows。
    var entriesByDay: [(dayStart: Int, entries: [Entry])] = []

    private let env: AppEnvironment

    init(env: AppEnvironment) {
        self.env = env
    }

    /// 服务端 DELETE 精确反扣 holding 数量 + 重算 avg_cost (详见 routes/entries.py);
    /// 仅 holding 关联的 entry 需要拉最新 holdings 覆盖本地,纯现金流删除省一次网络。
    @discardableResult
    func deleteEntry(id: String) async -> Bool {
        lastError = nil
        guard let client = env.client else {
            lastError = "未连接后端，无法删除"
            return false
        }
        let touchesHolding = recentEntries.first { $0.id == id }?.holdingRefId != nil
        do {
            try await client.deleteEntry(id: id)
        } catch LedgerClientError.notFound {
            // 服务端已经没这条 (可能在另一台设备/curl/PendingReview 已删) → 当成成功处理,
            // 把 iOS 本地的"幽灵副本"清掉。否则用户卡在永远删不掉的状态。
        } catch {
            lastError = "删除失败：\(error)"
            return false
        }
        try? env.store.deleteEntry(id: id)
        if touchesHolding {
            await env.resyncHoldings()
        }
        reload()
        env.bumpDataVersion()
        return true
    }

    func reload() {
        do {
            let accounts = try env.store.listAccounts()

            // 非 CNY 账户按"账户最近一次已确认的 fx_rate"折算。
            let rateByAccount = try allEntriesLatestFXRatesByAccount()

            // M5d: 一次性拉 holdings 和 stock_prices 供余额计算复用
            let allHoldings = (try? env.store.listHoldings()) ?? []
            let priceBySymbol: [String: StockPrice] = Dictionary(
                uniqueKeysWithValues: ((try? env.store.latestStockPrices()) ?? []).map { ($0.symbol, $0) }
            )

            var sum = 0.0
            var summaries: [HomeAccountSummary] = []
            for a in accounts {
                guard !a.isArchived else { continue }
                // M5d: 该账户的持仓市值
                let acctHoldings = allHoldings.filter { $0.accountId == a.id }
                let marketValue = AccountsViewModel.holdingsMarketValue(
                    for: a,
                    holdings: acctHoldings,
                    priceBySymbol: priceBySymbol
                )
                // metal 账户纯粹是持仓容器:不加 cash,只展示克数 × 金价。
                let accountValue: Double
                if a.type == .metal {
                    accountValue = marketValue
                } else {
                    let cash = (try? env.store.balance(accountId: a.id)) ?? 0
                    accountValue = cash + marketValue
                }
                // M8: 持仓未实现盈亏 + 百分比
                let pnl = acctHoldings.reduce(0.0) { acc, h in
                    let cur = priceBySymbol[h.symbol]?.price ?? h.avgCost
                    return acc + (cur - h.avgCost) * h.quantity
                }
                let totalCost = acctHoldings.reduce(0.0) { $0 + $1.avgCost * $1.quantity }
                let pnlPct: Double? = totalCost > 0 ? pnl / totalCost * 100 : nil
                // 和 M4b 行为一致：非 CNY 账户若没有汇率，从总资产里跳过（不猜 1:1）。
                // 但 summary 仍然展示该账户（以账户原币显示余额；balanceCNY 留 0 表示未折算）。
                let cnyValue: Double?
                if a.currency == .cny {
                    cnyValue = accountValue
                } else if let rate = rateByAccount[a.id] {
                    cnyValue = accountValue * rate
                } else {
                    cnyValue = nil
                }
                if let v = cnyValue { sum += v }
                summaries.append(HomeAccountSummary(
                    account: a, balance: accountValue, balanceCNY: cnyValue ?? 0,
                    unrealizedPnL: pnl, unrealizedPnLPct: pnlPct
                ))
            }
            totalAssetsCNY = sum
            accountSummaries = summaries.sorted { $0.balanceCNY > $1.balanceCNY }

            recentEntries = try env.store.listRecentEntries(limit: 30)
            entriesByDay = Self.groupByDay(entries: recentEntries)
            pendingReviewCount = try env.store.pendingReviewCount()

            // M6 R2: 今日现金流净变化（expense 负 / income 正 / transfer 忽略）+ 7 日趋势
            (todayDeltaCNY, sevenDayAssetTrend) = Self.computeTodayDeltaAnd7DayTrend(
                totalNowCNY: sum,
                entries: try env.store.listEntries(since: 0, limit: 100_000),
                rateByAccount: rateByAccount,
                now: Date()
            )
        } catch {
            lastError = "读取本地失败: \(error)"
        }
    }

    // MARK: - M6 R2 helpers

    /// 把 entries 按"本地日零点"epoch 聚合；返回按日降序的分组。
    static func groupByDay(entries: [Entry]) -> [(dayStart: Int, entries: [Entry])] {
        var buckets: [Int: [Entry]] = [:]
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        for e in entries {
            let d = Date(timeIntervalSince1970: TimeInterval(e.occurredAt))
            let start = cal.startOfDay(for: d)
            let key = Int(start.timeIntervalSince1970)
            buckets[key, default: []].append(e)
        }
        return buckets
            .sorted { $0.key > $1.key }
            .map { ($0.key, $0.value) }
    }

    /// 计算今日现金流 Δ 和 7 日资产近似曲线（cash-flow 回溯）。
    /// 注：回溯只考虑 entries 影响，不考虑持仓价格波动。够用于"今日是涨是跌"+ 7 日走势视觉。
    static func computeTodayDeltaAnd7DayTrend(
        totalNowCNY: Double,
        entries: [Entry],
        rateByAccount: [String: Double],
        now: Date
    ) -> (Double, [Double]) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let todayStart = cal.startOfDay(for: now)

        // 把每条 entry 折算成 CNY signedAmount
        func signedCNY(_ e: Entry) -> Double {
            let signed: Double = {
                switch e.type {
                case .expense:  return -e.amount
                case .income:   return e.amount
                case .transfer: return 0     // transfer 对总资产不产生净变化
                }
            }()
            if e.currency == .cny { return signed }
            if let fx = e.fxRateToBase { return signed * fx }
            if let rate = rateByAccount[e.accountId] { return signed * rate }
            return signed
        }

        let todayDelta = entries
            .filter { TimeInterval($0.occurredAt) >= todayStart.timeIntervalSince1970 }
            .reduce(0.0) { $0 + signedCNY($1) }

        // 7 日趋势：T-6 … T 共 7 个数据点。当前点 = totalNowCNY；往前每日 - 那天的 netFlow 得到前一天收盘。
        var points: [Double] = []
        var running = totalNowCNY
        for i in 0..<7 {
            // 0 代表今天，逐日回推
            let dayStart = cal.date(byAdding: .day, value: -i, to: todayStart)!
            let dayEnd   = cal.date(byAdding: .day, value: 1, to: dayStart)!
            let netFlow = entries
                .filter {
                    let ts = TimeInterval($0.occurredAt)
                    return ts >= dayStart.timeIntervalSince1970 && ts < dayEnd.timeIntervalSince1970
                }
                .reduce(0.0) { $0 + signedCNY($1) }
            points.append(running)
            running -= netFlow   // 减去当日 flow 得到当日开始时的资产（=前一日收盘）
        }
        return (todayDelta, points.reversed())   // 老→新
    }

    /// 扫一次全表，按账户聚合出该账户最新一条 fx_rate_to_base 非空的 entry 的 rate。
    private func allEntriesLatestFXRatesByAccount() throws -> [String: Double] {
        // 对性能敏感时可以换成专门 SQL；M4b 规模（< 几千条）直接 Swift 聚合最简单。
        let all = try env.store.listEntries(since: 0, limit: 100_000)
            .filter { $0.fxRateToBase != nil }

        var out: [String: Double] = [:]
        var bestCreatedAt: [String: Int] = [:]
        for e in all {
            guard let rate = e.fxRateToBase else { continue }
            // 主账户 + 对端账户都记
            for acc in [e.accountId, e.counterAccountId].compactMap({ $0 }) {
                if bestCreatedAt[acc, default: Int.min] < e.createdAt {
                    bestCreatedAt[acc] = e.createdAt
                    out[acc] = rate
                }
            }
        }
        return out
    }
}

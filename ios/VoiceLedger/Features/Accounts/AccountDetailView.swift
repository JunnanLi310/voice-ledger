import SwiftUI
import LedgerKit
import struct LedgerKit.Category

/// M5d 首版 · M6 R3 重构：深色 Liquid Glass。投资账户显示持仓 + sparkline + 关联现金流。
struct AccountDetailView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let account: Account

    @State private var holdings: [Holding] = []
    @State private var priceBySymbol: [String: StockPrice] = [:]
    @State private var recentEntries: [Entry] = []
    @State private var lastMessage: String?
    @State private var pendingDeleteHolding: Holding?
    @State private var showingGoldSheet = false
    @State private var showingAdjustSheet = false

    var body: some View {
        ZStack {
            Color.ledgerBase.ignoresSafeArea()
            AmbientGlow(center: UnitPoint(x: 0.1, y: 0.05))

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    hero
                    if account.type == .investment || account.type == .metal {
                        holdingsSection
                    }
                    entriesSection
                    Color.clear.frame(height: 24)
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
            }
            .refreshable {
                if account.type == .investment || account.type == .metal {
                    await refreshPrices()
                }
                reload()
            }
        }
        .preferredColorScheme(.dark)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(account.name)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                    Text("\(account.currency.rawValue) · \(accountTypeLabel)")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.ledgerTextSecondary)
                        .textCase(.uppercase)
                        .tracking(0.6)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                if account.type != .metal {
                    Menu {
                        Button {
                            showingAdjustSheet = true
                        } label: {
                            Label("调整余额", systemImage: "slider.horizontal.3")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 15, weight: .semibold))
                    }
                }
            }
        }
        .task(id: env.dataVersion) { reload() }
        .alert(
            "删除这条持仓?",
            isPresented: Binding(
                get: { pendingDeleteHolding != nil },
                set: { if !$0 { pendingDeleteHolding = nil } }
            ),
            presenting: pendingDeleteHolding
        ) { h in
            Button("取消", role: .cancel) { pendingDeleteHolding = nil }
            Button("删除", role: .destructive) {
                let id = h.id
                pendingDeleteHolding = nil
                Task { await deleteHolding(id: id) }
            }
        } message: { h in
            Text("\(h.displayName) · \(Self.qtyText(h.quantity)) \(h.quantityUnit),此操作不影响已生成的现金流记录。")
        }
        .sheet(isPresented: $showingGoldSheet) {
            GoldTradeSheet(
                account: account,
                existingHolding: holdings.first(where: { $0.symbol == Holding.goldSymbol })
            ) {
                Task { await refreshPrices(); reload() }
            }
            .environment(env)
        }
        .sheet(isPresented: $showingAdjustSheet) {
            AdjustBalanceSheet(account: account) { updatedAccount, newEntry in
                try? env.store.upsertAccount(updatedAccount)
                if let e = newEntry {
                    try? env.store.upsertEntry(e)
                }
                env.bumpDataVersion()
                reload()
            }
            .environment(env)
        }
    }

    // MARK: - Hero

    private var hero: some View {
        Group {
            if account.type == .investment {
                investmentHero
            } else {
                legacyHero
            }
        }
    }

    /// 投资账户 hero: serif 总资产大金额 + 3 cell 横排 (持仓市值 / 可用 / 持仓总盈亏)。
    private var investmentHero: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("总资产 · \(account.currency.rawValue)")
                .font(.ledgerLabel)
                .foregroundStyle(Color.ledgerTextSecondary)
                .textCase(.uppercase)
                .tracking(0.7)

            Text(MoneyFormatter.format(totalValue, currency: account.currency))
                .font(.ledgerHeroMono)
                .foregroundStyle(.white)
                .monospacedDigit()
                .minimumScaleFactor(0.7)
                .lineLimit(1)

            // 无持仓 + 无现金时隐藏 stat strip (保持干净的空态)
            if !(holdings.isEmpty && cashBalance == 0) {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 1)
                    .padding(.vertical, 12)

                HStack(alignment: .top, spacing: 12) {
                    StatCell(
                        label: "持仓市值",
                        value: MoneyFormatter.format(holdingsValue, currency: account.currency)
                    )
                    StatCell(
                        label: "可用",
                        value: MoneyFormatter.format(cashBalance, currency: account.currency)
                    )
                    pnlStatCell
                }
            }

            if let msg = lastMessage {
                Text(msg).font(.ledgerLabel).foregroundStyle(Color.ledgerTextTertiary)
            }
        }
    }

    /// 持仓总盈亏 cell: 无持仓显示 "—" 灰色; 有持仓按浮盈/浮亏颜色 + 百分比。
    private var pnlStatCell: StatCell {
        if holdings.isEmpty {
            return StatCell(
                label: "持仓总盈亏",
                value: "—",
                valueColor: Color.ledgerTextTertiary
            )
        }
        let pnl = totalUnrealizedPnL
        let pnlColor: Color = pnl > 0 ? .ledgerUp : (pnl < 0 ? .ledgerDown : .ledgerTextTertiary)

        let valueStr: String = pnl > 0
            ? "+" + MoneyFormatter.format(pnl, currency: account.currency)
            : MoneyFormatter.format(pnl, currency: account.currency)

        let pctStr: String?
        if let pct = totalUnrealizedPnLPct {
            if pct > 0 {
                pctStr = "+\(String(format: "%.2f", pct))%"
            } else if pct < 0 {
                pctStr = "−\(String(format: "%.2f", abs(pct)))%"
            } else {
                pctStr = "0.00%"
            }
        } else {
            pctStr = nil
        }

        return StatCell(
            label: "持仓总盈亏",
            value: valueStr,
            valueColor: pnlColor,
            pctText: pctStr
        )
    }

    /// 非投资账户的 hero (cash/credit/bank/payment/metal), 保持 M6 R3 原貌。
    private var legacyHero: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(account.type == .metal ? "市值" : "余额") · \(account.currency.rawValue)")
                .font(.ledgerLabel)
                .foregroundStyle(Color.ledgerTextSecondary)
                .textCase(.uppercase)
                .tracking(0.7)

            Text(MoneyFormatter.format(totalValue, currency: account.currency))
                .font(.ledgerHeroMono)
                .foregroundStyle(.white)
                .monospacedDigit()
                .minimumScaleFactor(0.7)
                .lineLimit(1)

            if account.type == .metal, holdings.count > 0 {
                HStack(spacing: 8) {
                    let pnl = totalUnrealizedPnL
                    let pnlColor: Color = pnl > 0 ? .ledgerUp : (pnl < 0 ? .ledgerDown : .ledgerTextTertiary)
                    let sign = pnl >= 0 ? "+" : ""
                    HStack(spacing: 4) {
                        Image(systemName: pnl > 0 ? "arrowtriangle.up.fill" : (pnl < 0 ? "arrowtriangle.down.fill" : "minus"))
                            .font(.system(size: 9, weight: .bold))
                        Text("\(sign)\(MoneyFormatter.format(abs(pnl), currency: account.currency))")
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        if let pct = totalUnrealizedPnLPct {
                            Text("· \(sign)\(String(format: "%.2f", pct))%")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        }
                    }
                    .foregroundStyle(pnlColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(pnlColor.opacity(0.15)))

                    Text("\(holdings.count) 只持仓")
                        .font(.ledgerLabel)
                        .foregroundStyle(Color.ledgerTextTertiary)
                }
            }

            if account.type == .metal {
                // M8 ⑦ revised: 黄金账户独立 type=metal,只显示黄金买卖入口
                Button {
                    showingGoldSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "circle.hexagongrid.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text("买入 / 卖出黄金 (AU99.99)")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        Capsule()
                            .fill(LinearGradient(
                                colors: [Color(red: 1.0, green: 0.85, blue: 0.35),
                                         Color(red: 0.85, green: 0.65, blue: 0.20)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ))
                    )
                }
                .padding(.top, 4)
                .disabled(env.client == nil)
            }

            if let msg = lastMessage {
                Text(msg).font(.ledgerLabel).foregroundStyle(Color.ledgerTextTertiary)
            }
        }
    }

    // MARK: - Holdings section

    private var holdingsSection: some View {
        let isMetal = account.type == .metal
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(isMetal ? "黄金" : "持仓").font(.ledgerBody).foregroundStyle(.white)
                Spacer()
                Text(isMetal && !holdings.isEmpty
                     ? "\(Self.qtyText(holdings.reduce(0) { $0 + $1.quantity })) 克"
                     : "\(holdings.count) 只")
                    .font(.ledgerLabel)
                    .foregroundStyle(Color.ledgerTextTertiary)
            }

            if holdings.isEmpty {
                EmptyStateView(
                    symbol: isMetal ? "circle.hexagongrid.fill" : "chart.line.uptrend.xyaxis",
                    title: isMetal ? "还没有黄金持仓" : "还没有持仓",
                    message: isMetal
                        ? "点上方金色按钮买入第一笔黄金（AU99.99 现货,单位克）。"
                        : "语音说 \"AAPL 买 5 股 192 块\"，或手动买入。"
                )
                .frame(height: 260)
            } else {
                VStack(spacing: 8) {
                    ForEach(holdings) { h in
                        HoldingRow(
                            holding: h,
                            price: priceBySymbol[h.symbol],
                            accountCurrency: account.currency,
                            onLongPressDelete: { pendingDeleteHolding = h }
                        )
                    }
                }
            }
        }
    }

    // MARK: - Cash flow section (关联 entries)

    private var entriesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("现金流").font(.ledgerBody).foregroundStyle(.white)
                Spacer()
                Text(recentEntries.isEmpty ? "暂无" : "近 \(recentEntries.count) 笔")
                    .font(.ledgerLabel).foregroundStyle(Color.ledgerTextTertiary)
            }

            if recentEntries.isEmpty {
                Text("这个账户还没有任何现金流。")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.ledgerTextSecondary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 0) {
                    ForEach(recentEntries) { e in
                        AccountEntryRow(entry: e, account: account)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: .ledgerCardLarge, style: .continuous)
                        .fill(Color.ledgerElevated)
                        .overlay(
                            RoundedRectangle(cornerRadius: .ledgerCardLarge, style: .continuous)
                                .stroke(Color.ledgerHairline, lineWidth: 0.5)
                        )
                )
            }
        }
    }

    // MARK: - Data

    private func reload() {
        holdings = (try? env.store.listHoldings(accountId: account.id)) ?? []
        let prices = (try? env.store.latestStockPrices(symbols: holdings.map(\.symbol))) ?? []
        priceBySymbol = Dictionary(uniqueKeysWithValues: prices.map { ($0.symbol, $0) })
        let all = (try? env.store.listEntries(since: 0, limit: 100_000)) ?? []
        recentEntries = all
            .filter { $0.accountId == account.id || $0.counterAccountId == account.id }
            .sorted { $0.occurredAt > $1.occurredAt }
            .prefix(15)
            .map { $0 }
    }

    private func deleteHolding(id: String) async {
        guard let client = env.client else { return }
        do {
            try await client.deleteHolding(id: id)
            try env.store.deleteHolding(id: id)
            env.bumpDataVersion()
        } catch {
            lastMessage = "删除持仓失败：\(error)"
        }
    }

    private func refreshPrices() async {
        guard let client = env.client else { return }
        do {
            let updated = try await client.refreshStockPrices()
            let latest = try await client.latestStockPrices(symbols: holdings.map(\.symbol))
            for p in latest { try? env.store.upsertStockPrice(p) }
            env.bumpDataVersion()
            lastMessage = updated > 0 ? "已更新 \(updated) 只" : "股价未变（可能非交易时段）"
        } catch {
            lastMessage = "刷新失败：\(error)"
        }
    }

    // MARK: - Computed

    private var cashBalance: Double {
        (try? env.store.balance(accountId: account.id)) ?? 0
    }

    private var holdingsValue: Double {
        AccountsViewModel.holdingsMarketValue(
            for: account, holdings: holdings, priceBySymbol: priceBySymbol
        )
    }

    private var totalValue: Double {
        // metal 账户纯持仓容器, 不带 CNY 现金流。即使本地副本历史残留 initial_balance,
        // 这里也忽略 — 和 HomeViewModel / AccountsViewModel 的 metal 分支保持一致。
        if account.type == .metal { return holdingsValue }
        return cashBalance + holdingsValue
    }

    private var totalUnrealizedPnL: Double {
        holdings.reduce(0) { acc, h in
            let cur = priceBySymbol[h.symbol]?.price ?? h.avgCost
            return acc + (cur - h.avgCost) * h.quantity
        }
    }

    /// 总持仓加权未实现盈亏百分比 = totalPnL / totalCost。无持仓时 nil。
    private var totalUnrealizedPnLPct: Double? {
        let totalCost = holdings.reduce(0.0) { $0 + $1.avgCost * $1.quantity }
        guard totalCost > 0 else { return nil }
        return totalUnrealizedPnL / totalCost * 100
    }

    private var accountTypeLabel: String {
        switch account.type {
        case .cash: return "现金"
        case .bank: return "银行"
        case .payment: return "第三方"
        case .credit: return "信用卡"
        case .investment: return "投资"
        case .metal: return "贵金属"
        }
    }

    private static func qtyText(_ q: Double) -> String {
        if q.rounded() == q { return "\(Int(q))" }
        return String(format: "%.4f", q)
    }
}

// MARK: - HoldingRow

private struct HoldingRow: View {
    let holding: Holding
    let price: StockPrice?
    let accountCurrency: Currency
    let onLongPressDelete: () -> Void

    var body: some View {
        let current = price?.price ?? holding.avgCost
        let changePct = price?.changePct ?? 0
        let pnl = (current - holding.avgCost) * holding.quantity
        let pnlPct: Double = holding.avgCost > 0 ? (current / holding.avgCost - 1) * 100 : 0
        let pnlColor: Color = pnl > 0 ? .ledgerUp : (pnl < 0 ? .ledgerDown : .ledgerTextTertiary)
        let changeColor: Color = changePct > 0 ? .ledgerUp : (changePct < 0 ? .ledgerDown : .ledgerTextTertiary)

        SwipeToDeleteRow(onDelete: onLongPressDelete, cornerRadius: .ledgerCard) {
            HStack(spacing: 12) {
                // 左：名字 + 代码 + 数量 + 总盈亏
                VStack(alignment: .leading, spacing: 2) {
                    Text(holding.displayName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let name = holding.name, name != holding.symbol {
                        Text(holding.symbol)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.ledgerTextTertiary)
                    }
                    Text("\(qtyText) \(holding.quantityUnit)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.ledgerTextSecondary)
                    Text(pnlSummary(pnl: pnl))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(pnlColor)
                    Text(pctText(pnlPct))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(pnlColor)
                }
                .frame(width: 90, alignment: .leading)

                // 中：mini sparkline（avgCost→current 2 点做方向指示）
                Sparkline(
                    values: [holding.avgCost, current],
                    useTrendColor: true,
                    showArea: true,
                    showEndDot: true
                )
                .frame(height: 34)

                // 右：当前价 + 日涨跌幅
                VStack(alignment: .trailing, spacing: 2) {
                    Text(MoneyFormatter.format(current, currency: holding.currency))
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                    if price?.changePct != nil {
                        Text(changeText(changePct))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(changeColor)
                    }
                }
                .frame(width: 80, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: .ledgerCard, style: .continuous)
                    .fill(Color.ledgerElevated)
                    .overlay(
                        RoundedRectangle(cornerRadius: .ledgerCard, style: .continuous)
                            .stroke(Color.ledgerHairline, lineWidth: 0.5)
                    )
            )
        }
    }

    private var qtyText: String {
        if holding.quantity.rounded() == holding.quantity { return "\(Int(holding.quantity))" }
        return String(format: "%.4f", holding.quantity)
    }

    private func changeText(_ pct: Double) -> String {
        let sign = pct >= 0 ? "+" : ""
        return "\(sign)\(String(format: "%.2f", pct))%"
    }

    private func pctText(_ pct: Double) -> String {
        let sign = pct >= 0 ? "+" : "−"
        return "\(sign)\(String(format: "%.2f", abs(pct)))%"
    }

    private func pnlSummary(pnl: Double) -> String {
        // 带 sign + 千分位 + 2 位小数 + 货币符号后缀：+1,234.56 $ / −1,234.56 $
        let sign = pnl >= 0 ? "+" : "−"
        let fmt = NumberFormatter()
        fmt.numberStyle = .decimal
        fmt.minimumFractionDigits = 2
        fmt.maximumFractionDigits = 2
        let s = fmt.string(from: NSNumber(value: abs(pnl))) ?? String(format: "%.2f", abs(pnl))
        return "\(sign)\(s) \(currencySymbol(holding.currency))"
    }

    private func currencySymbol(_ c: Currency) -> String {
        switch c {
        case .cny: return "¥"
        case .usd: return "$"
        case .hkd: return "HK$"
        case .sgd: return "S$"
        case .jpy: return "JP¥"
        case .krw: return "₩"
        case .eur: return "€"
        }
    }
}

// MARK: - AccountEntryRow (simpler than HomeView's)

private struct AccountEntryRow: View {
    let entry: Entry
    let account: Account
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(signColor.opacity(0.15))
                .frame(width: 28, height: 28)
                .overlay(
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(signColor)
                )

            VStack(alignment: .leading, spacing: 1) {
                Text(entry.merchant ?? categoryName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.ledgerTextTertiary)
                    .lineLimit(1)
            }
            Spacer()
            Text(amountText)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .monospacedDigit()
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            Divider().background(Color.ledgerHairline).padding(.leading, 38)
        }
    }

    private var symbol: String {
        switch entry.type {
        case .expense:  return "minus"
        case .income:   return "plus"
        case .transfer: return "arrow.left.arrow.right"
        }
    }

    private var signColor: Color {
        switch entry.type {
        case .expense:  return .ledgerTextSecondary
        case .income:   return .ledgerAccent
        case .transfer: return .ledgerTextTertiary
        }
    }

    private var categoryName: String {
        if let cid = entry.categoryId, let c = try? env.store.getCategory(id: cid) {
            return c.name
        }
        switch entry.type {
        case .expense:  return "支出"
        case .income:   return "收入"
        case .transfer: return "转账"
        }
    }

    private static let df: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M/d HH:mm"
        return f
    }()

    private var subtitle: String {
        Self.df.string(from: Date(timeIntervalSince1970: TimeInterval(entry.occurredAt)))
    }

    private var amountText: String {
        let sign: String
        switch entry.type {
        case .expense:  sign = "-"
        case .income:   sign = "+"
        case .transfer: sign = ""
        }
        return "\(sign)\(MoneyFormatter.format(entry.amount, currency: entry.currency))"
    }
}

// MARK: - StatCell

/// 投资账户 hero 次级指标 cell: label + SF Mono 金额 + 可选百分比。
/// 3 个 cell 在 HStack 里等宽均分。
private struct StatCell: View {
    let label: String
    let value: String
    let valueColor: Color
    let pctText: String?

    init(
        label: String,
        value: String,
        valueColor: Color = .white,
        pctText: String? = nil
    ) {
        self.label = label
        self.value = value
        self.valueColor = valueColor
        self.pctText = pctText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.ledgerLabel)
                .foregroundStyle(Color.ledgerTextSecondary)
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .foregroundStyle(valueColor)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let pct = pctText {
                Text(pct)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(valueColor)
                    .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

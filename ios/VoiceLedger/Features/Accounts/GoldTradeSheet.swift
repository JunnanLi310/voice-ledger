// 黄金账户操作 sheet（M8 ⑦ revised）
//
// 三个模式：
//
//  ① 初始化：用户本来就持有的金（不动现金、不创建 entry）
//     输入：克数 + 成本均价 (CNY/克) → POST /holdings/init
//
//  ② 买入：花了多少钱新买入的金（扣账户现金、创建 expense entry）
//     输入：花费总额 (CNY) + 克数 → 单价 = 花费/克数 → POST /holdings/buy
//
//  ③ 卖出：卖出金兑现金（加账户现金、创建 income entry）
//     输入：克数 + 单价 (CNY/克) → POST /holdings/sell
//
// 默认 active mode：
//   该账户已无黄金持仓 → 初始化（用户首次进来录入已有的）
//   已有持仓 → 买入（最常见的后续动作）

import SwiftUI
import LedgerKit

struct GoldTradeSheet: View {
    let account: Account
    let existingHolding: Holding?    // nil = 还没录过
    let onDone: () -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismissSheet

    enum Mode: String, CaseIterable, Hashable {
        case initial = "初始化"
        case buy = "买入"
        case sell = "卖出"
    }

    @State private var mode: Mode
    @State private var quantityText: String = ""
    @State private var avgCostText: String = ""
    @State private var totalCostText: String = ""
    @State private var sellPriceText: String = ""
    @State private var working = false
    @State private var lastError: String?
    /// 付款/收款账户。buy/sell 模式必填 — metal 账户不接受自身作 cash account。
    @State private var cashAccountId: String?

    init(account: Account, existingHolding: Holding?, onDone: @escaping () -> Void) {
        self.account = account
        self.existingHolding = existingHolding
        self.onDone = onDone
        // 默认：没持仓 → 初始化；有持仓 → 买入
        self._mode = State(initialValue: existingHolding == nil ? .initial : .buy)
    }

    private var quantity: Double { Double(quantityText) ?? 0 }
    private var avgCost: Double { Double(avgCostText) ?? 0 }
    private var totalCost: Double { Double(totalCostText) ?? 0 }
    private var sellPrice: Double { Double(sellPriceText) ?? 0 }

    /// 付款/收款候选:cash + bank + payment + credit。metal/investment 排除。
    private var cashAccounts: [Account] {
        let all = (try? env.store.listAccounts()) ?? []
        return all.filter {
            !$0.isArchived &&
            ($0.type == .cash || $0.type == .bank || $0.type == .payment || $0.type == .credit)
        }
    }

    private var canSubmit: Bool {
        guard env.client != nil, !working, quantity > 0 else { return false }
        switch mode {
        case .initial: return avgCost > 0
        case .buy:     return totalCost > 0 && cashAccountId != nil
        case .sell:    return sellPrice > 0 && cashAccountId != nil
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.ledgerBase.ignoresSafeArea()
                AccentAmbientGlow(tint: .yellow)
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        header
                        modeSection
                        inputSection
                        if mode != .initial { cashAccountSection }
                        summarySection
                        if let err = lastError {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .padding(.horizontal, 24)
                        }
                        Color.clear.frame(height: 40)
                    }
                    .padding(.top, 12)
                }
            }
            .preferredColorScheme(.dark)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismissSheet() }
                        .foregroundStyle(Color.ledgerTextSecondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(working ? "提交中…" : submitLabel) {
                        Task { await submit() }
                    }
                    .foregroundStyle(canSubmit ? .white : Color.white.opacity(0.3))
                    .disabled(!canSubmit)
                }
            }
        }
    }

    private var submitLabel: String {
        switch mode {
        case .initial: return "保存"
        case .buy:     return "买入"
        case .sell:    return "卖出"
        }
    }

    // MARK: - Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("黄金 · 上金所 AU99.99")
                .font(.ledgerLabel)
                .foregroundStyle(Color.ledgerTextSecondary)
                .textCase(.uppercase)
                .tracking(0.7)
            Text(account.name)
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(.white)
            if let h = existingHolding {
                Text("当前持有 \(formatGrams(h.quantity)) 克 · 均价 \(formatPrice(h.avgCost)) ¥/克")
                    .font(.ledgerLabel)
                    .foregroundStyle(Color.ledgerTextTertiary)
            } else {
                Text("数量单位：克 · 计价：CNY")
                    .font(.ledgerLabel)
                    .foregroundStyle(Color.ledgerTextTertiary)
            }
        }
        .padding(.horizontal, 24)
    }

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "操作")
            UnderlineTabBar(
                selection: $mode,
                options: [(.initial, "初始化"), (.buy, "买入"), (.sell, "卖出")]
            )
        }
    }

    @ViewBuilder
    private var inputSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: modeHelpLabel)
            InsetGroupedCard {
                switch mode {
                case .initial:
                    InputRowCard(label: "克数", text: $quantityText,
                                 keyboardType: .decimalPad, placeholder: "如 5.0")
                    InsetGroupedDivider(insetLeading: 16)
                    InputRowCard(label: "成本均价 (CNY/克)", text: $avgCostText,
                                 keyboardType: .decimalPad, placeholder: "如 1050.00")
                case .buy:
                    InputRowCard(label: "花费总额 (CNY)", text: $totalCostText,
                                 keyboardType: .decimalPad, placeholder: "如 5300")
                    InsetGroupedDivider(insetLeading: 16)
                    InputRowCard(label: "买入克数", text: $quantityText,
                                 keyboardType: .decimalPad, placeholder: "如 5.0")
                case .sell:
                    InputRowCard(label: "卖出克数", text: $quantityText,
                                 keyboardType: .decimalPad, placeholder: "如 2.0")
                    InsetGroupedDivider(insetLeading: 16)
                    InputRowCard(label: "卖出单价 (CNY/克)", text: $sellPriceText,
                                 keyboardType: .decimalPad, placeholder: "如 1080.00")
                }
            }
            Text(modeHint)
                .font(.system(size: 11))
                .foregroundStyle(Color.ledgerTextTertiary)
                .padding(.horizontal, 28)
        }
    }

    private var modeHelpLabel: String {
        switch mode {
        case .initial: return "录入已持有"
        case .buy:     return "新买入（扣账户现金）"
        case .sell:    return "卖出（增加账户现金）"
        }
    }

    private var modeHint: String {
        switch mode {
        case .initial:
            return "用于一次性把已持有的金录入。**不会**扣账户现金,也不创建交易记录。重复保存会覆盖。"
        case .buy:
            return "推算单价 = 花费 / 克数。账户会扣 \(MoneyFormatter.format(totalCost, currency: .cny)),并生成一笔投资买入。"
        case .sell:
            return "卖出 \(formatGrams(quantity)) 克 × \(formatPrice(sellPrice)) = \(MoneyFormatter.format(quantity * sellPrice, currency: .cny)) 入账。"
        }
    }

    private var cashAccountSection: some View {
        let label = mode == .buy ? "用哪个账户付钱" : "钱打到哪个账户"
        return VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: label)
            InsetGroupedCard {
                if cashAccounts.isEmpty {
                    Text("没有可用的现金/银行/支付账户。请先去账户 tab 创建一个。")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.ledgerTextSecondary)
                        .padding(16)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(cashAccounts.enumerated()), id: \.element.id) { idx, a in
                            if idx > 0 { Divider().background(Color.ledgerHairline).padding(.leading, 16) }
                            Button {
                                cashAccountId = a.id
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: {
                                HStack {
                                    AccountBrandGlyph.resolve(for: a).iconView(size: 26, filled: false)
                                    Text(a.name).font(.system(size: 15)).foregroundStyle(.white)
                                    Spacer()
                                    if cashAccountId == a.id {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Color.ledgerAccent)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var summarySection: some View {
        let summary = computedSummary
        return VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "合计")
            HStack {
                Text(summary.label)
                    .font(.ledgerLabel)
                    .foregroundStyle(Color.ledgerTextSecondary)
                Spacer()
                Text(summary.value)
                    .font(.system(size: 22, weight: .semibold, design: .monospaced))
                    .foregroundStyle(summary.tint)
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.05))
            )
            .padding(.horizontal, 22)
        }
    }

    private struct Summary {
        let label: String
        let value: String
        let tint: Color
    }

    private var computedSummary: Summary {
        switch mode {
        case .initial:
            let total = quantity * avgCost
            return Summary(label: "持仓估值",
                           value: MoneyFormatter.format(total, currency: .cny),
                           tint: .white)
        case .buy:
            let unit = quantity > 0 ? totalCost / quantity : 0
            return Summary(label: "推算单价 (CNY/克)",
                           value: unit > 0 ? formatPrice(unit) : "—",
                           tint: .ledgerAccent)
        case .sell:
            let income = quantity * sellPrice
            return Summary(label: "本次入账",
                           value: MoneyFormatter.format(income, currency: .cny),
                           tint: .ledgerUp)
        }
    }

    // MARK: - Submit

    private func submit() async {
        guard let client = env.client else { return }
        working = true
        lastError = nil
        defer { working = false }

        let now = Int(Date().timeIntervalSince1970)
        do {
            switch mode {
            case .initial:
                let req = HoldingInitRequest(
                    accountId: account.id, symbol: Holding.goldSymbol,
                    quantity: quantity, avgCost: avgCost,
                    currency: .cny, market: .cn,
                    name: "上金所 AU99.99"
                )
                let h = try await client.initHolding(req)
                try env.store.upsertHolding(h)
            case .buy:
                guard let cashAcct = cashAccountId else {
                    lastError = "请选择付款账户"
                    return
                }
                let unitPrice = quantity > 0 ? totalCost / quantity : 0
                let req = TradeRequest(
                    accountId: account.id, cashAccountId: cashAcct,
                    symbol: Holding.goldSymbol,
                    quantity: quantity, price: unitPrice,
                    currency: .cny, market: .cn,
                    occurredAt: now
                )
                let result = try await client.buyHolding(req)
                if let h = result.holding { try env.store.upsertHolding(h) }
                try env.store.upsertEntry(result.entry)
            case .sell:
                guard let cashAcct = cashAccountId else {
                    lastError = "请选择收款账户"
                    return
                }
                let req = TradeRequest(
                    accountId: account.id, cashAccountId: cashAcct,
                    symbol: Holding.goldSymbol,
                    quantity: quantity, price: sellPrice,
                    currency: .cny, market: .cn,
                    occurredAt: now
                )
                let result = try await client.sellHolding(req)
                if let h = result.holding {
                    try env.store.upsertHolding(h)
                } else if let h = existingHolding {
                    // 清仓 → 本地也删
                    try? env.store.deleteHolding(id: h.id)
                }
                try env.store.upsertEntry(result.entry)
            }
            env.bumpDataVersion()
            onDone()
            dismissSheet()
        } catch {
            lastError = "提交失败：\(error)"
        }
    }

    // MARK: - Format helpers

    private func formatGrams(_ q: Double) -> String {
        if q.rounded() == q { return String(format: "%.0f", q) }
        return String(format: "%.4f", q)
    }

    private func formatPrice(_ p: Double) -> String {
        String(format: "%.2f", p)
    }
}

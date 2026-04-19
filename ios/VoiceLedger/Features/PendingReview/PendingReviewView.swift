// Editorial Finance Redesign (2026-04-18): spec §5.5
// 空态保留 EmptyStateView；非空态改 hero + inset grouped list + outline glyph row。
// 编辑 sheet 同步换到 InputRowCard 风格。

import SwiftUI
import LedgerKit
import struct LedgerKit.Category

struct PendingReviewView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var vm: PendingReviewViewModel?

    var body: some View {
        Group {
            if let vm {
                PendingReviewContent(vm: vm)
                    .environment(env)
            } else {
                Color.ledgerBase.ignoresSafeArea()
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if vm == nil { vm = PendingReviewViewModel(env: env) }
            vm?.reload()
        }
        .task(id: env.dataVersion) { vm?.reload() }
    }
}

private struct PendingReviewContent: View {
    @Bindable var vm: PendingReviewViewModel
    @Environment(AppEnvironment.self) private var env
    @State private var editing: Entry?
    @State private var pendingDelete: Entry?

    var body: some View {
        ZStack {
            Color.ledgerBase.ignoresSafeArea()
            AccentAmbientGlow(tint: .orange)
            Group {
                if vm.entries.isEmpty {
                    EmptyStateView(
                        symbol: "checkmark.circle",
                        title: "全部清零",
                        message: "没有需要人工确认的记录。LLM 不确定账户 / 币种 / 金额时会放到这里等你补齐。"
                    )
                } else {
                    nonEmptyContent
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Text("待处理")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .sheet(item: $editing) { entry in
            PendingReviewEditSheet(entry: entry, vm: vm) { editing = nil; vm.reload() }
                .environment(env)
        }
        .alert(
            "删除这条记录?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            presenting: pendingDelete
        ) { entry in
            Button("取消", role: .cancel) { pendingDelete = nil }
            Button("删除", role: .destructive) {
                let id = entry.id
                pendingDelete = nil
                Task { await vm.deleteEntry(id: id) }
            }
        } message: { entry in
            let amt = MoneyFormatter.format(entry.amount, currency: entry.currency)
            let label = entry.merchant ?? entry.type.rawValue
            Text("\(label) · \(amt)，此操作不可撤销。")
        }
    }

    private var nonEmptyContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HeroStatCard(
                    caption: "待人工确认",
                    value: "\(vm.entries.count) 笔",
                    mainMeta: "LLM 不确定账户 / 币种 / 金额"
                )
                InsetGroupedCard {
                    ForEach(Array(vm.entries.enumerated()), id: \.element.id) { idx, e in
                        if idx > 0 { InsetGroupedDivider(insetLeading: 56) }
                        PendingEntryRow(entry: e,
                                        onTap: { editing = e },
                                        onDelete: { pendingDelete = e })
                    }
                }
                if let err = vm.lastError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 28)
                        .padding(.top, 10)
                }
                Color.clear.frame(height: 40)
            }
            .padding(.top, 8)
        }
    }
}

private struct PendingEntryRow: View {
    let entry: Entry
    var onTap: () -> Void
    var onDelete: () -> Void

    var body: some View {
        SwipeToDeleteRow(onDelete: onDelete, onTap: onTap) {
            HStack(alignment: .top, spacing: 14) {
                OutlineGlyphBubble(systemName: "questionmark.circle", tint: .orange)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(entry.merchant ?? entry.type.rawValue)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                        Spacer()
                        Text(MoneyFormatter.format(entry.amount, currency: entry.currency))
                            .font(.ledgerMono)
                            .foregroundStyle(.white)
                    }
                    if let raw = entry.rawText {
                        Text("「\(raw)」")
                            .font(.system(size: 11, design: .default).italic())
                            .foregroundStyle(Color.ledgerTextSecondary)
                            .lineLimit(2)
                    }
                    if !entry.issues.isEmpty {
                        HStack(alignment: .top, spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.orange)
                                .padding(.top, 3)
                            Text(entry.issues.joined(separator: " · "))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.orange)
                                .lineLimit(2)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, .ledgerRowPadding)
            .background(Color.ledgerBase)   // 覆盖底下的 delete button
        }
    }
}

// MARK: - Edit Sheet (Editorial redesign)

private struct PendingReviewEditSheet: View {
    let entry: Entry
    @Bindable var vm: PendingReviewViewModel
    let onDismiss: () -> Void

    @Environment(AppEnvironment.self) private var env

    @State private var amountText: String
    @State private var categoryId: String
    @State private var merchant: String
    @State private var submitting = false
    @State private var selectedAccountId: String?

    init(entry: Entry, vm: PendingReviewViewModel, onDismiss: @escaping () -> Void) {
        self.entry = entry
        self.vm = vm
        self.onDismiss = onDismiss
        self._amountText = State(initialValue: String(format: "%.2f", entry.amount))
        self._categoryId = State(initialValue: entry.categoryId ?? "")
        self._merchant = State(initialValue: entry.merchant ?? "")
    }

    private var categories: [Category] {
        let all = (try? env.store.listCategories()) ?? []
        return all.filter { $0.kind == (entry.type == .income ? .income : .expense) }
    }

    private var pendingTrade: PendingTradeInfo? {
        guard entry.isPendingTrade else { return nil }
        return PendingTradeInfo(llmMeta: entry.llmMeta)
    }

    /// 资金账户候选:cash + bank + payment + credit (排除 metal/investment 这些"持仓账户")
    private var cashAccounts: [Account] {
        let all = (try? env.store.listAccounts()) ?? []
        return all.filter {
            !$0.isArchived &&
            ($0.type == .cash || $0.type == .bank || $0.type == .payment || $0.type == .credit)
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.ledgerBase.ignoresSafeArea()
            AccentAmbientGlow(tint: .orange)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    sheetHeader
                    Text(pendingTrade != nil ? "确认交易" : "编辑待处理条目")
                        .font(.ledgerSerifSmall)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 24)
                        .padding(.top, 4)
                        .padding(.bottom, 6)

                    if let trade = pendingTrade {
                        tradeSection(trade)
                    } else {
                        regularEditSection
                    }
                }
                .padding(.top, 10)
            }
        }
        .preferredColorScheme(.dark)
    }

    /// M10 C 主路径:展示交易摘要 + 资金账户选择
    @ViewBuilder
    private func tradeSection(_ trade: PendingTradeInfo) -> some View {
        if let raw = entry.rawText {
            SectionLabel(text: "原始语音文字")
            InsetGroupedCard {
                Text("「\(raw)」")
                    .font(.system(size: 14).italic())
                    .foregroundStyle(Color.ledgerTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
            }
        }

        if let hint = trade.errorHint {
            SectionLabel(text: "需确认")
            InsetGroupedCard {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .padding(.top, 3)
                    Text(hint)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
        }

        SectionLabel(text: "交易")
        InsetGroupedCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(trade.verb)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(trade.action == "buy" ? .red : .green)
                    Text(trade.symbol)
                        .font(.ledgerMono)
                        .foregroundStyle(.white)
                    Spacer()
                    Text(MoneyFormatter.format(trade.total, currency: Currency(rawValue: trade.currency) ?? .cny))
                        .font(.ledgerMono)
                        .foregroundStyle(.white)
                }
                Text("\(formatNum(trade.quantity)) × \(formatNum(trade.price)) \(trade.currency)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color.ledgerTextSecondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }

        SectionLabel(text: trade.action == "buy" ? "用哪个账户付钱" : "钱打到哪个账户")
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
                            selectedAccountId = a.id
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        } label: {
                            HStack {
                                AccountBrandGlyph.resolve(for: a).iconView(size: 26, filled: false)
                                Text(a.name).font(.system(size: 15)).foregroundStyle(.white)
                                Spacer()
                                if selectedAccountId == a.id {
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
        Color.clear.frame(height: 40)
    }

    @ViewBuilder
    private var regularEditSection: some View {
        if let raw = entry.rawText {
            SectionLabel(text: "原始语音文字")
            InsetGroupedCard {
                Text("「\(raw)」")
                    .font(.system(size: 14).italic())
                    .foregroundStyle(Color.ledgerTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
            }
        }
        if !entry.issues.isEmpty {
            SectionLabel(text: "LLM 反馈的问题")
            InsetGroupedCard {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(entry.issues, id: \.self) { i in
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.system(size: 10))
                            Text(i).font(.system(size: 12))
                        }
                        .foregroundStyle(.orange)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
        }

        SectionLabel(text: "金额")
        InsetGroupedCard {
            InputRowCard(label: "\(entry.currency.rawValue)",
                         text: $amountText,
                         keyboardType: .decimalPad)
        }

        SectionLabel(text: "分类")
        CategoryPickerRow(categoryId: $categoryId, categories: categories)

        SectionLabel(text: "商家（可选）")
        InsetGroupedCard {
            InputRowCard(label: "商家", text: $merchant, mono: false)
        }
        Color.clear.frame(height: 40)
    }

    private var sheetHeader: some View {
        let isTrade = pendingTrade != nil
        let confirmTitle = isTrade ? "确认交易" : "保存并确认"
        let canSubmit = isTrade ? (selectedAccountId != nil) : true
        return HStack {
            Button("取消") { onDismiss() }
                .font(.system(size: 16))
                .foregroundStyle(Color.ledgerTextSecondary)
            Spacer()
            Button(submitting ? "..." : confirmTitle) { submit() }
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle((submitting || !canSubmit) ? Color.ledgerAccent.opacity(0.3) : Color.ledgerAccent)
                .disabled(submitting || !canSubmit)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func formatNum(_ d: Double) -> String {
        d == d.rounded() ? String(Int(d)) : String(format: "%g", d)
    }

    private func submit() {
        submitting = true
        Task {
            let ok: Bool
            if pendingTrade != nil, let acctId = selectedAccountId {
                ok = await vm.confirmTrade(entry: entry, cashAccountId: acctId)
            } else {
                let amt = Double(amountText)
                ok = await vm.patch(
                    id: entry.id,
                    amount: amt,
                    categoryId: categoryId.isEmpty ? nil : categoryId,
                    merchant: merchant.isEmpty ? nil : merchant,
                    status: .confirmed
                )
            }
            submitting = false
            if ok { onDismiss() }
        }
    }
}

private struct CategoryPickerRow: View {
    @Binding var categoryId: String
    let categories: [Category]

    var body: some View {
        InsetGroupedCard {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(categories) { c in
                        Button {
                            categoryId = c.id
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: c.iconName ?? "tag")
                                    .font(.system(size: 11))
                                    .symbolVariant(.none)
                                Text(c.name)
                                    .font(.system(size: 13, weight: .medium))
                            }
                            .foregroundStyle(categoryId == c.id
                                             ? SFSymbolCategory.color(for: c)
                                             : Color.ledgerTextSecondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                Capsule()
                                    .fill(categoryId == c.id
                                          ? SFSymbolCategory.color(for: c).opacity(0.15)
                                          : Color.white.opacity(0.05))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
    }
}

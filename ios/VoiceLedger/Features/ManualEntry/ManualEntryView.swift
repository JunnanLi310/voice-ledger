// Editorial Finance Redesign (2026-04-18): spec §5.2
// Form → serif 金额 hero + type tabs + quick account pill + chip stack + note。
// 保留系统键盘（decimalPad）。

import SwiftUI
import LedgerKit
import struct LedgerKit.Category

struct ManualEntryView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var vm: ManualEntryViewModel?

    var body: some View {
        ZStack {
            Color.ledgerBase.ignoresSafeArea()
            AccentAmbientGlow(tint: .ledgerAccent)
            if let vm {
                ManualEntryBody(vm: vm, dismiss: dismiss)
                    .environment(env)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if vm == nil { vm = ManualEntryViewModel(env: env) }
        }
    }
}

private struct ManualEntryBody: View {
    @Bindable var vm: ManualEntryViewModel
    let dismiss: DismissAction

    @Environment(AppEnvironment.self) private var env
    @State private var accounts: [Account] = []
    @State private var expenseCats: [Category] = []
    @State private var incomeCats: [Category] = []
    @State private var submitting = false
    @State private var showingCategoryPicker = false
    @State private var showingMerchantEditor = false
    @State private var showingDatePicker = false
    @FocusState private var amountFocused: Bool

    private var availableCategories: [Category] {
        vm.type == .income ? incomeCats : expenseCats
    }
    private var selectedAccount: Account? {
        accounts.first(where: { $0.id == vm.accountId })
    }
    private var selectedCategory: Category? {
        availableCategories.first(where: { $0.id == vm.categoryId })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                sheetHeader
                UnderlineTabBar(
                    selection: $vm.type,
                    options: [(.expense, "支出"), (.income, "收入"), (.transfer, "转账")]
                )
                .padding(.bottom, 18)
                amountHero
                quickAccountRow
                chipStack
                noteBlock
                if let err = vm.lastError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 24)
                        .padding(.top, 12)
                }
                Color.clear.frame(height: 40)
            }
        }
        .onAppear {
            accounts = (try? env.store.listAccounts()) ?? []
            let allCats = (try? env.store.listCategories()) ?? []
            expenseCats = allCats.filter { $0.kind == .expense }
            incomeCats = allCats.filter { $0.kind == .income }
        }
        .sheet(isPresented: $showingCategoryPicker) {
            CategoryPickerSheet(
                categories: availableCategories,
                selectedId: $vm.categoryId,
                onDismiss: { showingCategoryPicker = false }
            )
        }
        .sheet(isPresented: $showingMerchantEditor) {
            MerchantEditorSheet(
                merchant: $vm.merchant,
                onDismiss: { showingMerchantEditor = false }
            )
        }
        .sheet(isPresented: $showingDatePicker) {
            NavigationStack {
                DatePicker("发生时间", selection: $vm.occurredAt)
                    .datePickerStyle(.graphical)
                    .tint(.ledgerAccent)
                    .padding()
                    .background(Color.ledgerBase)
                    .preferredColorScheme(.dark)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { showingDatePicker = false }
                        }
                    }
            }
            .presentationDetents([.medium])
        }
    }

    // MARK: - Sections

    private var sheetHeader: some View {
        HStack {
            Button("取消") { dismiss() }
                .font(.system(size: 16))
                .foregroundStyle(Color.ledgerTextSecondary)
            Spacer()
            Button(submitting ? "..." : "保存") { submit() }
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(saveEnabled ? Color.ledgerAccent : Color.ledgerAccent.opacity(0.3))
                .disabled(!saveEnabled)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var saveEnabled: Bool {
        guard !submitting, let amount = Double(vm.amountText), amount > 0,
              vm.accountId != nil else { return false }
        if vm.type == .transfer {
            return vm.counterAccountId != nil && vm.counterAccountId != vm.accountId
        } else {
            return vm.categoryId != nil
        }
    }

    private var amountHero: some View {
        VStack(spacing: 6) {
            Text(selectedAccount?.currency.rawValue ?? "CNY")
                .font(.ledgerCaption)
                .tracking(.ledgerCaptionTracking)
                .textCase(.uppercase)
                .foregroundStyle(Color.ledgerTextTertiary)
            TextField("0.00", text: $vm.amountText)
                .font(.ledgerAmountInput)
                .foregroundStyle(.white)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.center)
                .focused($amountFocused)
                .tint(.ledgerAccent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .onAppear { amountFocused = true }
    }

    private var quickAccountRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(accounts) { a in
                    Button {
                        withAnimation(.bouncy) { vm.accountId = a.id }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        Text(a.name)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(vm.accountId == a.id ? Color.ledgerAccent : Color.ledgerTextSecondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(
                                Capsule()
                                    .fill(vm.accountId == a.id
                                          ? Color.ledgerAccent.opacity(0.15)
                                          : Color.white.opacity(0.05))
                                    .overlay(
                                        Capsule()
                                            .stroke(vm.accountId == a.id
                                                    ? Color.ledgerAccent.opacity(0.3)
                                                    : Color.ledgerHairline,
                                                    lineWidth: 0.5)
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 22)
        }
        .padding(.bottom, 18)
    }

    private var chipStack: some View {
        VStack(spacing: 8) {
            if vm.type == .transfer {
                ConfigChip(
                    label: "目标账户",
                    value: counterAccountName ?? "选择账户",
                    isPlaceholder: vm.counterAccountId == nil,
                    glyph: "arrow.right"
                ) {
                    cycleCounterAccount()
                }
            } else {
                ConfigChip(
                    label: "分类",
                    value: selectedCategory?.name ?? "选择分类",
                    isPlaceholder: selectedCategory == nil,
                    glyph: selectedCategory?.iconName ?? "tag",
                    tint: selectedCategory.map { SFSymbolCategory.color(for: $0) } ?? Color.ledgerTextTertiary
                ) { showingCategoryPicker = true }
            }
            ConfigChip(
                label: "商家",
                value: vm.merchant.isEmpty ? "可选 · 点击添加" : vm.merchant,
                isPlaceholder: vm.merchant.isEmpty,
                glyph: "tag"
            ) { showingMerchantEditor = true }
            ConfigChip(
                label: "时间",
                value: relativeTime(vm.occurredAt),
                isPlaceholder: false,
                glyph: "clock"
            ) { showingDatePicker = true }
        }
        .padding(.horizontal, 20)
    }

    private var noteBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("备注")
                .font(.ledgerCaption)
                .tracking(.ledgerCaptionTracking)
                .textCase(.uppercase)
                .foregroundStyle(Color.ledgerTextTertiary)
            TextField("写点备注…（可选）", text: $vm.note, axis: .vertical)
                .lineLimit(2...5)
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .tint(.ledgerAccent)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.ledgerInputCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.ledgerHairline, lineWidth: 0.5)
                )
        )
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }

    private var counterAccountName: String? {
        accounts.first(where: { $0.id == vm.counterAccountId })?.name
    }

    private func cycleCounterAccount() {
        let candidates = accounts.filter { $0.id != vm.accountId }
        guard !candidates.isEmpty else { return }
        if let cur = vm.counterAccountId,
           let idx = candidates.firstIndex(where: { $0.id == cur }) {
            vm.counterAccountId = candidates[(idx + 1) % candidates.count].id
        } else {
            vm.counterAccountId = candidates.first?.id
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func relativeTime(_ date: Date) -> String {
        let cal = Calendar.current
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_Hans_CN")
        df.dateFormat = "HH:mm"
        if cal.isDateInToday(date) { return "今天 " + df.string(from: date) }
        if cal.isDateInYesterday(date) { return "昨天 " + df.string(from: date) }
        df.dateFormat = "M 月 d 日 HH:mm"
        return df.string(from: date)
    }

    private func submit() {
        submitting = true
        Task {
            let ok = await vm.submit()
            submitting = false
            if ok { dismiss() }
        }
    }
}

// MARK: - ConfigChip

private struct ConfigChip: View {
    let label: String
    let value: String
    var isPlaceholder: Bool
    var glyph: String
    var tint: Color = Color.ledgerTextSecondary
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 14) {
                OutlineGlyphBubble(systemName: glyph, tint: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.ledgerCaption)
                        .tracking(.ledgerCaptionTracking)
                        .textCase(.uppercase)
                        .foregroundStyle(Color.ledgerTextTertiary)
                    Text(value)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(isPlaceholder ? Color.ledgerTextTertiary : .white)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.ledgerTextTertiary)
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.ledgerInputCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.ledgerHairline, lineWidth: 0.5)
                    )
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Category Picker Sheet

private struct CategoryPickerSheet: View {
    let categories: [Category]
    @Binding var selectedId: String?
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            Color.ledgerBase.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Button("取消") { onDismiss() }
                            .font(.system(size: 16))
                            .foregroundStyle(Color.ledgerTextSecondary)
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    Text("选择分类")
                        .font(.ledgerSerifSmall)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 12)
                    InsetGroupedCard {
                        ForEach(Array(categories.enumerated()), id: \.element.id) { idx, c in
                            if idx > 0 { InsetGroupedDivider(insetLeading: 56) }
                            Button {
                                selectedId = c.id
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                onDismiss()
                            } label: {
                                HStack(spacing: 14) {
                                    OutlineGlyphBubble(
                                        systemName: c.iconName ?? "tag",
                                        tint: SFSymbolCategory.color(for: c)
                                    )
                                    Text(c.name)
                                        .font(.system(size: 17, weight: .medium))
                                        .foregroundStyle(.white)
                                    Spacer()
                                    if selectedId == c.id {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 14, weight: .bold))
                                            .foregroundStyle(Color.ledgerAccent)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, .ledgerRowPadding)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Color.clear.frame(height: 40)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Merchant Editor Sheet

private struct MerchantEditorSheet: View {
    @Binding var merchant: String
    let onDismiss: () -> Void
    @State private var draft: String = ""

    var body: some View {
        ZStack {
            Color.ledgerBase.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Button("取消") { onDismiss() }
                        .font(.system(size: 16))
                        .foregroundStyle(Color.ledgerTextSecondary)
                    Spacer()
                    Button("完成") {
                        merchant = draft.trimmingCharacters(in: .whitespaces)
                        onDismiss()
                    }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.ledgerAccent)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                Text("商家")
                    .font(.ledgerSerifSmall)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)
                InsetGroupedCard {
                    InputRowCard(label: "商家名", text: $draft, mono: false,
                                 placeholder: "例：星巴克 / 美团外卖")
                }
                Spacer()
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium])
        .onAppear { draft = merchant }
    }
}

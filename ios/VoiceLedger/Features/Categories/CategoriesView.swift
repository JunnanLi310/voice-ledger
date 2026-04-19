// Editorial Finance Redesign (2026-04-18): spec §5.1
// hero + underline tab + inset grouped list + OutlineGlyphBubble

import SwiftUI
import LedgerKit
import struct LedgerKit.Category

struct CategoriesView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var vm: CategoriesViewModel?
    @State private var showingForm = false
    @State private var kindFilter: CategoryKind = .expense

    var body: some View {
        ZStack {
            Color.ledgerBase.ignoresSafeArea()
            AccentAmbientGlow(tint: .ledgerAccent)
            if let vm {
                content(vm: vm)
            } else {
                ProgressView().tint(.white)
            }
        }
        .preferredColorScheme(.dark)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Text("分类")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .task {
            if vm == nil { vm = CategoriesViewModel(env: env) }
            vm?.reload()
        }
        .task(id: env.dataVersion) { vm?.reload() }
    }

    @ViewBuilder
    private func content(vm: CategoriesViewModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HeroStatCard(
                    caption: kindFilter == .expense ? "本月 · 支出分布" : "本月 · 收入分布",
                    value: formatCNY(vm.monthlyTotal(kind: kindFilter)),
                    mainMeta: "\(vm.monthEntryCount(kind: kindFilter)) 笔 · \(vm.distinctCategoriesUsed(kind: kindFilter)) 个分类"
                )

                UnderlineTabBar(
                    selection: $kindFilter,
                    options: [(.expense, "支出"), (.income, "收入")]
                )
                .padding(.bottom, 18)

                let list = kindFilter == .expense ? vm.expense : vm.income
                InsetGroupedCard {
                    ForEach(Array(list.enumerated()), id: \.element.id) { idx, c in
                        if idx > 0 { InsetGroupedDivider(insetLeading: 56) }
                        CategoryRow(category: c)
                    }
                    if !list.isEmpty { InsetGroupedDivider(insetLeading: 56) }
                    AddCategoryRow {
                        showingForm = true
                    }
                    .disabled(env.client == nil)
                }

                if let err = vm.lastError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 28)
                        .padding(.top, 10)
                }

                Color.clear.frame(height: 60)
            }
            .padding(.top, 8)
        }
        .sheet(isPresented: $showingForm) {
            CategoryFormView(vm: vm, kind: kindFilter) { showingForm = false }
        }
    }

    private func formatCNY(_ amount: Double) -> String {
        if amount == 0 { return "0 ¥" }
        let fmt = NumberFormatter()
        fmt.numberStyle = .decimal
        fmt.maximumFractionDigits = 0
        let s = fmt.string(from: NSNumber(value: amount)) ?? "\(Int(amount))"
        return "\(s) ¥"
    }
}

// MARK: - Rows

private struct CategoryRow: View {
    let category: Category

    var body: some View {
        HStack(spacing: 14) {
            OutlineGlyphBubble(
                systemName: category.iconName ?? "tag",
                tint: SFSymbolCategory.color(for: category)
            )
            Text(category.name)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.ledgerTextTertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, .ledgerRowPadding)
    }
}

private struct AddCategoryRow: View {
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .stroke(Color.ledgerAccent, lineWidth: 1)
                        .frame(width: 24, height: 24)
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.ledgerAccent)
                }
                Text("新建分类")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.ledgerAccent)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, .ledgerRowPadding)
        }
        .buttonStyle(.plain)
    }
}

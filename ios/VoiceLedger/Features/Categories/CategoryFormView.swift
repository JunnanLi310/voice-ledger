// Editorial Finance Redesign (2026-04-18): spec §5.7
// 扩展——新分类可选 icon + color。

import SwiftUI
import LedgerKit
import struct LedgerKit.Category

struct CategoryFormView: View {
    @Bindable var vm: CategoriesViewModel
    let kind: CategoryKind
    let onDismiss: () -> Void

    @State private var name = ""
    @State private var selectedIcon: String = "tag"
    @State private var selectedColor: String = "gray"
    @State private var submitting = false

    static let iconPool: [String] = [
        "tag", "cart", "fork.knife", "car", "bag", "house",
        "cross.case", "film", "airplane", "gift", "dollarsign.circle",
        "chart.line.uptrend.xyaxis", "chart.line.downtrend.xyaxis",
        "creditcard", "building.columns", "book", "gamecontroller",
        "popcorn", "pawprint", "leaf", "sparkles", "heart",
        "bolt", "music.note", "laptopcomputer", "figure.run",
    ]
    static let colorPool: [String] = [
        "red", "orange", "yellow", "green", "mint", "teal",
        "cyan", "blue", "indigo", "purple", "pink", "brown", "gray",
    ]

    var body: some View {
        ZStack(alignment: .top) {
            Color.ledgerBase.ignoresSafeArea()
            AccentAmbientGlow(tint: .ledgerAccent)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    sheetHeader
                    titleBlock
                    SectionLabel(text: "名称")
                    InsetGroupedCard {
                        InputRowCard(label: "分类名", text: $name, mono: false,
                                     placeholder: kind == .expense ? "例：餐饮" : "例：工资")
                    }
                    SectionLabel(text: "图标")
                    iconGrid
                    SectionLabel(text: "颜色")
                    colorRow
                    if let err = vm.lastError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(.horizontal, 24)
                            .padding(.top, 12)
                    }
                    Color.clear.frame(height: 40)
                }
                .padding(.top, 10)
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Views

    private var sheetHeader: some View {
        HStack {
            Button("取消") { onDismiss() }
                .font(.system(size: 16))
                .foregroundStyle(Color.ledgerTextSecondary)
            Spacer()
            Button(submitting ? "..." : "创建") { submit() }
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(submitting || name.trimmingCharacters(in: .whitespaces).isEmpty
                                 ? Color.ledgerAccent.opacity(0.3)
                                 : Color.ledgerAccent)
                .disabled(submitting || name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var titleBlock: some View {
        Text(kind == .expense ? "新支出分类" : "新收入分类")
            .font(.ledgerSerifSmall)
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
            .padding(.top, 4)
            .padding(.bottom, 6)
    }

    private var iconGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 6), spacing: 12) {
            ForEach(Self.iconPool, id: \.self) { icon in
                Button {
                    withAnimation(.bouncy) { selectedIcon = icon }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selectedIcon == icon
                                  ? SFSymbolCategory.color(named: selectedColor).opacity(0.18)
                                  : Color.white.opacity(0.04))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(selectedIcon == icon
                                            ? SFSymbolCategory.color(named: selectedColor).opacity(0.4)
                                            : Color.ledgerHairline,
                                            lineWidth: selectedIcon == icon ? 1 : 0.5)
                            )
                        Image(systemName: icon)
                            .font(.system(size: 18, weight: .regular))
                            .symbolVariant(.none)
                            .foregroundStyle(selectedIcon == icon
                                             ? SFSymbolCategory.color(named: selectedColor)
                                             : Color.ledgerTextSecondary)
                    }
                    .frame(height: 48)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
    }

    private var colorRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Self.colorPool, id: \.self) { name in
                    Button {
                        withAnimation(.bouncy) { selectedColor = name }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        Circle()
                            .fill(SFSymbolCategory.color(named: name))
                            .frame(width: 28, height: 28)
                            .overlay(
                                Circle()
                                    .stroke(Color.white, lineWidth: selectedColor == name ? 2 : 0)
                            )
                            .padding(2)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 22)
        }
    }

    // MARK: - Action

    private func submit() {
        submitting = true
        Task {
            let ok = await vm.create(
                name: name,
                kind: kind,
                iconName: selectedIcon,
                iconColor: selectedColor
            )
            submitting = false
            if ok { onDismiss() }
        }
    }
}

#if DEBUG
#Preview("CategoryFormView") {
    Text("CategoryFormView · live preview 在模拟器里验")
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.ledgerBase)
        .preferredColorScheme(.dark)
}
#endif

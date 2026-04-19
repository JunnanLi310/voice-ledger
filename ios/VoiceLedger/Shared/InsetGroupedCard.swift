// Editorial Finance Redesign (2026-04-18): iOS Settings 风 inset grouped 卡容器
// spec §4.2

import SwiftUI

struct InsetGroupedCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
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
    }
}

/// 行之间的 hairline。调用者手动在 row 之间放一个 InsetGroupedDivider。
struct InsetGroupedDivider: View {
    /// 左侧缩进（配 glyph bubble 的行用 56pt；纯文字行用 16pt）
    var insetLeading: CGFloat = 16

    var body: some View {
        Rectangle()
            .fill(Color.ledgerHairline)
            .frame(height: 0.5)
            .padding(.leading, insetLeading)
    }
}

#if DEBUG
#Preview("InsetGroupedCard") {
    VStack(alignment: .leading, spacing: 20) {
        InsetGroupedCard {
            Text("行 A")
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, .ledgerRowPadding)
            InsetGroupedDivider(insetLeading: 16)
            Text("行 B")
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, .ledgerRowPadding)
        }
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .padding(.top, 40)
    .background(Color.ledgerBase)
    .preferredColorScheme(.dark)
}
#endif

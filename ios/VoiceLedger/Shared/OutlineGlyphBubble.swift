// Editorial Finance Redesign (2026-04-18): outline SF Symbol + subtle grey bubble
// spec §4.5
// 用 .symbolVariant(.none) 强制走 outline 变体；iOS 17+ 部分 symbol 没有纯 outline，用它作默认 fallback。

import SwiftUI

struct OutlineGlyphBubble: View {
    let systemName: String
    let tint: Color
    var size: CGFloat = 30
    var glyphSize: CGFloat = 18
    var bubble: Color = Color.white.opacity(0.06)

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(bubble)
                .frame(width: size, height: size)
            Image(systemName: systemName)
                .font(.system(size: glyphSize, weight: .regular))
                .symbolVariant(.none)
                .foregroundStyle(tint)
        }
        .frame(width: size, height: size)
    }
}

#if DEBUG
#Preview("OutlineGlyphBubble · 常用") {
    VStack(spacing: 14) {
        HStack(spacing: 14) {
            OutlineGlyphBubble(systemName: "fork.knife", tint: .orange)
            OutlineGlyphBubble(systemName: "car", tint: .blue)
            OutlineGlyphBubble(systemName: "bag", tint: .pink)
            OutlineGlyphBubble(systemName: "house", tint: .indigo)
        }
        HStack(spacing: 14) {
            OutlineGlyphBubble(systemName: "cross.case", tint: .red)
            OutlineGlyphBubble(systemName: "film", tint: .purple)
            OutlineGlyphBubble(systemName: "chart.line.uptrend.xyaxis", tint: .ledgerDown)
            OutlineGlyphBubble(systemName: "chart.line.downtrend.xyaxis", tint: .yellow)
        }
        HStack(spacing: 14) {
            OutlineGlyphBubble(systemName: "server.rack", tint: .ledgerConnected)
            OutlineGlyphBubble(systemName: "tag", tint: .orange)
            OutlineGlyphBubble(systemName: "arrow.counterclockwise", tint: .ledgerAccent)
            OutlineGlyphBubble(systemName: "info.circle", tint: .white.opacity(0.6))
        }
    }
    .padding(40)
    .background(Color.ledgerBase)
    .preferredColorScheme(.dark)
}
#endif

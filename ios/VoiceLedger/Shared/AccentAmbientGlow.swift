// Editorial Finance Redesign (2026-04-18): 参数化 ambient glow
// spec §4.3
// 与 M6 的 AmbientGlow 并存——HomeView 继续用 AmbientGlow，新页面用 AccentAmbientGlow。

import SwiftUI

struct AccentAmbientGlow: View {
    var tint: Color = .ledgerAccent
    var alignment: UnitPoint = .topTrailing
    var intensity: Double = 0.18

    var body: some View {
        GeometryReader { proxy in
            let size = max(proxy.size.width, proxy.size.height)
            RadialGradient(
                colors: [tint.opacity(intensity), tint.opacity(0)],
                center: alignment,
                startRadius: 0,
                endRadius: size * 0.7
            )
            .allowsHitTesting(false)
        }
        .ignoresSafeArea()
    }
}

#if DEBUG
#Preview("AccentAmbientGlow · red") {
    ZStack {
        Color.ledgerBase
        AccentAmbientGlow(tint: .ledgerAccent)
    }
    .frame(width: 320, height: 600)
    .preferredColorScheme(.dark)
}

#Preview("AccentAmbientGlow · green (settings online)") {
    ZStack {
        Color.ledgerBase
        AccentAmbientGlow(tint: .ledgerConnected)
    }
    .frame(width: 320, height: 600)
    .preferredColorScheme(.dark)
}

#Preview("AccentAmbientGlow · orange (settings offline)") {
    ZStack {
        Color.ledgerBase
        AccentAmbientGlow(tint: .orange)
    }
    .frame(width: 320, height: 600)
    .preferredColorScheme(.dark)
}
#endif

// M6 R1: 屏右上角的红色氛围光晕，统一整个 App 的"品牌呼吸"。
// Spec: §2.1 AmbientTint

import SwiftUI

/// 放在屏 ZStack 最底层，产生柔和的 radial-gradient 光晕。
///
/// 用法：
/// ```swift
/// ZStack {
///     AmbientGlow()
///     ScrollView { ... }
/// }
/// .background(Color.ledgerBase)
/// ```
struct AmbientGlow: View {
    /// 光源中心（相对于容器，0..1）
    var center: UnitPoint = UnitPoint(x: 0.95, y: 0.05)

    /// 光晕颜色
    var color: Color = .ledgerAccent

    /// 光晕强度（0..1，内圈 alpha）
    var intensity: Double = 0.12

    /// 光晕半径（相对于容器短边的倍数）
    var radiusRatio: CGFloat = 0.6

    var body: some View {
        GeometryReader { geo in
            let short = min(geo.size.width, geo.size.height)
            RadialGradient(
                gradient: Gradient(stops: [
                    .init(color: color.opacity(intensity), location: 0),
                    .init(color: color.opacity(0), location: 1),
                ]),
                center: center,
                startRadius: 0,
                endRadius: short * radiusRatio
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }
}

#if DEBUG
#Preview("AmbientGlow 默认 + 变体") {
    VStack(spacing: 20) {
        ZStack {
            AmbientGlow()
            VStack(spacing: 4) {
                Text("默认 · 右上红").font(.ledgerLabel).foregroundStyle(Color.ledgerTextSecondary)
                Text("¥284,519.30").font(.ledgerHero).foregroundStyle(.white)
            }
        }
        .frame(height: 200)
        .background(Color.ledgerBase)
        .clipShape(RoundedRectangle(cornerRadius: .ledgerCardLarge))

        ZStack {
            AmbientGlow(center: UnitPoint(x: 0.2, y: 0.1), color: .blue, intensity: 0.18)
            Text("变体 · 左上蓝 · intensity 0.18")
                .font(.ledgerBody).foregroundStyle(.white)
        }
        .frame(height: 200)
        .background(Color.ledgerBase)
        .clipShape(RoundedRectangle(cornerRadius: .ledgerCardLarge))
    }
    .padding()
    .background(Color.black)
}
#endif

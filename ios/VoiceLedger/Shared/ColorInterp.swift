import SwiftUI
import UIKit

extension Color {
    /// 在 self 和 other 之间线性插值 RGBA。amount ∈ [0, 1] (越界会 clamp)。
    /// 用 UIColor 提取真实 RGBA 做 lerp, 避免 SwiftUI Color 只保留描述性色标导致插值失准。
    func blended(with other: Color, amount: Double) -> Color {
        let t = max(0, min(1, amount))
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        UIColor(self).getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        UIColor(other).getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return Color(
            red: Double(r1 + (r2 - r1) * CGFloat(t)),
            green: Double(g1 + (g2 - g1) * CGFloat(t)),
            blue: Double(b1 + (b2 - b1) * CGFloat(t)),
            opacity: Double(a1 + (a2 - a1) * CGFloat(t))
        )
    }
}

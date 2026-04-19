// M6 R1: 把 Category.iconName / iconColor 字符串解析为 SF Symbol 和 SwiftUI Color。
// Spec: §2.2 + §3.2

import SwiftUI
import LedgerKit
import struct LedgerKit.Category   // disambiguate vs ObjC Category

enum SFSymbolCategory {

    /// 返回 SF Symbol 名称；优先 category.iconName，缺省按 kind 回退。
    static func symbol(for category: Category) -> String {
        if let name = category.iconName, !name.isEmpty {
            return name
        }
        switch category.kind {
        case .expense:  return "minus.circle"
        case .income:   return "plus.circle"
        }
    }

    /// 返回 icon 背景 tint 颜色；优先 category.iconColor，缺省 gray。
    static func color(for category: Category) -> Color {
        color(named: category.iconColor)
    }

    /// 字符串颜色名 → SwiftUI Color。支持 spec §2.2 允许的 13 种 + fallback gray。
    static func color(named name: String?) -> Color {
        switch name {
        case "red":    return .red
        case "orange": return .orange
        case "yellow": return .yellow
        case "green":  return .green
        case "mint":   return .mint
        case "teal":   return .teal
        case "cyan":   return .cyan
        case "blue":   return .blue
        case "indigo": return .indigo
        case "purple": return .purple
        case "pink":   return .pink
        case "brown":  return .brown
        case "gray":   return .gray
        default:       return .gray   // nil 或未知字符串
        }
    }
}

#if DEBUG
#Preview("SFSymbolCategory · 样例") {
    let samples: [(String, String, String)] = [
        ("fork.knife", "餐饮", "orange"),
        ("car.fill", "交通", "blue"),
        ("bag.fill", "购物", "pink"),
        ("house.fill", "居住", "indigo"),
        ("cross.case.fill", "医疗", "red"),
        ("chart.line.uptrend.xyaxis", "投资收益", "green"),
        ("dollarsign.circle.fill", "工资", "green"),
    ]
    VStack(spacing: 10) {
        ForEach(samples, id: \.0) { (icon, label, colorName) in
            HStack(spacing: 12) {
                let c = SFSymbolCategory.color(named: colorName)
                RoundedRectangle(cornerRadius: .ledgerCardSmall)
                    .fill(c.opacity(0.15))
                    .overlay(Image(systemName: icon).foregroundStyle(c))
                    .frame(width: 36, height: 36)
                VStack(alignment: .leading) {
                    Text(label).font(.ledgerBody).foregroundStyle(.white)
                    Text(icon).font(.ledgerLabel).foregroundStyle(Color.ledgerTextTertiary)
                }
                Spacer()
                Text(colorName).font(.ledgerLabel).foregroundStyle(c)
            }
        }
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.ledgerBase)
}
#endif

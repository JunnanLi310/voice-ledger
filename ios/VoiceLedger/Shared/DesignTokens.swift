// M6 R1: 视觉 token 单点源头，所有新 UI 优先引用此处常量而不是硬编码。
// Spec: docs/superpowers/specs/2026-04-17-voice-ledger-ui-polish-design.md §2

import SwiftUI

// MARK: - Colors

extension Color {
    /// OLED 纯黑底色，整个 App 的 base background
    static let ledgerBase = Color(red: 0.0, green: 0.0, blue: 0.0)

    /// 提升层（卡片、sheet 背景）—— iOS systemGray6 dark 值
    static let ledgerElevated = Color(red: 0.11, green: 0.11, blue: 0.12)

    /// 主 accent —— 涨红同色（中国金融 convention）
    static let ledgerAccent = Color(red: 239.0/255, green: 68.0/255, blue: 68.0/255)

    /// 价格涨 / 市值上涨（中国 convention = 红）
    static let ledgerUp = Color(red: 239.0/255, green: 68.0/255, blue: 68.0/255)

    /// 价格跌 / 市值下跌（中国 convention = 绿）
    static let ledgerDown = Color(red: 74.0/255, green: 222.0/255, blue: 128.0/255)

    /// 细线 / 分隔线
    static let ledgerHairline = Color.white.opacity(0.08)

    /// 次文本
    static let ledgerTextSecondary = Color.white.opacity(0.55)

    /// 更次级的轴线 / 注释
    static let ledgerTextTertiary = Color.white.opacity(0.35)
}

// MARK: - Corner Radii

extension CGFloat {
    /// 小卡片圆角（tag / chip）
    static let ledgerCardSmall: CGFloat = 12
    /// 标准卡片圆角（持仓行、记录行、账户卡）
    static let ledgerCard: CGFloat = 16
    /// 大卡片圆角（hero 卡、empty state illustration 容器）
    static let ledgerCardLarge: CGFloat = 20
    /// Bottom sheet 圆角
    static let ledgerSheet: CGFloat = 30
}

// MARK: - Typography

extension Font {
    /// Hero 金额（42pt bold display，用于 HomeView 总资产）
    static let ledgerHero = Font.system(size: 42, weight: .bold, design: .default)

    /// AccountDetail hero 市值（SF Mono 变体）
    static let ledgerHeroMono = Font.system(size: 38, weight: .bold, design: .monospaced)

    /// 页面 / section 大标题（22pt bold）
    static let ledgerTitle = Font.system(size: 22, weight: .bold)

    /// 列表主文本（15pt semibold）
    static let ledgerBody = Font.system(size: 15, weight: .semibold)

    /// Meta / secondary 标签（11pt medium, secondary color）
    static let ledgerLabel = Font.system(size: 11, weight: .medium)

    /// 数字 / 股票代码（SF Mono + tabular nums）
    static let ledgerMono = Font.system(size: 14, weight: .semibold, design: .monospaced)
}

// MARK: - Editorial Finance Redesign (2026-04-18)

extension Font {
    /// Editorial hero 金额（New York serif · 46pt bold · tabular）。
    /// 用于 CategoriesView / AccountsView / ManualEntryView hero 金额。
    static let ledgerSerif = Font.system(size: 46, weight: .bold, design: .serif)
        .monospacedDigit()

    /// Editorial hero 副（serif · 32pt · Settings hero 值 "Online"）。
    static let ledgerSerifSmall = Font.system(size: 32, weight: .bold, design: .serif)

    /// ManualEntry 的巨型金额输入（serif · 76pt · semibold）。
    static let ledgerAmountInput = Font.system(size: 76, weight: .semibold, design: .serif)
        .monospacedDigit()

    /// Section / caption 小标签（10pt · medium）。
    /// 跨页复用，通常配合 `.tracking(.ledgerCaptionTracking)` + `.textCase(.uppercase)`。
    static let ledgerCaption = Font.system(size: 10, weight: .medium, design: .default)

    /// Settings input row 的 mono value（14pt SF Mono · medium · tabular）。
    static let ledgerInputValue = Font.system(size: 14, weight: .medium, design: .monospaced)
        .monospacedDigit()
}

extension Color {
    /// SettingsView 在线状态点 / glow（与 `ledgerDown` 同色值，但语义不同——避免复用）。
    static let ledgerConnected = Color(red: 74.0/255, green: 222.0/255, blue: 128.0/255)

    /// 输入 row / inset grouped 卡片背景。
    static let ledgerInputCard = Color.white.opacity(0.04)
}

extension CGFloat {
    /// Editorial 行距（inset grouped list 行内垂直 padding）。
    static let ledgerRowPadding: CGFloat = 18

    /// Caption tracking（ledgerCaption 专用）。
    static let ledgerCaptionTracking: CGFloat = 1.6
}

#if DEBUG
#Preview("DesignTokens · Colors") {
    VStack(spacing: 16) {
        HStack(spacing: 8) {
            ForEach([
                ("base", Color.ledgerBase),
                ("elev", Color.ledgerElevated),
                ("accent", Color.ledgerAccent),
                ("up", Color.ledgerUp),
                ("down", Color.ledgerDown),
            ], id: \.0) { name, color in
                VStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: .ledgerCard)
                        .fill(color)
                        .frame(height: 52)
                        .overlay(RoundedRectangle(cornerRadius: .ledgerCard).stroke(Color.ledgerHairline))
                    Text(name).font(.ledgerLabel).foregroundStyle(.white.opacity(0.7))
                }
            }
        }

        VStack(alignment: .leading, spacing: 10) {
            Text("¥284,519.30").font(.ledgerHero).foregroundStyle(.white)
            Text("¥218,004.22").font(.ledgerHeroMono).foregroundStyle(.white)
            Text("账户").font(.ledgerTitle).foregroundStyle(.white)
            Text("招行储蓄 · CNY").font(.ledgerBody).foregroundStyle(.white)
            Text("SECONDARY").font(.ledgerLabel).foregroundStyle(Color.ledgerTextSecondary)
            Text("$192.04  +1.24%").font(.ledgerMono).foregroundStyle(Color.ledgerUp).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.ledgerBase)
}
#endif

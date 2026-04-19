// Editorial Finance Redesign (2026-04-18): 可复用 hero 区块
// spec §4.1
// 用于 CategoriesView / AccountsView / PendingReviewView / FXView 顶部。

import SwiftUI

struct HeroStatCard: View {
    let caption: String        // "本月 · 分类分布" / "总资产 · CNY"
    let value: String          // "2,848 ¥" / "284,519 ¥"（货币符号后缀，和 MoneyFormatter 一致）
    let mainMeta: String       // "21 笔 · 8 个分类"
    var delta: String? = nil   // "↑ 1,240 ¥"
    var deltaTint: Color = .ledgerUp

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(caption)
                .font(.ledgerCaption)
                .tracking(.ledgerCaptionTracking)
                .textCase(.uppercase)
                .foregroundStyle(Color.ledgerTextTertiary)

            Text(value)
                .font(.ledgerSerif)
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            HStack(spacing: 6) {
                Text(mainMeta)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.ledgerTextSecondary)
                if let delta {
                    Text(delta)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(deltaTint)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, 4)
        .padding(.bottom, 22)
    }
}

#if DEBUG
#Preview("HeroStatCard") {
    VStack(alignment: .leading, spacing: 0) {
        HeroStatCard(
            caption: "本月 · 支出分布",
            value: "2,848 ¥",
            mainMeta: "21 笔 · 8 个分类",
            delta: "↑ 12%"
        )
        HeroStatCard(
            caption: "总资产 · CNY",
            value: "284,519 ¥",
            mainMeta: "5 个账户 · 2 种货币",
            delta: "↑ 1,240 ¥"
        )
        HeroStatCard(
            caption: "待人工确认",
            value: "3 笔",
            mainMeta: "LLM 不确定账户 / 币种 / 金额",
            delta: nil
        )
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .padding(.top, 40)
    .background(Color.ledgerBase)
    .preferredColorScheme(.dark)
}
#endif

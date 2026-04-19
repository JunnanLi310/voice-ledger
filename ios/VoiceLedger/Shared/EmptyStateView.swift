// M6 R1: 4 个空状态场景复用的共享组件。
// Spec: §7
//
// 用法：
//   EmptyStateView(
//     symbol: "building.columns",
//     title: "还没有账户",
//     message: "先加一个账户——……",
//     primary: .init("添加第一个账户", systemImage: "plus") { showAddSheet = true },
//     secondary: .init("了解账户类型") { openHelp() }
//   )

import SwiftUI
import UIKit

struct EmptyStateView: View {

    struct CTA {
        let label: String
        let systemImage: String?
        let action: () -> Void

        init(_ label: String, systemImage: String? = nil, action: @escaping () -> Void) {
            self.label = label
            self.systemImage = systemImage
            self.action = action
        }
    }

    let symbol: String
    let title: String
    let message: String
    var primary: CTA? = nil
    var secondary: CTA? = nil

    var body: some View {
        VStack(spacing: 0) {
            illustration
                .padding(.bottom, 24)

            Text(title)
                .font(.ledgerTitle)
                .foregroundStyle(.white)
                .padding(.bottom, 10)

            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.ledgerTextSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 240)
                .padding(.bottom, 24)

            if let p = primary {
                primaryButton(for: p)
            }

            if let s = secondary {
                secondaryLink(for: s)
                    .padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var illustration: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 36, style: .continuous)
                .fill(Color.white.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 36, style: .continuous)
                        .stroke(Color.ledgerHairline, lineWidth: 0.5)
                )
            RadialGradient(
                colors: [Color.ledgerAccent.opacity(0.12), .clear],
                center: .center,
                startRadius: 10,
                endRadius: 90
            )
            Image(systemName: symbol)
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(Color.ledgerAccent.opacity(0.85))
        }
        .frame(width: 120, height: 120)
    }

    private func primaryButton(for cta: CTA) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            cta.action()
        } label: {
            HStack(spacing: 8) {
                if let sym = cta.systemImage {
                    Image(systemName: sym)
                }
                Text(cta.label)
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .frame(height: 44)
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 239.0/255, green: 68.0/255, blue: 68.0/255),
                        Color(red: 185.0/255, green: 28.0/255, blue: 28.0/255),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .clipShape(Capsule())
            .shadow(color: Color.ledgerAccent.opacity(0.35), radius: 20, y: 6)
        }
    }

    private func secondaryLink(for cta: CTA) -> some View {
        Button(action: cta.action) {
            HStack(spacing: 4) {
                Text(cta.label)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.ledgerTextSecondary)
        }
    }
}

#if DEBUG
#Preview("EmptyState · 账户首装") {
    EmptyStateView(
        symbol: "building.columns",
        title: "还没有账户",
        message: "先加一个账户——现金、银行卡、信用卡、投资账户都可以。之后就能开始记账了。",
        primary: .init("添加第一个账户", systemImage: "plus") { },
        secondary: .init("了解账户类型") { }
    )
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.ledgerBase)
}

#Preview("EmptyState · 今日无记录") {
    EmptyStateView(
        symbol: "mic.fill",
        title: "今天还没有记录",
        message: "长按首页的 mic 按钮说一句话，比如\"在星巴克花了35\"，自动记入。",
        primary: .init("说一句记账", systemImage: "mic.fill") { },
        secondary: .init("手动添加一笔") { }
    )
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.ledgerBase)
}

#Preview("EmptyState · 持仓空") {
    EmptyStateView(
        symbol: "chart.line.uptrend.xyaxis",
        title: "还没有持仓",
        message: "语音说 \"AAPL 买 5 股 192 块\"，或点按钮手动买入。",
        primary: .init("买入第一笔", systemImage: "plus") { }
    )
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.ledgerBase)
}

#Preview("EmptyState · 待审核清零") {
    EmptyStateView(
        symbol: "checkmark.circle",
        title: "全部清零",
        message: "没有需要人工确认的记录。LLM 不确定时会放到这里等你补齐。",
        secondary: .init("查看最近失败的原因") { }
    )
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.ledgerBase)
}
#endif

// Editorial Finance Redesign (2026-04-18): 跨页复用 section 小标签
// spec §4.8

import SwiftUI

struct SectionLabel: View {
    let text: String
    var trailing: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text)
                .font(.ledgerCaption)
                .tracking(.ledgerCaptionTracking)
                .textCase(.uppercase)
                .foregroundStyle(Color.ledgerTextTertiary)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.ledgerInputValue)
                    .foregroundStyle(Color.ledgerTextSecondary)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 22)
        .padding(.bottom, 10)
    }
}

#if DEBUG
#Preview("SectionLabel") {
    VStack(alignment: .leading, spacing: 0) {
        SectionLabel(text: "后端")
        SectionLabel(text: "人民币", trailing: "CNY · ¥246,818")
        SectionLabel(text: "数据")
        SectionLabel(text: "美元 · 投资", trailing: "USD · ≈ ¥37,701")
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.ledgerBase)
    .preferredColorScheme(.dark)
}
#endif

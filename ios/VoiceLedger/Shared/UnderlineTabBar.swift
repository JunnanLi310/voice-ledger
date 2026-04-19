// Editorial Finance Redesign (2026-04-18): Apple TV 风下划线 tab
// spec §4.4
// 替代 iOS Picker(.segmented)。active 项底下 1.5pt tint 线 + white 文字。

import SwiftUI

struct UnderlineTabBar<T: Hashable>: View {
    @Binding var selection: T
    let options: [(value: T, label: String)]
    var tint: Color = .ledgerAccent

    @Namespace private var underlineNamespace

    var body: some View {
        HStack(spacing: 28) {
            ForEach(options.indices, id: \.self) { idx in
                let opt = options[idx]
                let active = opt.value == selection
                Button {
                    withAnimation(.bouncy) { selection = opt.value }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    VStack(spacing: 6) {
                        Text(opt.label)
                            .font(.system(size: 14, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? Color.white : Color.ledgerTextTertiary)
                            .tracking(-0.2)
                        if active {
                            Rectangle()
                                .fill(tint)
                                .frame(height: 1.5)
                                .matchedGeometryEffect(id: "ul", in: underlineNamespace)
                        } else {
                            Rectangle()
                                .fill(Color.clear)
                                .frame(height: 1.5)
                        }
                    }
                    .fixedSize()
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
    }
}

#if DEBUG
private enum _PreviewKind: Hashable { case expense, income, transfer }

#Preview("UnderlineTabBar") {
    struct Demo: View {
        @State private var kind: _PreviewKind = .expense
        var body: some View {
            VStack(spacing: 24) {
                UnderlineTabBar(
                    selection: $kind,
                    options: [
                        (.expense, "支出"),
                        (.income, "收入"),
                        (.transfer, "转账"),
                    ]
                )
                Text("selected: \(String(describing: kind))")
                    .foregroundStyle(.white.opacity(0.6))
                    .font(.caption)
            }
            .padding(.top, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.ledgerBase)
        }
    }
    return Demo().preferredColorScheme(.dark)
}
#endif

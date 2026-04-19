// Editorial Finance Redesign (2026-04-18): uppercase caption + mono value 输入 row
// spec §4.7
// 用在 SettingsView / AccountFormView / CategoryFormView，替代 Form + TextField。

import SwiftUI

struct InputRowCard: View {
    let label: String
    @Binding var text: String
    var keyboardType: UIKeyboardType = .default
    var secure: Bool = false
    var mono: Bool = true
    var placeholder: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.ledgerCaption)
                .tracking(.ledgerCaptionTracking)
                .textCase(.uppercase)
                .foregroundStyle(Color.ledgerTextTertiary)
            Group {
                if secure {
                    SecureField(placeholder, text: $text)
                } else {
                    TextField(placeholder, text: $text)
                        .keyboardType(keyboardType)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .font(mono ? .ledgerInputValue : .system(size: 14))
            .foregroundStyle(.white)
            .tint(.ledgerAccent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

#if DEBUG
#Preview("InputRowCard in InsetGroupedCard") {
    struct Demo: View {
        @State private var url = "http://192.0.2.1:8000"
        @State private var token = "your-auth-token"
        @State private var name = ""
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                SectionLabel(text: "后端")
                InsetGroupedCard {
                    InputRowCard(label: "Mac 地址", text: $url, keyboardType: .URL)
                    InsetGroupedDivider(insetLeading: 16)
                    InputRowCard(label: "鉴权 Token", text: $token, secure: true)
                }
                SectionLabel(text: "账户")
                InsetGroupedCard {
                    InputRowCard(label: "账户名", text: $name, mono: false, placeholder: "例如：支付宝")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 20)
            .background(Color.ledgerBase)
        }
    }
    return Demo().preferredColorScheme(.dark)
}
#endif

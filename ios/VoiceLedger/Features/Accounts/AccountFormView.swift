// Editorial Finance Redesign (2026-04-18): spec §5.6

import SwiftUI
import LedgerKit

struct AccountFormView: View {
    @Bindable var vm: AccountsViewModel
    let onDismiss: () -> Void

    @State private var name: String = ""
    @State private var type: AccountType = .payment
    @State private var currency: Currency = .cny
    @State private var initialBalance: String = "0"
    @State private var submitting = false

    var body: some View {
        ZStack(alignment: .top) {
            Color.ledgerBase.ignoresSafeArea()
            AccentAmbientGlow(tint: .ledgerAccent)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    sheetHeader
                    Text("新账户")
                        .font(.ledgerSerifSmall)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 24)
                        .padding(.top, 4)
                        .padding(.bottom, 6)

                    SectionLabel(text: "名称")
                    InsetGroupedCard {
                        InputRowCard(label: "账户名", text: $name, mono: false,
                                     placeholder: "例：支付宝 / 招行储蓄 / 富途证券")
                    }

                    SectionLabel(text: "类型")
                    ScrollView(.horizontal, showsIndicators: false) {
                        UnderlineTabBar(
                            selection: $type,
                            options: [
                                (.cash, "现金"),
                                (.bank, "银行卡"),
                                (.payment, "支付"),
                                (.credit, "信用卡"),
                                (.investment, "投资"),
                                (.metal, "贵金属"),
                            ]
                        )
                    }
                    .padding(.bottom, 14)

                    SectionLabel(text: "币种")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Currency.allCases, id: \.self) { c in
                                Button {
                                    withAnimation(.bouncy) { currency = c }
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                } label: {
                                    Text(c.rawValue)
                                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                                        .foregroundStyle(currency == c ? Color.ledgerAccent : Color.ledgerTextSecondary)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(
                                            Capsule()
                                                .fill(currency == c
                                                      ? Color.ledgerAccent.opacity(0.15)
                                                      : Color.white.opacity(0.05))
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 22)
                    }

                    if type != .metal {
                        SectionLabel(text: "初始余额")
                        InsetGroupedCard {
                            InputRowCard(label: currency.rawValue,
                                         text: $initialBalance,
                                         keyboardType: .decimalPad)
                        }
                    }

                    if type == .investment {
                        // M8 ⑥: 投资账户必给一段提示——首次买入扣现金,空账户会变负数
                        VStack(alignment: .leading, spacing: 4) {
                            Text("投资账户提示")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.ledgerAccent)
                                .textCase(.uppercase)
                                .tracking(0.6)
                            Text("买入会扣账户现金。先用「转账」从其他账户（如招商）拨入再下单，否则余额会变负。" +
                                 (currency == .cny
                                  ? "买港股 / 美股时建议非 CNY 账户。"
                                  : "买入金额会按实时汇率折算到 \(currency.rawValue)。"))
                                .font(.system(size: 11))
                                .foregroundStyle(Color.ledgerTextSecondary)
                                .lineSpacing(2)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.ledgerAccent.opacity(0.08))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(Color.ledgerAccent.opacity(0.3), lineWidth: 0.5)
                                )
                        )
                        .padding(.horizontal, 24)
                        .padding(.top, 12)
                    } else if type == .metal {
                        // M8 ⑦ revised: 贵金属账户独立——只持有黄金（AU99.99 现货）
                        VStack(alignment: .leading, spacing: 4) {
                            Text("贵金属账户提示")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color(red: 0.93, green: 0.75, blue: 0.27))
                                .textCase(.uppercase)
                                .tracking(0.6)
                            Text("用于持有上海黄金交易所 AU99.99 现货（单位：克）。账户价值 = 克数 × 最新金价,不承载 CNY 现金流。买入/卖出时必须选一个现金账户(支付宝/银行/现金)付款或收款。")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.ledgerTextSecondary)
                                .lineSpacing(2)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(red: 0.93, green: 0.75, blue: 0.27).opacity(0.10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(Color(red: 0.93, green: 0.75, blue: 0.27).opacity(0.4), lineWidth: 0.5)
                                )
                        )
                        .padding(.horizontal, 24)
                        .padding(.top, 12)
                    }

                    if let err = vm.lastError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(.horizontal, 24)
                            .padding(.top, 12)
                    }

                    Color.clear.frame(height: 40)
                }
                .padding(.top, 10)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var sheetHeader: some View {
        HStack {
            Button("取消") { onDismiss() }
                .font(.system(size: 16))
                .foregroundStyle(Color.ledgerTextSecondary)
            Spacer()
            Button(submitting ? "..." : "创建") { submit() }
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(submitting || name.trimmingCharacters(in: .whitespaces).isEmpty
                                 ? Color.ledgerAccent.opacity(0.3)
                                 : Color.ledgerAccent)
                .disabled(submitting || name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func submit() {
        submitting = true
        Task {
            // metal 账户强制 initial_balance = 0 (服务端也校验, 但先在 UI 层去掉非零值避免
            // 用户切换过 type 后残留老输入)
            let balance = (type == .metal) ? 0 : (Double(initialBalance) ?? 0)
            let ok = await vm.create(name: name, type: type, currency: currency, initialBalance: balance)
            submitting = false
            if ok { onDismiss() }
        }
    }
}

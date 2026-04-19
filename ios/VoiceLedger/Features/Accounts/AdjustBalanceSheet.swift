// M11 balance-adjust (2026-04-18): AccountDetailView "…" 菜单进入。
// 用户输入目标余额, LedgerClient.adjustBalance 发 POST, server 原子计算
// diff 并插一条 "余额调整" entry。Editorial Finance 视觉。

import SwiftUI
import LedgerKit

struct AdjustBalanceSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    let account: Account
    /// 调用方回调 (updatedAccount, newEntry?) — newEntry 为 nil 当 diff==0。
    let onDone: (Account, Entry?) -> Void

    @State private var targetText: String = ""
    @State private var note: String = ""
    @State private var submitting: Bool = false
    @State private var errorMsg: String?

    // MARK: - Computed

    private var currentCash: Double {
        (try? env.store.balance(accountId: account.id)) ?? 0
    }

    private var targetValue: Double? {
        let cleaned = targetText
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespaces)
        return Double(cleaned)
    }

    private var diff: Double? {
        guard let t = targetValue else { return nil }
        return t - currentCash
    }

    private var canSubmit: Bool {
        guard let d = diff else { return false }
        return abs(d) > 1e-9 && !submitting && env.client != nil
    }

    // MARK: - Body

    var body: some View {
        ZStack(alignment: .top) {
            Color.ledgerBase.ignoresSafeArea()
            AccentAmbientGlow(tint: .ledgerAccent)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header

                    Text("调整余额")
                        .font(.ledgerSerifSmall)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 24)
                        .padding(.top, 4)
                        .padding(.bottom, 6)

                    currentSection
                    targetSection
                    diffPreview
                    noteSection

                    submitButton

                    if let msg = errorMsg {
                        Text(msg)
                            .font(.system(size: 13))
                            .foregroundStyle(Color.ledgerDown)
                            .padding(.horizontal, 24)
                            .padding(.top, 8)
                    }

                    Color.clear.frame(height: 24)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Sections

    private var header: some View {
        HStack {
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.ledgerTextSecondary)
                    .padding(10)
                    .background(Circle().fill(Color.white.opacity(0.06)))
            }
            .padding(.trailing, 20)
            .padding(.top, 14)
        }
    }

    private var currentSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(text: "当前可用 · \(account.currency.rawValue)")
            InsetGroupedCard {
                HStack {
                    Text(MoneyFormatter.format(currentCash, currency: account.currency))
                        .font(.system(size: 17, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                    Spacer()
                    Text(account.name)
                        .font(.ledgerLabel)
                        .foregroundStyle(Color.ledgerTextTertiary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
        }
    }

    private var targetSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(text: "目标余额 · \(account.currency.rawValue)")
            InsetGroupedCard {
                InputRowCard(
                    label: "目标",
                    text: $targetText,
                    keyboardType: .decimalPad,
                    mono: true,
                    placeholder: "例如 1200.00"
                )
            }
        }
    }

    @ViewBuilder
    private var diffPreview: some View {
        if let d = diff {
            let color: Color = d > 1e-9 ? .ledgerUp : (d < -1e-9 ? .ledgerDown : .ledgerTextTertiary)
            let sign = d > 1e-9 ? "+" : (d < -1e-9 ? "−" : "")
            let amt = MoneyFormatter.format(abs(d), currency: account.currency)
            let tail: String = {
                if d > 1e-9       { return " · 记为 \"余额调整\" 收入" }
                else if d < -1e-9 { return " · 记为 \"余额调整\" 支出" }
                else              { return " · 无变化, 不产生记录" }
            }()
            Text("\(sign)\(amt)\(tail)")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(color)
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 4)
        }
    }

    private var noteSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(text: "备注 (可选)")
            InsetGroupedCard {
                InputRowCard(
                    label: "备注",
                    text: $note,
                    mono: false,
                    placeholder: "例:券商利息 / 对账差异"
                )
            }
        }
    }

    private var submitButton: some View {
        Button {
            Task { await submit() }
        } label: {
            HStack(spacing: 8) {
                if submitting {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.black)
                }
                Text(submitting ? "提交中" : "确认调整")
                    .font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                Capsule().fill(canSubmit ? Color.ledgerAccent : Color.white.opacity(0.12))
            )
        }
        .buttonStyle(.plain)
        .disabled(!canSubmit)
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }

    // MARK: - Submit

    @MainActor
    private func submit() async {
        guard let target = targetValue, let client = env.client else { return }
        submitting = true
        errorMsg = nil
        defer { submitting = false }

        do {
            let resp = try await client.adjustBalance(
                accountId: account.id,
                target: target,
                note: note.isEmpty ? nil : note
            )
            onDone(resp.account, resp.entryCreated)
            dismiss()
        } catch LedgerClientError.notFound {
            errorMsg = "账户不存在, 请刷新列表"
        } catch LedgerClientError.server(let status, let body) {
            errorMsg = "服务端错误 \(status): \(body.prefix(80))"
        } catch LedgerClientError.transport {
            errorMsg = "未连接后端, 请稍后重试"
        } catch {
            errorMsg = "提交失败: \(error.localizedDescription)"
        }
    }
}

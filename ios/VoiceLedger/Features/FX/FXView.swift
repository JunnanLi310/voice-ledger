// Editorial Finance Redesign (2026-04-18): spec §5.8

import SwiftUI
import LedgerKit

struct FXView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var vm: FXViewModel?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.ledgerBase.ignoresSafeArea()
                if let vm {
                    FXContent(vm: vm)
                }
            }
            .preferredColorScheme(.dark)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("汇率")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.white)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            if let client = env.client {
                                _ = try? await client.refreshFXRates()
                            }
                            await vm?.loadLatest()
                            await vm?.loadTrends(days: 7)
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                }
            }
        }
        .task {
            if vm == nil { vm = FXViewModel(env: env) }
            await vm?.loadLatest()
            await vm?.loadTrends(days: 7)
        }
    }
}

private struct FXContent: View {
    @Environment(AppEnvironment.self) private var env
    @Bindable var vm: FXViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HeroStatCard(
                    caption: "6 种货币 · 基准 CNY",
                    value: heroValue,
                    mainMeta: heroMeta
                )

                InsetGroupedCard {
                    ForEach(Array(vm.items.enumerated()), id: \.element.quote) { idx, item in
                        if idx > 0 { InsetGroupedDivider(insetLeading: 56) }
                        FXRow(
                            currency: item.quote,
                            rate: item.rate,
                            trend: vm.trends[item.quote] ?? [],
                            fetchedAt: item.fetchedAt
                        )
                    }
                }

                if let err = vm.lastError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 28)
                        .padding(.top, 10)
                }

                Text("数据来源：Frankfurter（欧央行）· 下滑刷新拉最新")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.ledgerTextTertiary)
                    .padding(.horizontal, 28)
                    .padding(.top, 18)

                Color.clear.frame(height: 40)
            }
            .padding(.top, 8)
        }
        .refreshable {
            if let client = env.client {
                _ = try? await client.refreshFXRates()
            }
            await vm.loadLatest()
            await vm.loadTrends(days: 7)
        }
    }

    private var heroValue: String {
        guard !vm.items.isEmpty else { return "—" }
        let best = vm.items
            .filter { $0.rate != nil }
            .max { lhs, rhs in
                let lt = vm.trends[lhs.quote]?.last?.rate ?? 0
                let lf = vm.trends[lhs.quote]?.first?.rate ?? 0
                let rt = vm.trends[rhs.quote]?.last?.rate ?? 0
                let rf = vm.trends[rhs.quote]?.first?.rate ?? 0
                return (lt - lf) < (rt - rf)
            }
        return best?.quote.rawValue ?? "—"
    }

    private var heroMeta: String {
        let n = vm.items.count
        let fresh = vm.items.filter {
            guard let ts = $0.fetchedAt else { return false }
            return Int(Date().timeIntervalSince1970) - ts < 86400
        }.count
        return "\(fresh) / \(n) 在最新 24 小时内刷新"
    }
}

private struct FXRow: View {
    let currency: Currency
    let rate: Double?
    let trend: [FXTrendSample]
    let fetchedAt: Int?

    var body: some View {
        HStack(spacing: 14) {
            OutlineGlyphBubble(
                systemName: glyph(for: currency),
                tint: tint(for: currency)
            )
            VStack(alignment: .leading, spacing: 2) {
                Text("1 \(currency.rawValue)")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white)
                Text(fetchedText)
                    .font(.ledgerCaption)
                    .tracking(0.8)
                    .textCase(.uppercase)
                    .foregroundStyle(Color.ledgerTextTertiary)
            }
            Spacer()
            if trend.count >= 2 {
                Sparkline(values: trend.map(\.rate), useTrendColor: true, showArea: false, showEndDot: false)
                    .frame(width: 56, height: 22)
            }
            VStack(alignment: .trailing, spacing: 2) {
                Text(rateText)
                    .font(.ledgerMono)
                    .foregroundStyle(.white)
                if trend.count >= 2,
                   let first = trend.first?.rate,
                   let last = trend.last?.rate,
                   first > 0 {
                    let delta = last - first
                    let pct = (delta / first) * 100
                    Text(String(format: "%+.2f%%", pct))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(delta >= 0 ? Color.ledgerUp : Color.ledgerDown)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, .ledgerRowPadding)
    }

    private var rateText: String {
        if let r = rate { return String(format: "%.4f ¥", r) }
        return "—"
    }

    private var fetchedText: String {
        guard let ts = fetchedAt else { return "无数据" }
        let interval = Int(Date().timeIntervalSince1970) - ts
        if interval < 3600 { return "\(interval / 60) min ago" }
        if interval < 86400 { return "\(interval / 3600) h ago" }
        return "\(interval / 86400) d ago"
    }

    private func glyph(for c: Currency) -> String {
        switch c {
        case .cny: return "yensign.circle.fill"
        case .usd: return "dollarsign.circle"
        case .eur: return "eurosign.circle"
        case .jpy: return "yensign.circle"
        case .hkd: return "dollarsign.square"
        case .sgd: return "s.square"
        case .krw: return "wonsign.circle"
        }
    }

    private func tint(for c: Currency) -> Color {
        switch c {
        case .cny: return .red
        case .usd: return .green
        case .eur: return .blue
        case .jpy: return .pink
        case .hkd: return .orange
        case .sgd: return .teal
        case .krw: return .purple
        }
    }
}

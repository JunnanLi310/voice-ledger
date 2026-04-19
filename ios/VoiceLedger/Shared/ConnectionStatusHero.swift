// Editorial Finance Redesign (2026-04-18): Bloomberg 风 Settings 连接状态 hero
// spec §4.6

import SwiftUI

/// SettingsView 用的 hero 状态。与 SettingsViewModel.ConnectionState 语义对齐。
enum ConnectionHeroState {
    case unknown
    case testing
    case online(version: String)
    case offline(reason: String)
}

struct ConnectionStatusHero: View {
    let state: ConnectionHeroState
    let host: String
    let latencyMs: Int?
    let lastSync: Date?
    let queueCount: Int
    var onRefresh: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("后端连接")
                    .font(.ledgerCaption)
                    .tracking(.ledgerCaptionTracking)
                    .textCase(.uppercase)
                    .foregroundStyle(Color.ledgerTextTertiary)
                Spacer()
                Text(topRightLine)
                    .font(.ledgerInputValue)
                    .foregroundStyle(Color.ledgerTextSecondary)
            }

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(headlineText)
                    .font(.ledgerSerifSmall)
                    .foregroundStyle(headlineColor)
                PulseDot(color: dotColor, pulsing: isPulsing)
                    .offset(y: -4)
                Spacer()
                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 12)

            Divider().background(Color.ledgerHairline).padding(.top, 16)

            HStack(alignment: .top, spacing: 10) {
                StatCell(key: "Latency", value: latencyText)
                StatCell(key: "Last Sync", value: lastSyncText)
                StatCell(key: "Queue", value: "\(queueCount) 条")
            }
            .padding(.top, 14)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [gradientColor.opacity(0.06), Color.white.opacity(0.02)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(gradientColor.opacity(0.15), lineWidth: 0.5)
                )
        )
        .padding(.horizontal, 20)
    }

    // MARK: - Helpers

    private var topRightLine: String {
        switch state {
        case .online(let version): return "v\(version) · \(host)"
        case .offline: return host
        case .testing: return "测试中…"
        case .unknown: return host
        }
    }

    private var headlineText: String {
        switch state {
        case .unknown: return "Unknown"
        case .testing: return "Testing"
        case .online: return "Online"
        case .offline: return "Offline"
        }
    }

    private var headlineColor: Color {
        switch state {
        case .online: return .ledgerConnected
        case .offline: return .orange
        case .testing: return .yellow
        case .unknown: return Color.ledgerTextSecondary
        }
    }

    private var dotColor: Color { headlineColor }

    private var isPulsing: Bool {
        if case .online = state { return true }
        return false
    }

    private var gradientColor: Color {
        switch state {
        case .online: return .ledgerConnected
        case .offline: return .orange
        case .testing: return .yellow
        case .unknown: return .white
        }
    }

    private var latencyText: String {
        if let ms = latencyMs { return "\(ms)ms" }
        return "—"
    }

    private var lastSyncText: String {
        guard let date = lastSync else { return "—" }
        let interval = Date().timeIntervalSince(date)
        if interval < 60 { return "刚刚" }
        if interval < 3600 { return "\(Int(interval / 60)) 分前" }
        if interval < 86400 { return "\(Int(interval / 3600)) 小时前" }
        return "\(Int(interval / 86400)) 天前"
    }
}

private struct StatCell: View {
    let key: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(key)
                .font(.system(size: 9, weight: .medium))
                .tracking(1.0)
                .textCase(.uppercase)
                .foregroundStyle(Color.ledgerTextTertiary)
            Text(value)
                .font(.ledgerInputValue)
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PulseDot: View {
    let color: Color
    let pulsing: Bool

    @State private var scale: CGFloat = 1
    @State private var opacity: Double = 0.3

    var body: some View {
        ZStack {
            if pulsing {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                    .scaleEffect(scale)
                    .opacity(opacity)
            }
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
        }
        .onAppear {
            guard pulsing else { return }
            withAnimation(.easeOut(duration: 2).repeatForever(autoreverses: false)) {
                scale = 2.2
                opacity = 0
            }
        }
    }
}

#if DEBUG
#Preview("ConnectionStatusHero · online") {
    VStack { Spacer(); ConnectionStatusHero(
        state: .online(version: "0.1.0"),
        host: "192.0.2.1",
        latencyMs: 48,
        lastSync: Date(),
        queueCount: 0,
        onRefresh: {}
    ); Spacer() }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.ledgerBase)
    .preferredColorScheme(.dark)
}

#Preview("ConnectionStatusHero · offline") {
    VStack { Spacer(); ConnectionStatusHero(
        state: .offline(reason: "Token 无效"),
        host: "192.0.2.1",
        latencyMs: nil,
        lastSync: Date().addingTimeInterval(-3600),
        queueCount: 3,
        onRefresh: {}
    ); Spacer() }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.ledgerBase)
    .preferredColorScheme(.dark)
}
#endif

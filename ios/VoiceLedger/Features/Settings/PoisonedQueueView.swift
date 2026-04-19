// 离线队列死信查看（M8 ③）
//
// 列出 retry_count >= LedgerStore.maxQueueRetries 的卡死条目（OfflineQueueService 不再自动 drain），
// 提供「重试」（reset retry_count → 下次 sync 重新发）和「删除」两个手动出口。

import SwiftUI
import LedgerKit

struct PoisonedQueueView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var items: [LedgerStore.QueueItem] = []
    @State private var lastError: String?
    @State private var working: String?  // 正在处理的 item id

    var body: some View {
        ZStack {
            Color.ledgerBase.ignoresSafeArea()
            AccentAmbientGlow(tint: .red)
            content
        }
        .preferredColorScheme(.dark)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Text("队列死信")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .task { reload() }
        .refreshable {
            // 重试任何 pending（可能 sync 之前 retry 完成）
            if let client = env.client {
                _ = await OfflineQueueService(env: env).drain()
                env.bumpDataVersion()
                _ = client  // suppress unused warning
            }
            reload()
        }
    }

    @ViewBuilder
    private var content: some View {
        if items.isEmpty {
            EmptyStateView(
                symbol: "checkmark.shield",
                title: "队列健康",
                message: "没有卡死的离线条目。重试 5 次仍失败的会出现在这里。"
            )
            .padding(.top, 40)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HeroStatCard(
                        caption: "卡死条目",
                        value: "\(items.count)",
                        mainMeta: "重试已达 \(LedgerStore.maxQueueRetries) 次"
                    )

                    SectionLabel(text: "明细")
                    InsetGroupedCard {
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 { InsetGroupedDivider(insetLeading: 16) }
                            PoisonedRow(
                                item: item,
                                working: working == item.id,
                                onRetry: { Task { await retry(item.id) } },
                                onDelete: { Task { await remove(item.id) } }
                            )
                        }
                    }

                    if let err = lastError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(.horizontal, 28)
                            .padding(.top, 10)
                    }

                    Color.clear.frame(height: 60)
                }
                .padding(.top, 8)
            }
        }
    }

    private func reload() {
        do {
            items = try env.store.poisonedQueueItems()
        } catch {
            lastError = "读取本地队列失败: \(error)"
        }
    }

    private func retry(_ id: String) async {
        working = id
        defer { working = nil }
        do {
            try env.store.requeue(id: id)
            // 立即触发一次 drain
            if env.client != nil {
                _ = await OfflineQueueService(env: env).drain()
                env.bumpDataVersion()
            }
            reload()
        } catch {
            lastError = "重试失败: \(error)"
        }
    }

    private func remove(_ id: String) async {
        working = id
        defer { working = nil }
        do {
            try env.store.removeFromQueue(id: id)
            reload()
        } catch {
            lastError = "删除失败: \(error)"
        }
    }
}

// MARK: - Row

private struct PoisonedRow: View {
    let item: LedgerStore.QueueItem
    let working: Bool
    let onRetry: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                OutlineGlyphBubble(
                    systemName: "exclamationmark.triangle",
                    tint: .red,
                    bubble: Color.red.opacity(0.12)
                )
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.rawText)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(3)
                    Text(timeAgo)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.ledgerTextTertiary)
                }
                Spacer()
            }

            if let err = item.lastError, !err.isEmpty {
                Text(err)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.ledgerTextSecondary)
                    .lineLimit(2)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.04))
                    )
            }

            HStack(spacing: 8) {
                Button {
                    onRetry()
                } label: {
                    Label(working ? "处理中…" : "重试", systemImage: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.ledgerConnected.opacity(0.16)))
                        .foregroundStyle(Color.ledgerConnected)
                }
                .disabled(working)

                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label("删除", systemImage: "trash")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.red.opacity(0.16)))
                        .foregroundStyle(Color.red)
                }
                .disabled(working)
                Spacer()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var timeAgo: String {
        let interval = Int(Date().timeIntervalSince1970) - item.recordedAt
        if interval < 3600 { return "\(max(1, interval / 60)) 分钟前" }
        if interval < 86400 { return "\(interval / 3600) 小时前" }
        return "\(interval / 86400) 天前"
    }
}

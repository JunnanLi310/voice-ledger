// Editorial Finance Redesign (2026-04-18): spec §5.4

import SwiftUI
import UIKit
import LedgerKit

struct SettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var vm: SettingsViewModel?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.ledgerBase.ignoresSafeArea()
                if let vm {
                    AccentAmbientGlow(tint: vm.isOnline ? .ledgerConnected : .orange)
                    SettingsContent(vm: vm)
                        .environment(env)
                }
            }
            .preferredColorScheme(.dark)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("设置")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
        }
        .onAppear {
            if vm == nil { vm = SettingsViewModel(env: env) }
        }
    }
}

private struct SettingsContent: View {
    @Bindable var vm: SettingsViewModel
    @Environment(AppEnvironment.self) private var env
    @State private var urlDebounceTask: Task<Void, Never>?
    @State private var tokenDebounceTask: Task<Void, Never>?
    @State private var exporting = false
    @State private var exportItem: CSVExportItem?
    @State private var exportError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ConnectionStatusHero(
                    state: heroState,
                    host: vm.hostFromURL,
                    latencyMs: vm.latencyMs,
                    lastSync: vm.lastSyncAt,
                    queueCount: vm.offlineQueueCount,
                    onRefresh: { Task { await vm.testConnection() } }
                )
                .padding(.top, 18)

                SectionLabel(text: "后端")
                InsetGroupedCard {
                    InputRowCard(label: "Mac 地址", text: $vm.urlText, keyboardType: .URL)
                        .onChange(of: vm.urlText) { _, _ in
                            urlDebounceTask?.cancel()
                            urlDebounceTask = Task {
                                try? await Task.sleep(nanoseconds: 500_000_000)
                                guard !Task.isCancelled else { return }
                                _ = vm.save()
                            }
                        }
                    InsetGroupedDivider(insetLeading: 16)
                    InputRowCard(label: "鉴权 Token", text: $vm.tokenText, secure: true)
                        .onChange(of: vm.tokenText) { _, _ in
                            tokenDebounceTask?.cancel()
                            tokenDebounceTask = Task {
                                try? await Task.sleep(nanoseconds: 500_000_000)
                                guard !Task.isCancelled else { return }
                                _ = vm.save()
                            }
                        }
                }

                if let err = vm.lastError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 28)
                        .padding(.top, 6)
                }

                SectionLabel(text: "数据")
                InsetGroupedCard {
                    NavigationLink { CategoriesView() } label: {
                        ActionRow(glyph: "tag", tint: .orange, title: "分类管理",
                                  showChevron: true, destructive: false)
                    }
                    .buttonStyle(.plain)
                    InsetGroupedDivider(insetLeading: 56)
                    NavigationLink { SuggestedCategoriesView() } label: {
                        ActionRow(glyph: "sparkles", tint: .yellow,
                                  title: "分类建议",
                                  showChevron: true, destructive: false)
                    }
                    .buttonStyle(.plain)
                    InsetGroupedDivider(insetLeading: 56)
                    NavigationLink { PoisonedQueueView() } label: {
                        ActionRow(glyph: "exclamationmark.triangle", tint: .red,
                                  title: "队列死信",
                                  showChevron: true, destructive: false)
                    }
                    .buttonStyle(.plain)
                    InsetGroupedDivider(insetLeading: 56)
                    Button {
                        Task { await exportCSV() }
                    } label: {
                        ActionRow(glyph: exporting ? "arrow.triangle.2.circlepath" : "square.and.arrow.up",
                                  tint: .ledgerConnected,
                                  title: exporting ? "导出中…" : "导出全部 CSV",
                                  showChevron: false,
                                  destructive: false)
                    }
                    .buttonStyle(.plain)
                    .disabled(exporting || env.client == nil)
                    InsetGroupedDivider(insetLeading: 56)
                    Button {
                        Task { await vm.seedDefaultCategories() }
                    } label: {
                        ActionRow(glyph: "arrow.counterclockwise",
                                  tint: .ledgerAccent,
                                  title: "恢复默认分类",
                                  showChevron: false,
                                  destructive: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(env.client == nil)
                }
                if let err = exportError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 28)
                        .padding(.top, 6)
                }
                if let msg = vm.seedResult {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(Color.ledgerTextTertiary)
                        .padding(.horizontal, 28)
                        .padding(.top, 6)
                }

                SectionLabel(text: "关于")
                InsetGroupedCard {
                    ActionRow(glyph: "info.circle",
                              tint: Color.white.opacity(0.6),
                              title: "版本",
                              showChevron: false,
                              destructive: false,
                              trailingDetail: "0.1.0")
                }

                Color.clear.frame(height: 60)
            }
        }
        .sheet(item: $exportItem) { item in
            ShareSheet(items: [item.url])
        }
    }

    private func exportCSV() async {
        guard let client = env.client else { return }
        exporting = true
        exportError = nil
        defer { exporting = false }
        do {
            let data = try await client.exportCsv()
            let stamp = Int(Date().timeIntervalSince1970)
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("voice-ledger-\(stamp).csv")
            try data.write(to: tmp)
            exportItem = CSVExportItem(url: tmp)
        } catch {
            exportError = "导出失败：\(error)"
        }
    }

    private var heroState: ConnectionHeroState {
        switch vm.connectionState {
        case .unknown: return .unknown
        case .testing: return .testing
        case .online(let v): return .online(version: v)
        case .offline(let r): return .offline(reason: r)
        }
    }
}

private struct CSVExportItem: Identifiable {
    let id = UUID()
    let url: URL
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

private struct ActionRow: View {
    let glyph: String
    let tint: Color
    let title: String
    var showChevron: Bool = false
    var destructive: Bool = false
    var trailingDetail: String? = nil

    var body: some View {
        HStack(spacing: 14) {
            OutlineGlyphBubble(
                systemName: glyph,
                tint: tint,
                bubble: destructive ? Color.ledgerAccent.opacity(0.1) : Color.white.opacity(0.06)
            )
            Text(title)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(destructive ? Color.ledgerAccent : .white)
            Spacer()
            if let d = trailingDetail {
                Text(d)
                    .font(.ledgerInputValue)
                    .foregroundStyle(Color.ledgerTextSecondary)
            }
            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.ledgerTextTertiary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, .ledgerRowPadding)
        .contentShape(Rectangle())
    }
}

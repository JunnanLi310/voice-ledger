// 分类建议审批页（M8 ②）
//
// 列出 LLM 写到 entries.suggested_category 的待审批组，按 suggested_name 聚合。
// 用户可：合并到已有分类 / 新建分类（选 expense/income） / 忽略。

import SwiftUI
import LedgerKit
import struct LedgerKit.Category

struct SuggestedCategoriesView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var groups: [CategorySuggestionGroup] = []
    @State private var allCategories: [Category] = []
    @State private var loading = false
    @State private var lastError: String?
    @State private var sheetGroup: CategorySuggestionGroup?

    var body: some View {
        ZStack {
            Color.ledgerBase.ignoresSafeArea()
            AccentAmbientGlow(tint: .ledgerAccent)
            content
        }
        .preferredColorScheme(.dark)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Text("分类建议")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .task { await reload() }
        .refreshable { await reload() }
        .sheet(item: $sheetGroup) { g in
            SuggestionApprovalSheet(
                group: g,
                allCategories: allCategories,
                onApprove: { req in
                    await approve(req)
                },
                onDismiss: { name in
                    await dismiss(name)
                }
            )
        }
    }

    @ViewBuilder
    private var content: some View {
        if loading && groups.isEmpty {
            ProgressView().tint(.white)
        } else if groups.isEmpty {
            EmptyStateView(
                symbol: "checkmark.seal",
                title: "没有待审分类建议",
                message: "LLM 解析时若提示了未知分类，会出现在这里。"
            )
            .padding(.top, 40)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HeroStatCard(
                        caption: "待审分类",
                        value: "\(groups.count)",
                        mainMeta: "\(groups.reduce(0) { $0 + $1.count }) 笔涉及"
                    )

                    SectionLabel(text: "建议名称")
                    InsetGroupedCard {
                        ForEach(Array(groups.enumerated()), id: \.element.id) { idx, g in
                            if idx > 0 { InsetGroupedDivider(insetLeading: 56) }
                            Button {
                                sheetGroup = g
                            } label: {
                                SuggestionRow(group: g)
                            }
                            .buttonStyle(.plain)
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

    // MARK: - Data

    private func reload() async {
        guard let client = env.client else {
            lastError = "未连接后端"
            return
        }
        loading = true
        defer { loading = false }
        do {
            async let resp = client.fetchCategorySuggestions()
            let cats = try env.store.listCategories()
            self.allCategories = cats
            self.groups = try await resp.groups
            self.lastError = nil
        } catch {
            self.lastError = "加载失败：\(error)"
        }
    }

    private func approve(_ req: CategorySuggestionApproveRequest) async {
        guard let client = env.client else { return }
        do {
            _ = try await client.approveCategorySuggestion(req)
            // syncAll 用 max(createdAt) 增量拉,但 approve 只 UPDATE 已有 entries 的
            // category_id（不改 createdAt），所以这里手动全量重拉一次 entries + categories。
            let cats = try await client.listCategories()
            for c in cats { try env.store.upsertCategory(c) }
            let entries = try await client.listEntries(since: 0, limit: 100_000)
            for e in entries { try env.store.upsertEntry(e) }
            env.bumpDataVersion()
            sheetGroup = nil
            await reload()
        } catch {
            lastError = "审批失败：\(error)"
        }
    }

    private func dismiss(_ name: String) async {
        guard let client = env.client else { return }
        do {
            _ = try await client.dismissCategorySuggestion(
                CategorySuggestionDismissRequest(suggestedName: name)
            )
            env.bumpDataVersion()
            sheetGroup = nil
            await reload()
        } catch {
            lastError = "忽略失败：\(error)"
        }
    }
}

// MARK: - Row

private struct SuggestionRow: View {
    let group: CategorySuggestionGroup

    var body: some View {
        HStack(spacing: 14) {
            OutlineGlyphBubble(
                systemName: "tag",
                tint: .ledgerAccent,
                bubble: Color.ledgerAccent.opacity(0.1)
            )
            VStack(alignment: .leading, spacing: 4) {
                Text(group.suggestedName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                Text("\(group.count) 笔" + sampleSuffix)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.ledgerTextSecondary)
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.ledgerTextTertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, .ledgerRowPadding)
        .contentShape(Rectangle())
    }

    private var sampleSuffix: String {
        let merchants = group.sampleEntries.compactMap { $0.merchant }.prefix(2).joined(separator: " · ")
        return merchants.isEmpty ? "" : " · " + merchants
    }
}

// MARK: - Approval Sheet

private struct SuggestionApprovalSheet: View {
    let group: CategorySuggestionGroup
    let allCategories: [Category]
    let onApprove: (CategorySuggestionApproveRequest) async -> Void
    let onDismiss: (String) async -> Void

    @Environment(\.dismiss) private var dismissSheet
    @State private var mode: Mode = .createNew
    @State private var newKind: CategoryKind = .expense
    @State private var pickedExisting: Category?
    @State private var working = false

    enum Mode: String, CaseIterable, Hashable {
        case createNew = "新建分类"
        case mergeExisting = "合并到现有"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.ledgerBase.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        header
                        modeSection
                        if mode == .mergeExisting {
                            existingPickerSection
                        }
                        sampleSection
                        Color.clear.frame(height: 40)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                }
            }
            .preferredColorScheme(.dark)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismissSheet() }
                        .foregroundStyle(Color.ledgerTextSecondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("通过") {
                        Task { await doApprove() }
                    }
                    .foregroundStyle(.white)
                    .disabled(working || (mode == .mergeExisting && pickedExisting == nil))
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("建议分类")
                .font(.ledgerLabel)
                .foregroundStyle(Color.ledgerTextSecondary)
                .textCase(.uppercase)
                .tracking(0.7)
            Text(group.suggestedName)
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(.white)
            Text("涉及 \(group.count) 笔记录")
                .font(.ledgerLabel)
                .foregroundStyle(Color.ledgerTextTertiary)
        }
    }

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "操作")
            UnderlineTabBar(
                selection: $mode,
                options: [(.createNew, "新建分类"), (.mergeExisting, "合并到现有")]
            )
            if mode == .createNew {
                UnderlineTabBar(
                    selection: $newKind,
                    options: [(.expense, "支出"), (.income, "收入")]
                )
            }
        }
    }

    @ViewBuilder
    private var existingPickerSection: some View {
        let candidates = allCategories.filter { !$0.isArchived }
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "选择目标分类")
            InsetGroupedCard {
                ForEach(Array(candidates.enumerated()), id: \.element.id) { idx, c in
                    if idx > 0 { InsetGroupedDivider(insetLeading: 36) }
                    Button {
                        pickedExisting = c
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: pickedExisting?.id == c.id ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16))
                                .foregroundStyle(pickedExisting?.id == c.id ? Color.ledgerAccent : Color.ledgerTextTertiary)
                            Text(c.name)
                                .font(.system(size: 15))
                                .foregroundStyle(.white)
                            Text("· \(c.kind == .expense ? "支出" : "收入")")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.ledgerTextTertiary)
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var sampleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "示例 \(group.sampleEntries.count) 笔")
            InsetGroupedCard {
                ForEach(Array(group.sampleEntries.enumerated()), id: \.element.id) { idx, e in
                    if idx > 0 { InsetGroupedDivider(insetLeading: 16) }
                    HStack {
                        Text(e.merchant ?? "无商家")
                            .font(.system(size: 14))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer()
                        Text(MoneyFormatter.format(e.amount, currency: e.currency))
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.ledgerTextSecondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
            Button(role: .destructive) {
                Task { await doDismiss() }
            } label: {
                HStack {
                    Spacer()
                    Text(working ? "处理中…" : "忽略所有")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                }
                .padding(.vertical, 12)
                .background(Capsule().fill(Color.red.opacity(0.18)))
                .foregroundStyle(Color.red)
            }
            .disabled(working)
        }
    }

    private func doApprove() async {
        working = true
        defer { working = false }
        let req: CategorySuggestionApproveRequest
        switch mode {
        case .createNew:
            req = CategorySuggestionApproveRequest(
                suggestedName: group.suggestedName,
                targetCategoryId: nil,
                newCategoryKind: newKind
            )
        case .mergeExisting:
            guard let pick = pickedExisting else { return }
            req = CategorySuggestionApproveRequest(
                suggestedName: group.suggestedName,
                targetCategoryId: pick.id,
                newCategoryKind: nil
            )
        }
        await onApprove(req)
    }

    private func doDismiss() async {
        working = true
        defer { working = false }
        await onDismiss(group.suggestedName)
    }
}


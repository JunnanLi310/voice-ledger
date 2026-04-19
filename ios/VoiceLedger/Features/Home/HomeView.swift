import SwiftUI
import LedgerKit
import struct LedgerKit.Category

// MARK: - HomeView (M6 R2: 深色 Liquid Glass 重构)

struct HomeView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var vm: HomeViewModel?
    @State private var voice: VoiceRecordingViewModel?

    var body: some View {
        NavigationStack {
            if let vm, let voice {
                HomeContent(vm: vm, voice: voice)
                    .environment(env)
            } else {
                Color.ledgerBase.ignoresSafeArea()
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if vm == nil { vm = HomeViewModel(env: env) }
            if voice == nil {
                voice = VoiceRecordingViewModel(
                    env: env,
                    recorder: AVRecordingService(),
                    speech: AppleSpeechRecognizerService()
                )
            }
            vm?.reload()
            // 预热: 权限查询 + AVAudioSession 激活后台跑, 首次按 FAB 秒开, 不再卡 ~477ms。
            Task { await voice?.warmUp() }
        }
    }
}

// MARK: - HomeContent

private struct HomeContent: View {
    @Bindable var vm: HomeViewModel
    @Bindable var voice: VoiceRecordingViewModel
    @Environment(AppEnvironment.self) private var env

    @State private var showingNewEntry = false
    @State private var showingTextFallback = false
    @State private var textFallbackInput = ""
    @State private var pendingDeleteEntry: Entry?
    /// 本地 drag 手势开始标志 (gesture 第一次触发时 start recording)。cancelProgress 0..1
    /// 写到 voice.cancelProgress 让 VoiceFlowSheet 也订阅 (驱动波形变灰 / 提示文字变红)。
    @State private var micPressing = false
    /// Cancel pill 在 .global (屏幕) 坐标系里的 frame,DragGesture.onChanged 用它和手指
    /// 当前位置做 hit-test。pill 放在 HomeContent 根 ZStack 里 (不在 sheet 内嵌),
    /// 和 FAB 共享同一个 coord space,避免 sheet 嵌套的坐标错位。
    @State private var cancelPillFrame: CGRect = .zero

    var body: some View {
        ZStack(alignment: .bottom) {
            // Layer 0: dark base
            Color.ledgerBase.ignoresSafeArea()

            // Layer 1: ambient glow
            AmbientGlow()

            // Layer 2: content scroll
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    hero
                    if vm.pendingReviewCount > 0 { pendingReviewBanner }
                    accountsSection
                    recentSection
                    Color.clear.frame(height: 140)   // 底部麦克风 FAB 预留空间
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
            }
            .refreshable {
                if let client = env.client {
                    // 后端拉最新汇率 + 股价（替代 launchd 定时任务）。失败不阻塞 sync。
                    async let fx: Int? = try? await client.refreshFXRates()
                    async let stk: Int? = try? await client.refreshStockPrices()
                    _ = await (fx, stk)
                    let coord = SyncCoordinator(store: env.store, client: client)
                    try? await coord.syncAll()
                    env.bumpDataVersion()
                    _ = await OfflineQueueService(env: env).drain()
                }
                vm.reload()
            }

            // Layer 3: floating mic FAB + secondary text entry
            VStack(spacing: 6) {
                micFAB
                Button {
                    textFallbackInput = ""
                    showingTextFallback = true
                } label: {
                    Label("打字输入", systemImage: "keyboard")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.ledgerTextTertiary)
                }
                .disabled(env.client == nil)
            }
            .padding(.bottom, 20)

            // Layer 4: Voice flow bottom sheet (R4)
            if voice.state != .idle {
                VoiceFlowSheet(
                    voice: voice,
                    onUndo: {
                        Task {
                            if let client = env.client {
                                await voice.undo(deleter: client)
                            }
                            vm.reload()
                        }
                    },
                    onDismiss: {
                        voice.dismissSuccess()
                        vm.reload()
                    }
                )
                .zIndex(10)
                .transition(.opacity)
            }

            // Layer 5: 浮动 cancel pill — 和 FAB 同一个 ZStack, 共享 .global coord space,
            // hit-test 不受 sheet 嵌套影响。定位 250pt 上方 (刚好在拇指自然可达范围内)。
            if voice.state == .recording {
                cancelPillOverlay
                    // 关键: GeometryReader 必须在 .padding() 之前, 否则测的是
                    // "pill + 250pt 底部 padding" 的外层 frame, 延伸到屏幕底部,
                    // 手指在 FAB 附近轻微上移就误命中。
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: CancelPillFrameKey.self,
                                value: proxy.frame(in: .global)
                            )
                        }
                    )
                    .padding(.bottom, 190)
                    .zIndex(11)
                    .transition(.opacity.combined(with: .offset(y: 12)))
                    .allowsHitTesting(false)   // 只视觉, 不拦手势 (FAB gesture 仍跟踪手指)
            }
        }
        .onPreferenceChange(CancelPillFrameKey.self) { frame in
            cancelPillFrame = frame
        }
        .animation(.bouncy(duration: 0.22), value: voice.state)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Text("首页")
                    .font(.ledgerTitle)
                    .foregroundStyle(.white)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingNewEntry = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(Circle().fill(.ultraThinMaterial))
                }
                .disabled(env.client == nil)
            }
        }
        .sheet(isPresented: $showingNewEntry, onDismiss: { vm.reload() }) {
            ManualEntryView().environment(env)
        }
        .sheet(isPresented: $showingTextFallback) {
            textFallbackSheet
        }
        .task(id: env.client != nil) {
            guard env.client != nil else { return }
            _ = await OfflineQueueService(env: env).drain()
        }
        .task(id: env.dataVersion) {
            vm.reload()
        }
        .alert(
            "删除这条记录?",
            isPresented: Binding(
                get: { pendingDeleteEntry != nil },
                set: { if !$0 { pendingDeleteEntry = nil } }
            ),
            presenting: pendingDeleteEntry
        ) { entry in
            Button("取消", role: .cancel) { pendingDeleteEntry = nil }
            Button("删除", role: .destructive) {
                let id = entry.id
                pendingDeleteEntry = nil
                Task { await vm.deleteEntry(id: id) }
            }
        } message: { entry in
            Text(deleteConfirmMessage(for: entry))
        }
    }

    // MARK: - Hero

    private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("总资产 · CNY")
                .font(.ledgerLabel)
                .foregroundStyle(Color.ledgerTextSecondary)
                .textCase(.uppercase)
                .tracking(0.8)

            Text(MoneyFormatter.format(vm.totalAssetsCNY, currency: .cny))
                .font(.ledgerHero)
                .foregroundStyle(.white)
                .monospacedDigit()
                .minimumScaleFactor(0.7)
                .lineLimit(1)

            HStack(spacing: 8) {
                deltaChip
                Text("今日")
                    .font(.ledgerLabel)
                    .foregroundStyle(Color.ledgerTextTertiary)
            }

            if vm.sevenDayAssetTrend.count >= 2 {
                Sparkline(
                    values: vm.sevenDayAssetTrend,
                    useTrendColor: true,
                    showArea: true,
                    showEndDot: true
                )
                .frame(height: 54)
                .padding(.top, 8)
            }
        }
        .padding(.top, 4)
    }

    private var deltaChip: some View {
        let delta = vm.todayDeltaCNY
        let sign = delta >= 0 ? "+" : ""
        let color: Color = delta > 0 ? .ledgerUp : (delta < 0 ? .ledgerDown : .ledgerTextTertiary)
        let arrow = delta > 0 ? "arrowtriangle.up.fill" : (delta < 0 ? "arrowtriangle.down.fill" : "minus")
        return HStack(spacing: 4) {
            Image(systemName: arrow).font(.system(size: 9, weight: .bold))
            Text("\(sign)\(MoneyFormatter.format(abs(delta), currency: .cny))")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            Capsule().fill(color.opacity(0.15))
        )
    }

    // MARK: - Pending review banner

    private var pendingReviewBanner: some View {
        NavigationLink {
            PendingReviewView()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("\(vm.pendingReviewCount) 笔待处理")
                    .font(.ledgerBody)
                    .foregroundStyle(.white)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.ledgerTextTertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: .ledgerCard, style: .continuous)
                    .fill(Color.orange.opacity(0.12))
                    .overlay(
                        RoundedRectangle(cornerRadius: .ledgerCard, style: .continuous)
                            .stroke(Color.orange.opacity(0.3), lineWidth: 0.5)
                    )
            )
        }
    }

    // MARK: - Accounts section

    private var accountsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("账户").font(.ledgerBody).foregroundStyle(.white)
                Spacer()
                NavigationLink {
                    AccountsView()
                } label: {
                    HStack(spacing: 2) {
                        Text("全部").font(.ledgerLabel)
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(Color.ledgerTextSecondary)
                }
            }

            if vm.accountSummaries.isEmpty {
                Text("还没有账户——点右上角 + 加一个。")
                    .font(.system(size: 13)).foregroundStyle(Color.ledgerTextSecondary)
                    .padding(.vertical, 8)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(vm.accountSummaries) { summary in
                            AccountCard(summary: summary)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Recent section

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近").font(.ledgerBody).foregroundStyle(.white)
                Spacer()
            }

            if vm.entriesByDay.isEmpty {
                Text("暂无记录。长按下方麦克风说一句话，或点右上角 +。")
                    .font(.system(size: 13)).foregroundStyle(Color.ledgerTextSecondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(vm.entriesByDay, id: \.dayStart) { day in
                    DateChip(dayStart: day.dayStart)
                    VStack(spacing: 0) {
                        ForEach(day.entries) { e in
                            EntryRow(entry: e, onDelete: { pendingDeleteEntry = e })
                        }
                    }
                }
            }
        }
    }

    // MARK: - Mic FAB (glass style)

    @ViewBuilder
    private var micFAB: some View {
        let isRecording = voice.state == .recording
        let isBusy: Bool = {
            switch voice.state {
            case .transcribing, .parsing: return true
            default: return false
            }
        }()
        let enabled = env.client != nil && !isBusy

        ZStack {
            Circle()
                .fill(
                    enabled
                    ? AnyShapeStyle(LinearGradient(
                        colors: [
                            Color(red: 239.0/255, green: 68.0/255, blue: 68.0/255),
                            Color(red: 185.0/255, green: 28.0/255, blue: 28.0/255),
                        ],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                    : AnyShapeStyle(Color.gray.opacity(0.4))
                )
                // 按下不放大 — 按钮放大会让按下的手指和按钮中心产生视觉分离感,
                // 用户反馈 "按下后按钮跑开了"。维持恒定尺寸 72。
                .frame(width: 72, height: 72)
                .shadow(color: .ledgerAccent.opacity(enabled ? 0.45 : 0),
                        radius: 20, y: 8)
                .overlay(
                    Circle().stroke(Color.white.opacity(0.15), lineWidth: 0.5)
                )

            if isBusy {
                ProgressView().tint(.white).scaleEffect(1.2)
            } else {
                Image(systemName: isRecording ? "waveform" : "mic.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
            }

            // 录音时按钮外一圈 pulse 环。取消视觉由 VoiceFlowSheet 的 orb 负责。
            if isRecording {
                Circle()
                    .stroke(Color.ledgerAccent.opacity(0.35), lineWidth: 1.5)
                    .frame(width: 108, height: 108)
            }
        }
        .contentShape(Circle())
        // highPriorityGesture 抢优先权, 防止 ScrollView.refreshable 或 Sheet.swipeDown 偷手势。
        .highPriorityGesture(
            // coordinateSpace: .global — value.location 是屏幕绝对坐标,
            // cancelPillFrame 从 GeometryReader.frame(in: .global) 也是屏幕坐标, 一致。
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    guard enabled else { return }
                    if !micPressing {
                        micPressing = true
                        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                        // 总是 dispatch, pressStart 内部会等 state 到 idle —
                        // 支持取消后立即再按, 避免上一轮 async 尾巴把新 press 吞掉。
                        Task { await voice.pressStart() }
                    }
                    // 手指进入 pill 自身 frame 内才算 cancel — 严格 hit-test, 不外扩。
                    let hit = !cancelPillFrame.isEmpty && cancelPillFrame.contains(value.location)
                    // 调试: 关心 hit 逻辑时取消下面这行注释, 打印 location / pill frame 对比
                    // print("[voice-fab] loc=\(value.location) pill=\(cancelPillFrame) hit=\(hit)")
                    let newProgress: Double = hit ? 1.0 : 0.0
                    if newProgress != voice.cancelProgress {
                        UIImpactFeedbackGenerator(style: hit ? .rigid : .soft).impactOccurred()
                        voice.cancelProgress = newProgress
                    }
                }
                .onEnded { _ in
                    let wasCancel = voice.cancelProgress >= 1.0
                    micPressing = false
                    voice.cancelProgress = 0
                    // 处理 race: 用户很快按+松, pressStart 还没把 state 翻到 .recording 就 release 了。
                    // Task 里等 state 到 recording (最多 1.5s), 再按 wasCancel 分发 cancel/finish。
                    Task {
                        var waited = 0
                        while voice.state == .idle && waited < 30 {
                            try? await Task.sleep(nanoseconds: 50_000_000)
                            waited += 1
                        }
                        guard voice.state == .recording else { return }
                        if wasCancel {
                            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                            await voice.cancelRecording()
                        } else {
                            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                            await finishRecording()
                        }
                    }
                }
        )
    }

    // MARK: - Text fallback sheet

    private var textFallbackSheet: some View {
        NavigationStack {
            Form {
                Section("直接输入一句话，跳过语音识别") {
                    TextField("例如：今天在星巴克花了35块支付宝", text: $textFallbackInput, axis: .vertical)
                        .lineLimit(2...4)
                }
                Section {
                    Text("模拟器调试入口——真机建议用麦克风。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("打字记账")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { showingTextFallback = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("发送到 LLM") {
                        let input = textFallbackInput
                        showingTextFallback = false
                        Task {
                            await voice.submitText(input)
                            // 结果通过 voice.state 驱动 VoiceFlowSheet
                        }
                    }
                    .disabled(textFallbackInput.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    // MARK: - Helpers

    private func finishRecording() async {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        await voice.releaseStop()
        // 结果通过 voice.state observe 驱动 VoiceFlowSheet 显示
        vm.reload()
    }

    private func deleteConfirmMessage(for e: Entry) -> String {
        let amt = MoneyFormatter.format(e.amount, currency: e.currency)
        let label = e.merchant ?? defaultLabel(for: e)
        return "\(label) · \(amt)，此操作不可撤销。"
    }

    private func defaultLabel(for e: Entry) -> String {
        switch e.type {
        case .expense: return "支出"
        case .income: return "收入"
        case .transfer: return "转账"
        }
    }

    // MARK: - Cancel pill overlay (recording 态浮在 FAB 上方的取消目标)

    private var cancelPillOverlay: some View {
        let hovering = voice.cancelProgress >= 1.0
        let red = Color(red: 239/255, green: 68/255, blue: 68/255)
        return HStack(spacing: 6) {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .bold))
            Text("取消")
                .font(.system(size: 15, weight: .semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 22)
        .padding(.vertical, 13)
        .background(
            Capsule()
                .fill(hovering ? AnyShapeStyle(red) : AnyShapeStyle(.ultraThinMaterial))
                .overlay(Capsule().stroke(Color.white.opacity(hovering ? 0 : 0.22), lineWidth: 0.5))
        )
        .scaleEffect(hovering ? 1.12 : 1.0)
        .shadow(color: hovering ? red.opacity(0.55) : .black.opacity(0.35), radius: 14, y: 4)
        .animation(.spring(response: 0.28, dampingFraction: 0.7), value: hovering)
    }
}

/// 浮动 cancel pill 的屏幕 frame, 由 GeometryReader 上浮 → HomeContent 写到 @State,
/// DragGesture.onChanged 用它和 value.location (.global) 做 hit-test。
struct CancelPillFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

// MARK: - AccountCard

private struct AccountCard: View {
    let summary: HomeAccountSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            brand.iconView(size: 34, filled: true)

            VStack(alignment: .leading, spacing: 2) {
                Text(summary.account.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.ledgerTextSecondary)
                    .lineLimit(1)
                Text(MoneyFormatter.format(summary.balance, currency: summary.account.currency))
                    .font(summary.isInvestment ? .ledgerMono : .system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            if summary.isInvestment && summary.account.currency != .cny {
                Text("≈ \(MoneyFormatter.format(summary.balanceCNY, currency: .cny))")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.ledgerTextTertiary)
            }

            // M8: 持仓型账户（投资/贵金属）显示未实现盈亏 % chip
            if summary.isHoldingAccount, let pct = summary.unrealizedPnLPct {
                let pnlColor: Color = pct > 0 ? .ledgerUp : (pct < 0 ? .ledgerDown : .ledgerTextTertiary)
                let sign = pct >= 0 ? "+" : "−"
                Text("\(sign)\(String(format: "%.2f", abs(pct)))%")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(pnlColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(pnlColor.opacity(0.15)))
            }
        }
        .padding(14)
        .frame(width: 150, height: 118, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: .ledgerCardLarge, style: .continuous)
                .fill(backgroundStyle)
                .overlay(
                    RoundedRectangle(cornerRadius: .ledgerCardLarge, style: .continuous)
                        .stroke(borderColor, lineWidth: 0.5)
                )
        )
    }

    private var brand: AccountBrandGlyph {
        AccountBrandGlyph.resolve(for: summary.account)
    }

    private var backgroundStyle: AnyShapeStyle {
        if summary.isInvestment {
            return AnyShapeStyle(
                LinearGradient(
                    colors: [Color.ledgerElevated, Color(red: 0.16, green: 0.08, blue: 0.08)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        }
        return AnyShapeStyle(Color.ledgerElevated)
    }

    private var borderColor: Color {
        summary.isInvestment
            ? Color.ledgerAccent.opacity(0.25)
            : Color.ledgerHairline
    }
}

// MARK: - DateChip

private struct DateChip: View {
    let dayStart: Int

    private static let df: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hans_CN")
        f.dateFormat = "M 月 d 日"
        return f
    }()

    var body: some View {
        let date = Date(timeIntervalSince1970: TimeInterval(dayStart))
        let label = labelFor(date: date)
        Text(label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color.ledgerTextTertiary)
            .tracking(0.8)
            .textCase(.uppercase)
            .padding(.vertical, 6)
    }

    private func labelFor(date: Date) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone.current
        if cal.isDateInToday(date) { return "今天" }
        if cal.isDateInYesterday(date) { return "昨天" }
        return Self.df.string(from: date)
    }
}

// MARK: - EntryRow (category icon + merchant + meta + amount)

private struct EntryRow: View {
    let entry: Entry
    let onDelete: () -> Void
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        SwipeToDeleteRow(onDelete: onDelete) {
            HStack(spacing: 12) {
                categoryIcon
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.merchant ?? defaultLabel)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(subtitleText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.ledgerTextTertiary)
                        .lineLimit(1)
                }
                Spacer()
                Text(amountText)
                    .font(.ledgerMono)
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(.vertical, 10)
            .background(Color.ledgerBase)   // 覆盖底下的 delete button
            .overlay(alignment: .bottom) {
                Divider().background(Color.ledgerHairline).padding(.leading, 44)
            }
        }
    }

    private var category: Category? {
        guard let cid = entry.categoryId else { return nil }
        return try? env.store.getCategory(id: cid)
    }

    @ViewBuilder
    private var categoryIcon: some View {
        let cat = category
        let symbol = cat.map(SFSymbolCategory.symbol(for:)) ?? fallbackSymbol
        let tint = cat.map(SFSymbolCategory.color(for:)) ?? .gray
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(tint.opacity(0.15))
            .frame(width: 34, height: 34)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
            )
    }

    private var fallbackSymbol: String {
        switch entry.type {
        case .expense:  return "minus.circle"
        case .income:   return "plus.circle"
        case .transfer: return "arrow.left.arrow.right"
        }
    }

    private var defaultLabel: String {
        switch entry.type {
        case .expense:  return "支出"
        case .income:   return "收入"
        case .transfer: return "转账"
        }
    }

    private static let df: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private var subtitleText: String {
        let time = Self.df.string(from: Date(timeIntervalSince1970: TimeInterval(entry.occurredAt)))
        let account = (try? env.store.getAccount(id: entry.accountId))?.name ?? ""
        let cat = category?.name ?? entry.type.rawValue
        return "\(cat) · \(account) · \(time)"
    }

    private var amountText: String {
        let sign: String
        switch entry.type {
        case .expense:  sign = "-"
        case .income:   sign = "+"
        case .transfer: sign = ""
        }
        return "\(sign)\(MoneyFormatter.format(entry.amount, currency: entry.currency))"
    }
}

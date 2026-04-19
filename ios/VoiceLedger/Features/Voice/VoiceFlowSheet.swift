// M6 R4: 录音 / 处理 / 结果 单 sheet 三态 morph。
// 从 HomeView 长按 mic 触发，覆盖在屏底部，morph 不 swap。
//
// 状态源：VoiceRecordingViewModel.state
//   .recording  → 录音 UI（大 pulse + 动画 bars + 计时器）
//   .transcribing / .parsing → 处理 UI（小呼吸点 + transcript 占位 + indeterminate spinner）
//   .success(entries)  → 结果 UI（成功 icon + entries + 撤销圆环倒计时 3s）
//   .queued / .error → 错误/离线提示
//
// 用户交互：
//   - 点 [撤销]：运行 onUndo → 关闭
//   - 点 sheet 外 dim 区：关闭（保留 entries）
//   - 向下 swipe：关闭
//   - 3s 自动关闭（仅 success 状态）
//
// Spec §5 + §6

import SwiftUI
import LedgerKit

struct VoiceFlowSheet: View {
    @Bindable var voice: VoiceRecordingViewModel
    var onUndo: () -> Void
    var onDismiss: () -> Void

    @State private var elapsed: TimeInterval = 0
    @State private var countdownStart: Date?
    @State private var recordStart: Date?
    @State private var dragOffset: CGFloat = 0

    private let countdownSeconds: TimeInterval = 3.0

    var body: some View {
        ZStack(alignment: .bottom) {
            // Dim background — tap to dismiss in success state。
            // 仅 success 态才 hit-testable, 其他态 (recording / fading out) 不截触摸,
            // 避免取消后 sheet 淡出期间 dim 吃掉 FAB 的新 press。
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .allowsHitTesting(isSuccessState)
                .onTapGesture {
                    if isSuccessState { finishAndDismiss() }
                }
                .transition(.opacity)

            // Sheet
            VStack(spacing: 0) {
                // Grab handle
                Capsule()
                    .fill(Color.white.opacity(0.2))
                    .frame(width: 40, height: 4)
                    .padding(.top, 10)

                content
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
            }
            .background(
                RoundedRectangle(cornerRadius: .ledgerSheet, style: .continuous)
                    .fill(Color.ledgerElevated.opacity(0.95))
                    .overlay(
                        RoundedRectangle(cornerRadius: .ledgerSheet, style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.5), radius: 30, y: -10)
                    .shadow(color: Color.ledgerAccent.opacity(0.15), radius: 40, y: -12)
            )
            .frame(maxWidth: .infinity)
            .offset(y: dragOffset)
            .gesture(swipeDownGesture)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
        .onChange(of: voice.state) { _, newState in
            handleStateChange(newState)
        }
        .onAppear {
            handleStateChange(voice.state)
        }
    }

    // MARK: - State-based content

    @ViewBuilder
    private var content: some View {
        switch voice.state {
        case .recording:          recordingContent
        case .transcribing:       processingContent(title: "转文字...", transcript: nil, steps: [])
        case .parsing(let text, let steps):  processingContent(title: "LLM 解析中...", transcript: text, steps: steps)
        case .success(let entries): resultContent(entries: entries)
        case .queued:             queuedContent
        case .error(let msg):     errorContent(msg)
        case .idle:               EmptyView()
        }
    }

    // MARK: - Recording
    //
    // 注: cancel pill 已经搬到 HomeView 主 ZStack (和 FAB 同一 coord space 做 hit-test)。
    // 本 sheet 只负责 waveform + timer + 提示文字。

    private var recordingContent: some View {
        let progress = min(max(voice.cancelProgress, 0), 1)
        let cancelling = progress >= 1.0

        return VStack(spacing: 18) {
            waveformStrip(progress: progress)

            // Timer + hint 紧凑一组, 不占太多垂直空间。
            VStack(spacing: 4) {
                Text(timerText)
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(1 - progress * 0.9))
                    .monospacedDigit()

                Text(cancelling ? "松开取消" : "上滑到「取消」")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(
                        cancelling
                        ? Color(red: 239/255, green: 68/255, blue: 68/255)
                        : Color.ledgerTextTertiary
                    )
                    .animation(.easeInOut(duration: 0.18), value: cancelling)
            }
        }
        .padding(.vertical, 8)
        .onAppear {
            if recordStart == nil { recordStart = Date() }
        }
        .modifier(Ticker(onTick: { t in
            if let start = recordStart {
                elapsed = t.timeIntervalSince(start)
            }
        }))
    }

    /// 横向 12 条波形条, 整体最大 ~180pt 宽 × 44pt 高。
    /// 每条的基础高度由 sin(elapsed + phase) 做缓慢呼吸, 上浮音量叠加在顶部。
    /// 取消态 (progress=1) 高度整体被 (1-progress) 压到最小 + 颜色变灰。
    @ViewBuilder
    private func waveformStrip(progress: Double) -> some View {
        let red = Color(red: 239.0/255, green: 68.0/255, blue: 68.0/255)
        let gray = Color.white.opacity(0.35)
        let color = red.blended(with: gray, amount: progress)
        let active = 1 - progress
        let level = Double(voice.currentAudioLevel)

        HStack(alignment: .center, spacing: 5) {
            ForEach(0..<12, id: \.self) { i in
                let phase = Double(i) * 0.45
                // 基础波动 (说话与否都有) + 音量脉冲 (说话时峰值高)
                let base = 4 + abs(sin(elapsed * 2.4 + phase)) * 6
                let peak = level * 28 * (0.5 + abs(sin(elapsed * 3 + phase)))
                let h = max(3, (base + peak) * active)
                Capsule()
                    .fill(color)
                    .frame(width: 4, height: h)
                    .animation(.easeOut(duration: 0.12), value: voice.currentAudioLevel)
            }
        }
        .frame(height: 40)
        .animation(.easeInOut(duration: 0.18), value: progress)
    }

    private var timerText: String {
        let total = Int(elapsed)
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }

    // MARK: - Processing

    private func processingContent(title: String, transcript: String?, steps: [ProgressStep]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header chip with pulse
            HStack(spacing: 8) {
                Circle()
                    .fill(Color.ledgerAccent)
                    .frame(width: 10, height: 10)
                    .scaleEffect(1 + sin(elapsed * 4) * 0.25)
                    .opacity(0.6 + sin(elapsed * 4) * 0.4)
                Text(title)
                    .font(.ledgerLabel)
                    .foregroundStyle(Color.ledgerTextSecondary)
                    .textCase(.uppercase)
                    .tracking(1)
            }

            // Transcript card (unchanged)
            if let transcript, !transcript.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("识别到")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.ledgerTextTertiary)
                        .textCase(.uppercase)
                        .tracking(0.6)
                    Text("\"\(transcript)\"")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(3)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: .ledgerCard, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                        .overlay(
                            RoundedRectangle(cornerRadius: .ledgerCard, style: .continuous)
                                .stroke(Color.ledgerHairline, lineWidth: 0.5)
                        )
                )
            }

            // Dynamic step list (replaces the old 3 hardcoded StepRows)
            VStack(spacing: 10) {
                if steps.isEmpty {
                    StepRow(brief: "等待 LLM 响应…", status: .active, durationMs: nil)
                } else {
                    ForEach(steps) { step in
                        StepRow(brief: step.brief, status: step.status, durationMs: step.durationMs)
                    }
                }
            }

            // Hint text — only show before any step has arrived
            if steps.isEmpty {
                Text("真机 tool loop 一般 10-15 秒（LLM 查股价/持仓）")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.ledgerTextTertiary)
                    .padding(.top, 4)
            }
        }
        .padding(.vertical, 6)
        .modifier(Ticker(onTick: { _ in elapsed += 1.0/30.0 }))
    }

    // MARK: - Result (success)

    private func resultContent(entries: [Entry]) -> some View {
        let net = entries.reduce(0.0) {
            switch $1.type {
            case .expense:  return $0 - $1.amount
            case .income:   return $0 + $1.amount
            case .transfer: return $0
            }
        }
        let countdownRemaining = max(0, countdownSeconds - (countdownStart.map { Date().timeIntervalSince($0) } ?? 0))
        let countdownProgress = 1.0 - (countdownRemaining / countdownSeconds)

        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(Color.green.opacity(0.2)).frame(width: 40, height: 40)
                    Image(systemName: "checkmark")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.green)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("记入 \(entries.count) 笔")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                    Text("净额 \(formatNet(net))")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.ledgerTextSecondary)
                }
                Spacer()
            }

            VStack(spacing: 0) {
                ForEach(entries) { e in ResultEntryRow(entry: e) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: .ledgerCard, style: .continuous)
                    .fill(Color.white.opacity(0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: .ledgerCard, style: .continuous)
                            .stroke(Color.ledgerHairline, lineWidth: 0.5)
                    )
            )

            HStack(spacing: 10) {
                // Undo button
                Button {
                    onUndo()
                    onDismiss()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 12, weight: .semibold))
                        Text("撤销").font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(Color.white.opacity(0.1))
                            .overlay(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .stroke(Color.ledgerHairline, lineWidth: 0.5)
                            )
                    )
                }

                // Countdown ring
                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.08), lineWidth: 2)
                        .frame(width: 44, height: 44)
                    Circle()
                        .trim(from: 0, to: max(0.001, 1.0 - countdownProgress))
                        .stroke(Color.ledgerAccent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .frame(width: 44, height: 44)
                        .rotationEffect(.degrees(-90))
                    Text("\(Int(ceil(countdownRemaining)))")
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.ledgerTextSecondary)
                        .monospacedDigit()
                }
            }
        }
        .modifier(Ticker(onTick: { _ in
            if let start = countdownStart, Date().timeIntervalSince(start) >= countdownSeconds {
                finishAndDismiss()
            } else {
                // Trigger redraw via elapsed; cheaper than @State Date
                elapsed = (elapsed + 0.05).truncatingRemainder(dividingBy: 10)
            }
        }))
    }

    // MARK: - Queued / Error

    private var queuedContent: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.orange)
            Text("离线入队")
                .font(.ledgerTitle)
                .foregroundStyle(.white)
            Text("已保存到离线队列，联网后自动重试。")
                .font(.system(size: 13))
                .foregroundStyle(Color.ledgerTextSecondary)
                .multilineTextAlignment(.center)
            Button("好") { onDismiss() }
                .buttonStyle(.borderedProminent)
                .tint(.ledgerAccent)
                .padding(.top, 4)
        }
        .padding(.vertical, 8)
    }

    private func errorContent(_ msg: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 30))
                .foregroundStyle(.orange)
            Text("解析失败")
                .font(.ledgerTitle)
                .foregroundStyle(.white)
            Text(msg)
                .font(.system(size: 12))
                .foregroundStyle(Color.ledgerTextSecondary)
                .multilineTextAlignment(.center)
                .lineLimit(4)
            Button("好") {
                voice.clearError()
                onDismiss()
            }
            .buttonStyle(.borderedProminent)
            .tint(.ledgerAccent)
            .padding(.top, 4)
        }
        .padding(.vertical, 8)
    }

    // MARK: - Helpers

    private var isSuccessState: Bool {
        if case .success = voice.state { return true }
        return false
    }

    private var swipeDownGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                if value.translation.height > 0 {
                    dragOffset = value.translation.height
                }
            }
            .onEnded { value in
                if value.translation.height > 100 {
                    finishAndDismiss()
                } else {
                    withAnimation(.bouncy) { dragOffset = 0 }
                }
            }
    }

    private func handleStateChange(_ newState: VoiceRecordingState) {
        switch newState {
        case .success:
            countdownStart = Date()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .recording:
            recordStart = Date()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .idle:
            break
        default:
            break
        }
    }

    private func finishAndDismiss() {
        if isSuccessState {
            voice.dismissSuccess()
        }
        withAnimation(.bouncy) {
            onDismiss()
        }
    }

    private func formatNet(_ value: Double) -> String {
        let sign = value >= 0 ? "+" : "-"
        return "\(sign)\(MoneyFormatter.format(abs(value), currency: .cny))"
    }
}

// MARK: - Helpers

/// 手写帧计数器（TimelineView 也可以但 iOS 17 上更好驱动动画）
private struct Ticker: ViewModifier {
    let onTick: (Date) -> Void
    @State private var now = Date()

    func body(content: Content) -> some View {
        content
            .onAppear {
                startLoop()
            }
    }

    private func startLoop() {
        Timer.scheduledTimer(withTimeInterval: 1.0/30.0, repeats: true) { t in
            let d = Date()
            Task { @MainActor in
                onTick(d)
            }
        }
    }
}

private struct StepRow: View {
    let brief: String
    let status: ProgressStep.Status
    let durationMs: Int?
    @State private var spinElapsed: TimeInterval = 0

    var body: some View {
        HStack(spacing: 12) {
            icon
            Text(brief)
                .font(.system(size: 13, weight: status == .active ? .semibold : .medium))
                .foregroundStyle(textColor)
                .lineLimit(1)
            Spacer()
            trailing
        }
        .modifier(Ticker(onTick: { _ in
            if status == .active { spinElapsed += 1.0/30.0 }
        }))
    }

    @ViewBuilder
    private var icon: some View {
        ZStack {
            Circle().fill(bgColor).frame(width: 22, height: 22)
            switch status {
            case .done:
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.green)
            case .cached:
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.ledgerTextSecondary)
            case .active:
                Circle()
                    .trim(from: 0, to: 0.7)
                    .stroke(Color.ledgerAccent, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    .frame(width: 16, height: 16)
                    .rotationEffect(.degrees(spinElapsed * 360))
            }
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if status == .active {
            Text("进行中")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.ledgerAccent)
        } else if status == .cached {
            Text("cache")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.ledgerTextTertiary)
        } else if let ms = durationMs {
            Text(Self.formatDuration(ms))
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.ledgerTextTertiary)
        }
    }

    private var bgColor: Color {
        switch status {
        case .done:    return Color.green.opacity(0.15)
        case .cached:  return Color.white.opacity(0.08)
        case .active:  return Color.ledgerAccent.opacity(0.15)
        }
    }

    private var textColor: Color {
        switch status {
        case .done, .cached: return Color.ledgerTextSecondary
        case .active:        return .white
        }
    }

    private static func formatDuration(_ ms: Int) -> String {
        if ms < 1000 { return "\(ms) ms" }
        return String(format: "%.1f s", Double(ms) / 1000)
    }
}

private struct ResultEntryRow: View {
    let entry: Entry
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(typeColor.opacity(0.15))
                .frame(width: 28, height: 28)
                .overlay(
                    Image(systemName: typeSymbol)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(typeColor)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.merchant ?? defaultLabel)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(categoryAndAccount)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.ledgerTextTertiary)
                    .lineLimit(1)
            }
            Spacer()
            Text(amountText)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .monospacedDigit()
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            Divider().background(Color.ledgerHairline).padding(.leading, 38)
        }
    }

    private var typeSymbol: String {
        switch entry.type {
        case .expense:  return "minus"
        case .income:   return "plus"
        case .transfer: return "arrow.left.arrow.right"
        }
    }

    private var typeColor: Color {
        switch entry.type {
        case .expense:  return .ledgerTextSecondary
        case .income:   return .ledgerAccent
        case .transfer: return .ledgerTextTertiary
        }
    }

    private var defaultLabel: String {
        switch entry.type {
        case .expense:  return "支出"
        case .income:   return "收入"
        case .transfer: return "转账"
        }
    }

    private var categoryAndAccount: String {
        let catName: String
        if let cid = entry.categoryId, let c = try? env.store.getCategory(id: cid) {
            catName = c.name
        } else {
            catName = entry.type.rawValue
        }
        let accName = (try? env.store.getAccount(id: entry.accountId))?.name ?? ""
        return "\(catName) · \(accName)"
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

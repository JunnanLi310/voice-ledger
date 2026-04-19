import Foundation
import Observation
import LedgerKit

public protocol VoiceParseClient: Sendable {
    func parseVoice(_ req: ParseRequest) async throws -> ParseResponse
}

public protocol EntryDeleter: Sendable {
    func deleteEntry(id: String) async throws
}

/// 抽象 SSE 流提供者，给测试注入 fake 用。
/// 方法名故意区别于 SSEClient 的 generic `stream<Body>` 以避免 overload resolution
/// 在 conformance 里递归到自己（之前 bug:命名 stream(path:body:) 会被解析成扩展方法本身,
/// 不是 SSEClient.stream<Body>,导致无限同步递归 → MainActor 卡死、请求发不出去）。
public protocol SSEStreamProviding: Sendable {
    func parseStream(body: ParseRequest) -> AsyncThrowingStream<[String: Any], Error>
}

extension SSEClient: SSEStreamProviding {
    public func parseStream(body: ParseRequest) -> AsyncThrowingStream<[String: Any], Error> {
        // 直接调 generic stream — 名字不同所以无歧义,Swift 选 generic overload。
        stream(path: "/parse/stream", body: body)
    }
}

extension LedgerClient: VoiceParseClient {}
extension LedgerClient: EntryDeleter {}

public struct ProgressStep: Equatable, Identifiable, Sendable {
    public let id: String       // = server's call_id, e.g. "1.0"
    public var brief: String
    public var status: Status
    public var durationMs: Int?
    public enum Status: Sendable { case active, done, cached }

    public init(id: String, brief: String, status: Status, durationMs: Int? = nil) {
        self.id = id
        self.brief = brief
        self.status = status
        self.durationMs = durationMs
    }
}

public enum VoiceRecordingState: Equatable {
    case idle
    case recording
    case transcribing
    case parsing(text: String, steps: [ProgressStep])
    case success([Entry])   // M5a：多笔支持，单笔也是 1 元素数组
    case queued             // 入队等待联网重试
    case error(String)

    public static func == (l: VoiceRecordingState, r: VoiceRecordingState) -> Bool {
        switch (l, r) {
        case (.idle, .idle), (.recording, .recording), (.transcribing, .transcribing), (.queued, .queued): return true
        case (.parsing(let a1, let a2), .parsing(let b1, let b2)): return a1 == b1 && a2 == b2
        case (.success(let a), .success(let b)): return a.map(\.id) == b.map(\.id)
        case (.error(let a), .error(let b)): return a == b
        default: return false
        }
    }
}

@Observable
@MainActor
final class VoiceRecordingViewModel {
    private(set) var state: VoiceRecordingState = .idle
    /// Cancel 过渡进度 0..1。HomeView 的 DragGesture 写 (progress = dist/60),
    /// VoiceFlowSheet 读做连续视觉插值 (颜色 / 文案 / 波形高度 / orb 位置)。
    /// 0 = 完全在按钮上; >= 1 = 松手将触发取消。用 Double 而非 Bool 是让所有
    /// 视觉是连续过渡而不是硬阈值切换。
    var cancelProgress: Double = 0
    /// 实时音量 (0..1), 从 recorder.audioLevel 流订阅。VoiceFlowSheet 8 根波形条
    /// 的高度每 0.1s 跟着这个值变化。
    private(set) var currentAudioLevel: Float = 0
    private var audioLevelTask: Task<Void, Never>?

    private let env: AppEnvironment
    private let recorder: RecordingService
    private let speech: SpeechRecognizerService
    private let parseClient: VoiceParseClient?
    private let sseProvider: SSEStreamProviding?

    init(
        env: AppEnvironment,
        recorder: RecordingService,
        speech: SpeechRecognizerService,
        parseClient: VoiceParseClient? = nil,
        sseProvider: SSEStreamProviding? = nil
    ) {
        self.env = env
        self.recorder = recorder
        self.speech = speech
        self.parseClient = parseClient
        self.sseProvider = sseProvider
    }

    private var effectiveParseClient: VoiceParseClient? { parseClient ?? env.client }
    private var effectiveSSE: SSEStreamProviding? { sseProvider ?? env.sseClient }

    private var permissionsPrimed = false

    func primePermissions() async {
        guard !permissionsPrimed else { return }
        _ = await recorder.requestPermission()
        _ = await speech.requestPermission()
        permissionsPrimed = true
    }

    /// HomeView.onAppear 调一次: 后台异步预热权限查询 + AVAudioSession 激活。
    /// 实际录音 start() 就只剩 AVAudioRecorder alloc 这一小步, 按键秒响应。
    func warmUp() async {
        await primePermissions()
        await recorder.primeSession()
    }

    func pressStart() async {
        let t0 = Date()
        var waited = 0
        while state != .idle && waited < 20 {
            try? await Task.sleep(nanoseconds: 25_000_000)
            waited += 1
        }
        if waited > 0 {
            print("[voice] pressStart waited \(waited*25)ms for idle, state=\(state)")
        }
        guard state == .idle else {
            print("[voice] pressStart gave up, state=\(state)")
            return
        }
        let t1 = Date()
        await primePermissions()
        let t2 = Date()
        do {
            _ = try await recorder.start()
            let t3 = Date()
            state = .recording
            print("[voice] pressStart timing: wait=\(Int(t1.timeIntervalSince(t0)*1000))ms perms=\(Int(t2.timeIntervalSince(t1)*1000))ms rec.start=\(Int(t3.timeIntervalSince(t2)*1000))ms")
            audioLevelTask?.cancel()
            // 必须先同步访问 recorder.audioLevel 触发 lazy 属性初始化 (AVRecordingService +
            // FakeRecordingService 都是 lazy var + continuation 捕获模式)。若先 Task { for await ... }
            // 再让 lazy 初始化, start() 的 meter polling 可能已经在 yield 到 nil continuation,
            // 首 100-300ms 音量会丢 — 是生产 bug, 不是测试 workaround。
            let stream = recorder.audioLevel
            audioLevelTask = Task { @MainActor [weak self] in
                for await level in stream {
                    self?.currentAudioLevel = level
                }
            }
        } catch {
            state = .error("无法开始录音：\(error)")
        }
    }

    /// 用户按住 mic FAB 后手指滑出按钮再松开 → 取消录音, 不 transcribe 不发 /parse。
    /// 当前临时录音文件交系统 tmp 清理; recorder.stop() 失败也不报错 (用户已经要取消了)。
    func cancelRecording() async {
        guard state == .recording else { return }
        _ = try? recorder.stop()
        audioLevelTask?.cancel()
        audioLevelTask = nil
        state = .idle
        cancelProgress = 0
    }

    func releaseStop() async {
        guard state == .recording else { return }
        audioLevelTask?.cancel()
        audioLevelTask = nil
        cancelProgress = 0
        let fileURL: URL
        do {
            fileURL = try recorder.stop()
        } catch {
            state = .error("停止录音失败：\(error)")
            return
        }

        state = .transcribing
        let transcript: String
        do {
            transcript = try await speech.recognize(audioFile: fileURL)
        } catch {
            state = .error("识别失败：\(error)")
            return
        }

        guard !transcript.trimmingCharacters(in: .whitespaces).isEmpty else {
            state = .error("没听清，再试一次")
            return
        }

        state = .parsing(text: transcript, steps: [])
        await parseOrEnqueue(text: transcript)
    }

    /// 模拟器 / 调试用：跳过录音+STT，直接拿文本走 /parse 后面的流程。
    func submitText(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            state = .error("请输入一句话")
            return
        }
        state = .parsing(text: trimmed, steps: [])
        await parseOrEnqueue(text: trimmed)
    }

    private func parseOrEnqueue(text: String) async {
        // 同一个 key 贯穿 SSE + legacy fallback — SSE 中断但 server 已 commit 时,
        // server 侧 _parse_core 会命中幂等缓存返回既有 batch,不重跑 LLM 避免重复 entry。
        let key = UUID().uuidString
        if let sse = effectiveSSE {
            do {
                let req = ParseRequest(
                    text: text,
                    nowTs: Int(Date().timeIntervalSince1970),
                    tz: TimeZone.current.identifier,
                    idempotencyKey: key
                )
                for try await ev in sse.parseStream(body: req) {
                    apply(event: ev)
                }
                // Stream ended without producing a terminal event → fall back with same key.
                if case .parsing = state {
                    await parseLegacy(text: text, idempotencyKey: key)
                }
                return
            } catch SSEError.http(let s) where s == 404 || s == 405 {
                await parseLegacy(text: text, idempotencyKey: key)
                return
            } catch SSEError.http(let s) where s >= 500 {
                state = .error("服务端错误 \(s)")
                return
            } catch SSEError.idleTimeout {
                await parseLegacy(text: text, idempotencyKey: key)
                return
            } catch {
                await parseLegacy(text: text, idempotencyKey: key)
                return
            }
        }
        await parseLegacy(text: text, idempotencyKey: key)
    }

    private func parseLegacy(text: String, idempotencyKey: String) async {
        let queue = OfflineQueueService(store: env.store, client: effectiveParseClient)
        let result = await queue.enqueueAndProcess(
            rawText: text,
            recordedAt: Int(Date().timeIntervalSince1970),
            idempotencyKey: idempotencyKey
        )
        switch result {
        case .processed(let entries):
            state = .success(entries)
            env.bumpDataVersion()
        case .queued, .clientMissing:
            state = .queued
        }
    }

    // MARK: - SSE event apply

    private func apply(event ev: [String: Any]) {
        guard let type = ev["type"] as? String else { return }
        switch type {
        case "tool_start":
            guard case .parsing(let text, var steps) = state,
                  let callId = ev["call_id"] as? String,
                  let brief = ev["brief"] as? String else { return }
            // Append a new active step. If the same call_id is somehow already present, replace it.
            if let idx = steps.firstIndex(where: { $0.id == callId }) {
                steps[idx] = ProgressStep(id: callId, brief: brief, status: .active, durationMs: nil)
            } else {
                steps.append(ProgressStep(id: callId, brief: brief, status: .active))
            }
            state = .parsing(text: text, steps: steps)

        case "tool_end":
            guard case .parsing(let text, var steps) = state,
                  let callId = ev["call_id"] as? String,
                  let idx = steps.firstIndex(where: { $0.id == callId }) else { return }
            let briefAfter = (ev["brief"] as? String) ?? steps[idx].brief
            let cached = (ev["cached"] as? Bool) ?? false
            let ms = (ev["ms"] as? Int) ?? 0
            steps[idx].brief = briefAfter
            steps[idx].status = cached ? .cached : .done
            steps[idx].durationMs = ms
            state = .parsing(text: text, steps: steps)

        case "done":
            guard let result = ev["result"] as? [String: Any] else { return }
            let entries = decodeEntries(from: result)
            for e in entries {
                try? env.store.upsertEntry(e)
            }
            // Match legacy /parse behavior: always treat returned entries as .success
            // (even status=failed ones, which get rendered as failed rows in HomeView).
            state = .success(entries)
            env.bumpDataVersion()

        case "error":
            let kind = (ev["kind"] as? String) ?? "unknown"
            state = .error(Self.copyFor(kind: kind))

        default:
            // started / round_start / finalizing / loop_warning are debug signals; ignore.
            break
        }
    }

    /// Decode the server's `done.result` dict (ParsedBatch.model_dump()) into [Entry].
    /// Includes trade-entry promotion so trades' entry records go to the same local upsert.
    private func decodeEntries(from result: [String: Any]) -> [Entry] {
        guard let data = try? JSONSerialization.data(withJSONObject: result) else { return [] }
        guard let resp = try? JSONDecoder.ledger.decode(ParseResponse.self, from: data) else { return [] }
        var all: [Entry] = []
        all.append(contentsOf: resp.entries)
        for trade in resp.trades {
            all.append(trade.entry)
            if let h = trade.holding {
                try? env.store.upsertHolding(h)
            }
        }
        return all
    }

    private static func copyFor(kind: String) -> String {
        // _parse_core 内部 catch LLMServiceError 并插 failed entry → 走 done 事件,
        // 所以 llm_service / tool_loop_exceeded / parse_failed 这类只在 runner()
        // 本身抛 LLMServiceError 时才会到这里(基础设施级故障)。
        switch kind {
        case "db_error": return "数据库错误"
        case "http":     return "后端错误，请重试"
        default:         return "处理失败,请重试"
        }
    }

    // MARK: - Undo / dismiss

    /// 用户点了撤销吐司。删除这次语音产生的全部 entry。
    /// 一次 N 笔：循环删；任一失败即报错，但已删的不回滚（服务端已经删了）。
    /// 若任一被删 entry 关联 holding,拉最新 holdings 覆盖本地 (服务端 DELETE 会精确反扣)。
    func undo(deleter: EntryDeleter) async {
        guard case .success(let entries) = state else { return }
        let touchedHolding = entries.contains { $0.holdingRefId != nil }
        do {
            for entry in entries {
                do {
                    try await deleter.deleteEntry(id: entry.id)
                } catch LedgerClientError.notFound {
                    // 服务端没了 (并发 / 其它设备已删) — 继续清本地副本
                }
                try env.store.deleteEntry(id: entry.id)
            }
            if touchedHolding {
                await env.resyncHoldings()
            }
            state = .idle
            env.bumpDataVersion()
        } catch {
            state = .error("撤销失败：\(error)")
            env.bumpDataVersion()  // 部分已删，通知 UI 刷新
        }
    }

    /// 吐司超时（10s 后）自动结束 success 状态，进 idle。
    func dismissSuccess() {
        if case .success = state { state = .idle }
    }

    /// 出错后用户点确认清除错误
    func clearError() {
        if case .error = state { state = .idle }
    }

    // MARK: - Testing hooks

    #if DEBUG
    func _setStateForTesting(_ s: VoiceRecordingState) { state = s }
    func applyEventForTesting(_ ev: [String: Any]) { apply(event: ev) }
    #endif
}

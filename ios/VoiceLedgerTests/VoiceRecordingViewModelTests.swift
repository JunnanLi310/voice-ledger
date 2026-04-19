import XCTest
import LedgerKit
import struct LedgerKit.Category
@testable import VoiceLedger

@MainActor
final class VoiceRecordingViewModelTests: XCTestCase {

    private var store: LedgerStore!

    override func setUpWithError() throws {
        store = try LedgerStore(path: ":memory:")
        // seed FK-satisfying account + category so upsertEntry 不被 FK 卡
        try store.upsertAccount(Account(id: "a1", name: "支付宝", type: .payment, currency: .cny,
                                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertCategory(Category(id: "c1", name: "餐饮", kind: .expense, isArchived: false))
    }
    override func tearDown() { store = nil }

    private func env() -> AppEnvironment {
        AppEnvironment(store: store, config: BackendConfig(defaults: UserDefaults(suiteName: "vrvm-\(UUID().uuidString)")!))
    }

    // MARK: - Fakes

    final class FakeRecordingService: RecordingService {
        var startCalled = false
        var stopCalled = false
        var returnURL = URL(fileURLWithPath: "/tmp/fake.m4a")
        var permissionGranted = true
        /// Test 可写这个 continuation push 假 level 值给 VM 做 subscribe 验证。
        var levelContinuation: AsyncStream<Float>.Continuation?
        lazy var audioLevel: AsyncStream<Float> = AsyncStream { cont in
            self.levelContinuation = cont
        }
        func requestPermission() async -> Bool { permissionGranted }
        func primeSession() async {}
        func start() async throws -> URL { startCalled = true; return returnURL }
        func stop() throws -> URL { stopCalled = true; return returnURL }
    }

    final class FakeSpeechService: SpeechRecognizerService, @unchecked Sendable {
        var transcript: String = "今天花了35块"
        var shouldFail = false
        var permissionGranted = true
        func requestPermission() async -> Bool { permissionGranted }
        func recognize(audioFile: URL) async throws -> String {
            if shouldFail { throw SpeechError.recognitionFailed("mock") }
            return transcript
        }
    }

    final class FakeParseClient: VoiceParseClient, @unchecked Sendable {
        var entriesToReturn: [Entry] = []
        var tradesToReturn: [TradeResult] = []
        var shouldFail = false
        var sentRequest: ParseRequest?
        func parseVoice(_ req: ParseRequest) async throws -> ParseResponse {
            sentRequest = req
            if shouldFail { throw LedgerClientError.transport("mock") }
            return ParseResponse(entries: entriesToReturn, trades: tradesToReturn)
        }
    }

    private func makeVM(
        env: AppEnvironment,
        recorder: RecordingService,
        speech: SpeechRecognizerService,
        parseClient: VoiceParseClient
    ) -> VoiceRecordingViewModel {
        // Pass a no-op FakeSSEProvider (empty scripted, no error) so existing tests
        // don't attempt real network connections. The empty stream triggers immediate
        // legacy-parse fallback — identical behavior to the pre-SSE implementation.
        let noopSSE = FakeSSEProvider()
        return VoiceRecordingViewModel(
            env: env, recorder: recorder, speech: speech,
            parseClient: parseClient, sseProvider: noopSSE
        )
    }

    // MARK: - Tests

    func test_initial_state_is_idle() {
        let vm = makeVM(env: env(), recorder: FakeRecordingService(),
                        speech: FakeSpeechService(), parseClient: FakeParseClient())
        XCTAssertEqual(vm.state, .idle)
    }

    func test_full_happy_path_produces_success() async throws {
        let rec = FakeRecordingService()
        let sp = FakeSpeechService()
        sp.transcript = "今天花了35块"
        let pc = FakeParseClient()
        pc.entriesToReturn = [Entry(
            id: "e1", type: .expense, amount: 35, currency: .cny,
            accountId: "a1", categoryId: "c1",
            occurredAt: 1, createdAt: 1,
            status: .confirmed, source: .voice, fxRateToBase: 1.0
        )]

        let vm = makeVM(env: env(), recorder: rec, speech: sp, parseClient: pc)

        await vm.pressStart()
        XCTAssertEqual(vm.state, .recording)
        XCTAssertTrue(rec.startCalled)

        await vm.releaseStop()
        XCTAssertTrue(rec.stopCalled)

        guard case .success(let entries) = vm.state else {
            XCTFail("expected success; got \(vm.state)")
            return
        }
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].id, "e1")

        let local = try store.listEntries(since: 0, limit: 10)
        XCTAssertEqual(local.count, 1)
        XCTAssertEqual(local[0].id, "e1")

        XCTAssertEqual(pc.sentRequest?.text, "今天花了35块")
    }

    func test_multi_entry_success_all_upserted() async throws {
        let rec = FakeRecordingService()
        let sp = FakeSpeechService()
        sp.transcript = "星巴克30肯德基50"
        let pc = FakeParseClient()
        pc.entriesToReturn = [
            Entry(id: "e1", type: .expense, amount: 30, currency: .cny,
                  accountId: "a1", categoryId: "c1", merchant: "星巴克",
                  occurredAt: 1, createdAt: 1, status: .confirmed, source: .voice, fxRateToBase: 1.0),
            Entry(id: "e2", type: .expense, amount: 50, currency: .cny,
                  accountId: "a1", categoryId: "c1", merchant: "肯德基",
                  occurredAt: 1, createdAt: 2, status: .confirmed, source: .voice, fxRateToBase: 1.0),
        ]

        let vm = makeVM(env: env(), recorder: rec, speech: sp, parseClient: pc)
        await vm.pressStart()
        await vm.releaseStop()

        guard case .success(let entries) = vm.state else {
            XCTFail("expected success; got \(vm.state)")
            return
        }
        XCTAssertEqual(entries.map(\.id), ["e1", "e2"])

        let local = try store.listEntries(since: 0, limit: 10)
        XCTAssertEqual(Set(local.map(\.id)), ["e1", "e2"])
    }

    func test_stt_failure_surfaces_error() async {
        let rec = FakeRecordingService()
        let sp = FakeSpeechService()
        sp.shouldFail = true
        let pc = FakeParseClient()

        let vm = makeVM(env: env(), recorder: rec, speech: sp, parseClient: pc)
        await vm.pressStart()
        await vm.releaseStop()

        guard case .error = vm.state else {
            XCTFail("expected error; got \(vm.state)")
            return
        }
    }

    func test_parse_failure_goes_to_queued() async throws {
        let rec = FakeRecordingService()
        let sp = FakeSpeechService()
        sp.transcript = "今天花了35块"
        let pc = FakeParseClient()
        pc.shouldFail = true

        let vm = makeVM(env: env(), recorder: rec, speech: sp, parseClient: pc)
        await vm.pressStart()
        await vm.releaseStop()

        if case .queued = vm.state {
            // OK
        } else {
            XCTFail("expected .queued; got \(vm.state)")
        }

        // transcript 进了 offline_queue
        let queue = try store.pendingQueueItems()
        XCTAssertEqual(queue.count, 1)
        XCTAssertEqual(queue[0].rawText, "今天花了35块")
    }

    func test_submitText_goes_to_queued_when_parse_fails() async throws {
        let rec = FakeRecordingService()
        let sp = FakeSpeechService()
        let pc = FakeParseClient()
        pc.shouldFail = true  // /parse 失败

        let vm = makeVM(env: env(), recorder: rec, speech: sp, parseClient: pc)
        await vm.submitText("今天花了35，支付宝")

        if case .queued = vm.state {
            // OK
        } else {
            XCTFail("expected .queued state; got \(vm.state)")
        }

        let queue = try store.pendingQueueItems()
        XCTAssertEqual(queue.count, 1)
        XCTAssertEqual(queue[0].rawText, "今天花了35，支付宝")
    }

    func test_undo_deletes_entry() async throws {
        let rec = FakeRecordingService()
        let sp = FakeSpeechService()
        let pc = FakeParseClient()
        pc.entriesToReturn = [Entry(
            id: "e1", type: .expense, amount: 35, currency: .cny,
            accountId: "a1", categoryId: "c1",
            occurredAt: 1, createdAt: 1,
            status: .confirmed, source: .voice, fxRateToBase: 1.0
        )]

        let vm = makeVM(env: env(), recorder: rec, speech: sp, parseClient: pc)
        await vm.pressStart()
        await vm.releaseStop()

        XCTAssertEqual(try store.listEntries(since: 0, limit: 10).count, 1)

        let deleter = FakeDeleter()
        await vm.undo(deleter: deleter)

        XCTAssertEqual(deleter.deletedIds, ["e1"])
        XCTAssertEqual(try store.listEntries(since: 0, limit: 10).count, 0)
        XCTAssertEqual(vm.state, .idle)
    }

    func test_undo_deletes_all_entries_in_multi_batch() async throws {
        let rec = FakeRecordingService()
        let sp = FakeSpeechService()
        sp.transcript = "多笔语音"
        let pc = FakeParseClient()
        pc.entriesToReturn = [
            Entry(id: "e1", type: .expense, amount: 30, currency: .cny,
                  accountId: "a1", categoryId: "c1",
                  occurredAt: 1, createdAt: 1, status: .confirmed, source: .voice, fxRateToBase: 1.0),
            Entry(id: "e2", type: .expense, amount: 50, currency: .cny,
                  accountId: "a1", categoryId: "c1",
                  occurredAt: 1, createdAt: 2, status: .confirmed, source: .voice, fxRateToBase: 1.0),
        ]

        let vm = makeVM(env: env(), recorder: rec, speech: sp, parseClient: pc)
        await vm.pressStart()
        await vm.releaseStop()
        XCTAssertEqual(try store.listEntries(since: 0, limit: 10).count, 2)

        let deleter = FakeDeleter()
        await vm.undo(deleter: deleter)

        XCTAssertEqual(Set(deleter.deletedIds), ["e1", "e2"])
        XCTAssertEqual(try store.listEntries(since: 0, limit: 10).count, 0)
        XCTAssertEqual(vm.state, .idle)
    }

    // MARK: - SSE Tests

    /// Regression: 扩展 SSEClient: SSEStreamProviding 若方法命名和 generic stream<Body>
    /// 撞车,self.stream 会被 overload resolution 选成扩展方法自己 → 无限同步递归 →
    /// MainActor 死循环,真机体验是 app 完全冻死、uvicorn 收不到请求。
    /// 这个测试用一个不可达 host + 短超时跑真实 SSEClient,通过 SSEStreamProviding 调用;
    /// 若递归回来,这个测试会挂超时不会完成。正常应当快速抛网络错误。
    func test_sseClient_parseStream_viaProtocol_doesNotRecurseInfinitely() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2
        cfg.timeoutIntervalForResource = 2
        let session = URLSession(configuration: cfg)

        // 127.0.0.1:1 — 拒绝连接,URLSession 应该快速抛 connectionRefused / notConnectedToInternet。
        let client = SSEClient(
            baseURL: URL(string: "http://127.0.0.1:1")!,
            token: "t",
            session: session
        )
        let provider: SSEStreamProviding = client

        let req = ParseRequest(text: "x", nowTs: 0, tz: "UTC")

        // 构造 stream 本身必须立即返回(不能在构造阶段递归)
        let stream = provider.parseStream(body: req)

        // 迭代应在 ~2s 内以 throw 完成(连接失败/超时),不能永远 hang
        var didThrow = false
        do {
            for try await _ in stream {
                XCTFail("should not yield events from unreachable host")
            }
        } catch {
            didThrow = true
        }
        XCTAssertTrue(didThrow, "parseStream should throw on unreachable host, not hang")
    }

    func test_sseStream_happyPath_yieldsSuccess() async throws {
        let rec = FakeRecordingService()
        let sp = FakeSpeechService()
        let pc = FakeParseClient()   // fallback not expected here
        let sse = FakeSSEProvider()
        sse.scripted = [
            ["type": "started", "round": 0],
            ["type": "round_start", "round": 1],
            ["type": "tool_start", "round": 1, "call_id": "1.0",
             "tool": "search_stock_by_code", "brief": "查询 \"腾讯\""],
            ["type": "tool_end", "round": 1, "call_id": "1.0",
             "tool": "search_stock_by_code", "brief": "00700.HK 腾讯控股",
             "cached": false, "ms": 184],
            ["type": "done",
             "result": ["entries": [] as [Any], "trades": [] as [Any]]],
        ]

        let vm = VoiceRecordingViewModel(
            env: env(), recorder: rec, speech: sp,
            parseClient: pc, sseProvider: sse
        )
        await vm.submitText("买点腾讯")

        guard case .success(let entries) = vm.state else {
            XCTFail("expected .success, got \(vm.state)")
            return
        }
        XCTAssertEqual(entries.count, 0)
    }

    func test_sseStream_http404_fallsBackToLegacyParse() async throws {
        let rec = FakeRecordingService()
        let sp = FakeSpeechService()
        let pc = FakeParseClient()
        pc.entriesToReturn = [Entry(
            id: "fallback-e1", type: .expense, amount: 10, currency: .cny,
            accountId: "a1", categoryId: "c1",
            occurredAt: 1, createdAt: 1,
            status: .confirmed, source: .voice, fxRateToBase: 1.0
        )]
        let sse = FakeSSEProvider()
        sse.errorToThrow = SSEError.http(404)

        let vm = VoiceRecordingViewModel(
            env: env(), recorder: rec, speech: sp,
            parseClient: pc, sseProvider: sse
        )
        await vm.submitText("随便一句")

        guard case .success(let entries) = vm.state else {
            XCTFail("expected .success after fallback, got \(vm.state)")
            return
        }
        XCTAssertEqual(entries.map(\.id), ["fallback-e1"])
    }

    func test_sseStream_toolStart_thenToolEnd_patchesStepStatus() async throws {
        let vm = VoiceRecordingViewModel(
            env: env(), recorder: FakeRecordingService(),
            speech: FakeSpeechService(),
            parseClient: FakeParseClient(),
            sseProvider: FakeSSEProvider()
        )
        vm._setStateForTesting(.parsing(text: "x", steps: []))

        vm.applyEventForTesting([
            "type": "tool_start", "round": 1, "call_id": "1.0",
            "tool": "search_stock_by_code", "brief": "查询"
        ])
        guard case .parsing(_, let steps1) = vm.state else {
            XCTFail("expected .parsing, got \(vm.state)"); return
        }
        XCTAssertEqual(steps1.count, 1)
        XCTAssertEqual(steps1[0].brief, "查询")
        XCTAssertEqual(steps1[0].status, .active)

        vm.applyEventForTesting([
            "type": "tool_end", "round": 1, "call_id": "1.0",
            "tool": "search_stock_by_code",
            "brief": "00700.HK", "cached": false, "ms": 184
        ])
        guard case .parsing(_, let steps2) = vm.state else {
            XCTFail("expected .parsing after tool_end, got \(vm.state)"); return
        }
        XCTAssertEqual(steps2.count, 1)
        XCTAssertEqual(steps2[0].brief, "00700.HK")
        XCTAssertEqual(steps2[0].status, .done)
        XCTAssertEqual(steps2[0].durationMs, 184)
    }

    func test_cancelRecording_stops_recorder_and_returns_to_idle() async {
        let rec = FakeRecordingService()
        let sp = FakeSpeechService()
        let pc = FakeParseClient()
        let vm = makeVM(env: env(), recorder: rec, speech: sp, parseClient: pc)

        await vm.pressStart()
        XCTAssertEqual(vm.state, .recording)

        await vm.cancelRecording()

        // 回 idle, 录音文件 stop 过, 但没调用 speech / parseClient
        XCTAssertEqual(vm.state, .idle)
        XCTAssertTrue(rec.stopCalled)
        XCTAssertNil(pc.sentRequest, "cancel 不应发 /parse 请求")
    }

    func test_cancelRecording_from_non_recording_state_is_noop() async {
        let rec = FakeRecordingService()
        let vm = makeVM(env: env(), recorder: rec,
                        speech: FakeSpeechService(), parseClient: FakeParseClient())

        // idle 时 cancel 不该动 recorder
        await vm.cancelRecording()
        XCTAssertFalse(rec.stopCalled)
        XCTAssertEqual(vm.state, .idle)
    }

    func test_audioLevel_stream_updates_currentAudioLevel() async throws {
        let rec = FakeRecordingService()
        let vm = makeVM(env: env(), recorder: rec,
                        speech: FakeSpeechService(), parseClient: FakeParseClient())

        await vm.pressStart()   // 启动订阅
        XCTAssertEqual(vm.state, .recording)

        // yield 一个 level, 让 VM 的订阅 task 跑一次 run loop
        rec.levelContinuation?.yield(0.42)
        for _ in 0..<20 {
            await Task.yield()
            if abs(vm.currentAudioLevel - 0.42) < 0.001 { break }
        }
        XCTAssertEqual(vm.currentAudioLevel, 0.42, accuracy: 0.001)

        rec.levelContinuation?.yield(0.75)
        for _ in 0..<20 {
            await Task.yield()
            if abs(vm.currentAudioLevel - 0.75) < 0.001 { break }
        }
        XCTAssertEqual(vm.currentAudioLevel, 0.75, accuracy: 0.001)
    }

    func test_cancelProgress_is_publicly_writable_and_resets_on_cancel() async {
        let vm = makeVM(env: env(), recorder: FakeRecordingService(),
                        speech: FakeSpeechService(), parseClient: FakeParseClient())
        await vm.pressStart()

        vm.cancelProgress = 0.7
        XCTAssertEqual(vm.cancelProgress, 0.7, accuracy: 0.001)

        await vm.cancelRecording()
        XCTAssertEqual(vm.cancelProgress, 0.0, accuracy: 0.001)
        XCTAssertEqual(vm.state, .idle)
    }
}

final class FakeDeleter: EntryDeleter, @unchecked Sendable {
    var deletedIds: [String] = []
    var shouldFail = false
    func deleteEntry(id: String) async throws {
        deletedIds.append(id)
        if shouldFail { throw LedgerClientError.notFound }
    }
}

final class FakeSSEProvider: SSEStreamProviding, @unchecked Sendable {
    var scripted: [[String: Any]] = []
    var errorToThrow: Error?

    func parseStream(body: ParseRequest) -> AsyncThrowingStream<[String: Any], Error> {
        let scripted = self.scripted
        let err = self.errorToThrow
        return AsyncThrowingStream { continuation in
            if let err {
                continuation.finish(throwing: err)
                return
            }
            for ev in scripted {
                nonisolated(unsafe) let sendableEv = ev
                continuation.yield(sendableEv)
            }
            continuation.finish()
        }
    }
}

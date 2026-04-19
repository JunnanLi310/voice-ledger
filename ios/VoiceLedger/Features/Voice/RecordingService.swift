import AVFoundation
import Foundation

public enum RecordingError: Error {
    case permissionDenied
    case sessionSetupFailed(Error)
    case recordFailed
    case noActiveRecording
}

@MainActor
public protocol RecordingService: AnyObject {
    /// 请求麦克风权限；已授权 / 已拒绝直接返回结果，不弹第二次。
    func requestPermission() async -> Bool
    /// 预热 AVAudioSession — 在 HomeView 出现时调一次, 后续 start() 跳过 session setup。
    /// 默认 no-op, AVRecordingService 重写做真正的 setCategory + setActive。
    func primeSession() async
    /// 开始录音到一个临时 .m4a 文件。
    /// - Returns: 当前录音文件 URL
    /// - Throws: RecordingError
    func start() async throws -> URL
    /// 停止当前录音。返回录到的文件 URL（同 start 返回值）。
    /// 若没有进行中的录音，抛 noActiveRecording。
    func stop() throws -> URL
    /// 实时音量流 (0.0 ~ 1.0), 10Hz 采样。录音期间 yield, stop() 后暂停 yield
    /// 但**不 finish 流** — 同一 service 的多次 start/stop 复用同一个 AsyncStream
    /// (lazy var 一次性捕获 continuation)。因此 consumer 需自行 cancel 订阅 Task,
    /// 不能依赖 for-await 的自然终止。
    var audioLevel: AsyncStream<Float> { get }
}

@MainActor
public final class AVRecordingService: RecordingService {
    private var recorder: AVAudioRecorder?
    private var currentURL: URL?
    private var levelContinuation: AsyncStream<Float>.Continuation?
    private var meteringTask: Task<Void, Never>?

    public init() {}

    private var sessionPrimed = false

    public func primeSession() async {
        guard !sessionPrimed else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            sessionPrimed = true
        } catch {
            // 预热失败不致命, start() 里还会再试一次
        }
    }

    public func requestPermission() async -> Bool {
        // iOS 17+ 用 AVAudioApplication.requestRecordPermission
        if #available(iOS 17.0, *) {
            return await AVAudioApplication.requestRecordPermission()
        } else {
            // 回退（不会走到，因为我们 deployment target 17.0）
            return await withCheckedContinuation { cont in
                AVAudioSession.sharedInstance().requestRecordPermission { cont.resume(returning: $0) }
            }
        }
    }

    public func start() async throws -> URL {
        let tA = Date()
        if !sessionPrimed {
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers])
                try session.setActive(true, options: .notifyOthersOnDeactivation)
                sessionPrimed = true
            } catch {
                throw RecordingError.sessionSetupFailed(error)
            }
        }
        let tB = Date()

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-\(UUID().uuidString).m4a")

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16_000.0,          // STT 用 16kHz 够
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]

        do {
            let tC = Date()
            let r = try AVAudioRecorder(url: url, settings: settings)
            let tD = Date()
            r.isMeteringEnabled = true
            guard r.prepareToRecord() else { throw RecordingError.recordFailed }
            let tE = Date()
            guard r.record() else { throw RecordingError.recordFailed }
            let tF = Date()
            print("[rec.start] session=\(Int(tB.timeIntervalSince(tA)*1000))ms alloc=\(Int(tD.timeIntervalSince(tC)*1000))ms prep=\(Int(tE.timeIntervalSince(tD)*1000))ms record=\(Int(tF.timeIntervalSince(tE)*1000))ms primed=\(sessionPrimed)")
            self.recorder = r
            self.currentURL = url
            self.startMeteringPolling(recorder: r)
            return url
        } catch {
            throw RecordingError.recordFailed
        }
    }

    private func startMeteringPolling(recorder: AVAudioRecorder) {
        meteringTask?.cancel()
        // @MainActor 整个闭包: AVAudioRecorder 属于 @MainActor service, 一次 hop 优于每 tick
        // MainActor.run 包一次。Task.sleep 仍会让出 MainActor, 不阻塞 UI 渲染。
        meteringTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard recorder.isRecording else { break }
                recorder.updateMeters()
                let power = recorder.averagePower(forChannel: 0)
                // -50dB 当底噪, 0dB 当峰值, 线性映射到 0..1
                let level = max(0, min(1, Float((power + 50) / 50)))
                self?.levelContinuation?.yield(level)
                try? await Task.sleep(nanoseconds: 100_000_000)   // 10Hz
            }
        }
    }

    public func stop() throws -> URL {
        guard let recorder, let url = currentURL else {
            throw RecordingError.noActiveRecording
        }
        meteringTask?.cancel()
        meteringTask = nil
        recorder.stop()
        // 刻意不调 setActive(false): 激活 AVAudioSession 需要 50-200ms (iOS 和 CoreAudio
        // 服务建立),每次 stop 都 deactivate 会让下次按 FAB 又得等一轮。保持 session 激活,
        // 第二次录音起手感秒开。应用退到后台时 iOS 会自动处理。
        self.recorder = nil
        self.currentURL = nil
        return url
    }

    public lazy var audioLevel: AsyncStream<Float> = AsyncStream { cont in
        self.levelContinuation = cont
    }
}

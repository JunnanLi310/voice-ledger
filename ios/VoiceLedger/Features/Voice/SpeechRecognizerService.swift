import Foundation
import Speech

public enum SpeechError: Error {
    case permissionDenied
    case localeNotAvailable
    case recognitionFailed(String)
    case notAuthorized(SFSpeechRecognizerAuthorizationStatus)
}

public protocol SpeechRecognizerService: Sendable {
    /// 请求 Speech Recognition 权限
    func requestPermission() async -> Bool
    /// 对给定音频文件跑 STT，返回文本
    func recognize(audioFile: URL) async throws -> String
}

public final class AppleSpeechRecognizerService: SpeechRecognizerService, @unchecked Sendable {
    // Locale：简体中文。iOS 自带本地识别可离线（首次可能需下载）。
    private let locale = Locale(identifier: "zh-CN")

    public init() {}

    public func requestPermission() async -> Bool {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
    }

    public func recognize(audioFile: URL) async throws -> String {
        // 1. 检查授权状态，未授权主动请求
        var status = SFSpeechRecognizer.authorizationStatus()
        if status == .notDetermined {
            _ = await requestPermission()
            status = SFSpeechRecognizer.authorizationStatus()
        }
        guard status == .authorized else {
            throw SpeechError.notAuthorized(status)
        }

        // 2. 构造 recognizer
        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw SpeechError.localeNotAvailable
        }
        guard recognizer.isAvailable else {
            throw SpeechError.recognitionFailed("recognizer 暂不可用（网络或系统服务问题）")
        }

        // 3. 配置请求
        let request = SFSpeechURLRecognitionRequest(url: audioFile)
        request.shouldReportPartialResults = false
        // 注：不强制 requiresOnDeviceRecognition = true。
        // iOS 默认会优先本地，不行就回落到 Apple 云端；
        // 未来加一个用户偏好切换后可以再强制本地。

        // 4. 跑识别
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            var resumed = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !resumed else { return }
                if let error {
                    resumed = true
                    cont.resume(throwing: SpeechError.recognitionFailed(error.localizedDescription))
                    return
                }
                if let result, result.isFinal {
                    resumed = true
                    cont.resume(returning: result.bestTranscription.formattedString)
                }
            }
        }
    }
}

import Foundation

public enum SSEError: Error, Equatable {
    case http(Int)
    case idleTimeout
    case decodeFailed(String)
}

public final class SSEClient: @unchecked Sendable {
    private let baseURL: URL
    private let token: String
    private let session: URLSession
    private let idleTimeout: TimeInterval

    public init(
        baseURL: URL,
        token: String,
        session: URLSession = .shared,
        idleTimeout: TimeInterval = 30    // reserved for future watchdog
    ) {
        self.baseURL = baseURL
        self.token = token
        self.session = session
        self.idleTimeout = idleTimeout
    }
    // Note: idleTimeout not enforced in first landing. URLSession's default
    // request timeout (60s) is the de-facto fallback. Add watchdog later if
    // real device shows stuck streams.

    /// Stream SSE events from a POST endpoint. Each yielded dictionary corresponds
    /// to one `data: {json}` line. Malformed JSON and comment lines are silently skipped.
    /// The stream finishes after `type=done` or `type=error`, or when the server closes.
    public func stream<Body: Encodable & Sendable>(
        path: String,
        body: Body
    ) -> AsyncThrowingStream<[String: Any], Error> {
        // Capture all immutable state upfront so Task closure is @Sendable.
        let baseURL = self.baseURL
        let token = self.token
        let session = self.session

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var req = URLRequest(url: baseURL.appendingPathComponent(path))
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                    req.setValue(token, forHTTPHeaderField: "X-Auth-Token")
                    // 关键: 用 JSONEncoder.ledger(带 .convertToSnakeCase),否则 nowTs →
                    // "nowTs" 而不是 "now_ts",后端 Pydantic 会 422 Unprocessable Entity。
                    req.httpBody = try JSONEncoder.ledger.encode(body)

                    let (bytes, resp) = try await session.bytes(for: req)
                    guard let http = resp as? HTTPURLResponse else {
                        continuation.finish(throwing: SSEError.http(-1))
                        return
                    }
                    guard http.statusCode == 200 else {
                        continuation.finish(throwing: SSEError.http(http.statusCode))
                        return
                    }

                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        // SSE semantics: blank line = event boundary (reset per line here),
                        // ":" prefix = comment, "data:" prefix = payload.
                        let trimmed = line.trimmingCharacters(in: .whitespaces)
                        guard trimmed.hasPrefix("data:") else { continue }
                        let payload = String(trimmed.dropFirst("data:".count))
                            .trimmingCharacters(in: .whitespaces)
                        guard !payload.isEmpty else { continue }
                        guard
                            let rawData = payload.data(using: .utf8),
                            let obj = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any]
                        else {
                            continue   // malformed JSON silently skipped
                        }
                        // Read type BEFORE yield — after yield the value is "sent" and
                        // the compiler considers it potentially aliased elsewhere.
                        let isDone = (obj["type"] as? String).map { $0 == "done" || $0 == "error" } ?? false
                        // [String: Any] is not Sendable (Any is existential), but we own
                        // the freshly-deserialized dictionary and there is no aliasing.
                        // Suppress the data-race diagnostic with an explicit cast through
                        // @unchecked wrapper to satisfy the Swift 6 sending requirement.
                        nonisolated(unsafe) let sendableObj = obj
                        continuation.yield(sendableObj)
                        if isDone {
                            continuation.finish()
                            return
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

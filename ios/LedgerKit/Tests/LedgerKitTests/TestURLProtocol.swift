import Foundation

/// 用于单测：拦截所有 URL 请求，返回预置响应。
/// 在测试开始前调用 `TestURLProtocol.register(_:)` 注册期望。
final class TestURLProtocol: URLProtocol {

    /// 请求处理器：输入 URLRequest，输出 (状态码, 响应体, 是否把请求记录下来)
    typealias Handler = (URLRequest) -> (status: Int, data: Data, headers: [String: String])

    nonisolated(unsafe) private static var handler: Handler?
    nonisolated(unsafe) private static var recordedRequests: [URLRequest] = []
    private static let lock = NSLock()

    static func register(_ handler: @escaping Handler) {
        lock.lock(); defer { lock.unlock() }
        self.handler = handler
        self.recordedRequests = []
    }

    static func requests() -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return recordedRequests
    }

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        handler = nil
        recordedRequests = []
    }

    // URLProtocol overrides

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    /// URLSession 会把 `httpBody` 转成 `httpBodyStream`，导致记录的 URLRequest.httpBody 为 nil。
    /// 这里在记录时把 stream 回读成 Data 再写回 httpBody，方便测试断言。
    private static func materializeBody(_ request: URLRequest) -> URLRequest {
        if request.httpBody != nil { return request }
        guard let stream = request.httpBodyStream else { return request }
        var mutable = request
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        mutable.httpBody = data
        return mutable
    }

    override func startLoading() {
        let materialized = Self.materializeBody(request)
        Self.lock.lock()
        Self.recordedRequests.append(materialized)
        let h = Self.handler
        Self.lock.unlock()

        guard let h else {
            client?.urlProtocol(self, didFailWithError: NSError(domain: "TestURLProtocol", code: -1))
            return
        }
        let (status, data, headers) = h(materialized)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension URLSessionConfiguration {
    static func testDefault() -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [TestURLProtocol.self] + (c.protocolClasses ?? [])
        return c
    }
}

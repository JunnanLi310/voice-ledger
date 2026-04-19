import XCTest
@testable import LedgerKit

final class SSEClientTests: XCTestCase {

    override func tearDown() {
        TestURLProtocol.reset()
        super.tearDown()
    }

    func testStream_threeEvents_yieldsDictionaries() async throws {
        let body = """
        data: {"type":"started","round":0}

        data: {"type":"tool_start","round":1,"call_id":"1.0","tool":"search_stock_by_code","brief":"查询 \\"腾讯\\""}

        data: {"type":"done","result":{"entries":[],"trades":[]}}

        """
        TestURLProtocol.register { _ in
            (status: 200, data: Data(body.utf8), headers: ["Content-Type": "text/event-stream"])
        }
        let session = URLSession(configuration: .testDefault())
        let client = SSEClient(
            baseURL: URL(string: "http://stub.local")!,
            token: "t",
            session: session
        )

        var events: [[String: Any]] = []
        for try await ev in client.stream(path: "/parse/stream", body: DummyBody()) {
            events.append(ev)
        }
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events[0]["type"] as? String, "started")
        XCTAssertEqual(events[1]["type"] as? String, "tool_start")
        XCTAssertEqual(events[1]["call_id"] as? String, "1.0")
        XCTAssertEqual(events[2]["type"] as? String, "done")
    }

    func testStream_http500_throws() async throws {
        TestURLProtocol.register { _ in
            (status: 500, data: Data("err".utf8), headers: [:])
        }
        let session = URLSession(configuration: .testDefault())
        let client = SSEClient(baseURL: URL(string: "http://stub.local")!, token: "t", session: session)

        do {
            for try await _ in client.stream(path: "/parse/stream", body: DummyBody()) {
                XCTFail("should throw before yielding")
            }
            XCTFail("should throw before completing")
        } catch SSEError.http(let status) {
            XCTAssertEqual(status, 500)
        }
    }

    func testStream_http404_throws() async throws {
        TestURLProtocol.register { _ in
            (status: 404, data: Data(), headers: [:])
        }
        let session = URLSession(configuration: .testDefault())
        let client = SSEClient(baseURL: URL(string: "http://stub.local")!, token: "t", session: session)

        do {
            for try await _ in client.stream(path: "/parse/stream", body: DummyBody()) {
                XCTFail("should throw")
            }
            XCTFail("should throw")
        } catch SSEError.http(let status) {
            XCTAssertEqual(status, 404)
        }
    }

    func testStream_partialLinesAndComments_ignoredGracefully() async throws {
        let body = """
        data: {"type":"started","round":0}

        : this is an SSE comment line

        data: malformed{json

        data: {"type":"done","result":{"entries":[],"trades":[]}}

        """
        TestURLProtocol.register { _ in
            (status: 200, data: Data(body.utf8), headers: ["Content-Type": "text/event-stream"])
        }
        let session = URLSession(configuration: .testDefault())
        let client = SSEClient(baseURL: URL(string: "http://stub.local")!, token: "t", session: session)

        var events: [[String: Any]] = []
        for try await ev in client.stream(path: "/parse/stream", body: DummyBody()) {
            events.append(ev)
        }
        // Comments + malformed data lines silently skipped; only valid JSON events delivered.
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[0]["type"] as? String, "started")
        XCTAssertEqual(events[1]["type"] as? String, "done")
    }

    func testStream_authHeaderSent() async throws {
        TestURLProtocol.register { _ in
            (status: 200, data: Data("data: {\"type\":\"done\",\"result\":{\"entries\":[],\"trades\":[]}}\n\n".utf8),
             headers: ["Content-Type": "text/event-stream"])
        }
        let session = URLSession(configuration: .testDefault())
        let client = SSEClient(baseURL: URL(string: "http://stub.local")!, token: "secret-token", session: session)
        for try await _ in client.stream(path: "/parse/stream", body: DummyBody()) {}

        let requests = TestURLProtocol.requests()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "X-Auth-Token"), "secret-token")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Accept"), "text/event-stream")
    }
}

// Test helper body struct
private struct DummyBody: Encodable {
    let text: String = "hello"
    let now_ts: Int = 0
    let tz: String = "Asia/Shanghai"
}

import XCTest
import LedgerKit
import struct LedgerKit.Category
@testable import VoiceLedger

@MainActor
final class OfflineQueueServiceTests: XCTestCase {

    private var store: LedgerStore!

    override func setUpWithError() throws {
        store = try LedgerStore(path: ":memory:")
        // 预置账户+分类供 parse 返回的 entry upsert 通过
        try store.upsertAccount(Account(id: "a1", name: "支付宝", type: .payment, currency: .cny,
                                        initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1))
        try store.upsertCategory(Category(id: "c1", name: "餐饮", kind: .expense, isArchived: false))
    }
    override func tearDown() { store = nil }

    final class FakeParseClient: VoiceParseClient, @unchecked Sendable {
        var shouldFail = false
        var sent: [ParseRequest] = []
        /// 默认返回单笔；设成多个元素可模拟多笔语音。
        var entriesPerCall: Int = 1
        var tradesToReturn: [TradeResult] = []
        func parseVoice(_ req: ParseRequest) async throws -> ParseResponse {
            sent.append(req)
            if shouldFail { throw LedgerClientError.transport("mock") }
            let entries = (0..<entriesPerCall).map { i in
                Entry(
                    id: UUID().uuidString, type: .expense, amount: 35 + Double(i) * 10, currency: .cny,
                    accountId: "a1", categoryId: "c1",
                    occurredAt: req.nowTs, createdAt: req.nowTs + i,
                    status: .confirmed, source: .voice, fxRateToBase: 1.0
                )
            }
            return ParseResponse(entries: entries, trades: tradesToReturn)
        }
    }

    func test_enqueue_persists_on_client_failure() async throws {
        let client = FakeParseClient()
        client.shouldFail = true
        let svc = OfflineQueueService(store: store, client: client)

        let result = await svc.enqueueAndProcess(rawText: "x", recordedAt: 1_000)
        XCTAssertEqual(result, .queued)

        let pending = try store.pendingQueueItems()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending[0].retryCount, 1, "first attempt failed, retry_count=1")
    }

    func test_enqueue_immediately_processes_on_client_success() async throws {
        let client = FakeParseClient()
        let svc = OfflineQueueService(store: store, client: client)

        let result = await svc.enqueueAndProcess(rawText: "今天花了35", recordedAt: 1_000)
        if case .processed(let entries) = result {
            XCTAssertEqual(entries.count, 1)
            XCTAssertEqual(entries[0].amount, 35)
        } else {
            XCTFail("expected processed, got \(result)")
        }

        let pending = try store.pendingQueueItems()
        XCTAssertEqual(pending.count, 0, "成功后应从队列删除")
        let entries = try store.listEntries(since: 0, limit: 10)
        XCTAssertEqual(entries.count, 1)
    }

    func test_multi_entry_processed_result() async throws {
        let client = FakeParseClient()
        client.entriesPerCall = 3
        let svc = OfflineQueueService(store: store, client: client)

        let result = await svc.enqueueAndProcess(rawText: "三笔语音", recordedAt: 1_000)
        guard case .processed(let entries) = result else {
            XCTFail("expected processed, got \(result)")
            return
        }
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(try store.listEntries(since: 0, limit: 10).count, 3)
    }

    func test_drain_retries_all_pending_items() async throws {
        // 预先塞两条进队列
        _ = try store.enqueue(rawText: "first", recordedAt: 1_000)
        _ = try store.enqueue(rawText: "second", recordedAt: 2_000)

        let client = FakeParseClient()
        let svc = OfflineQueueService(store: store, client: client)
        let processed = await svc.drain()
        XCTAssertEqual(processed, 2)
        XCTAssertEqual(client.sent.count, 2)
        XCTAssertEqual(try store.pendingQueueItems().count, 0)
    }

    func test_drain_keeps_failing_items_and_increments_retry() async throws {
        _ = try store.enqueue(rawText: "stubborn", recordedAt: 1_000)
        let client = FakeParseClient()
        client.shouldFail = true
        let svc = OfflineQueueService(store: store, client: client)
        let processed = await svc.drain()
        XCTAssertEqual(processed, 0)
        let pending = try store.pendingQueueItems()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending[0].retryCount, 1)
        XCTAssertNotNil(pending[0].lastError)
    }

    func test_drain_without_client_returns_zero() async throws {
        _ = try store.enqueue(rawText: "x", recordedAt: 1)
        let svc = OfflineQueueService(store: store, client: nil)
        let processed = await svc.drain()
        XCTAssertEqual(processed, 0, "没 client 什么也不发生")
    }
}

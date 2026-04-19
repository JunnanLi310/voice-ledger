import Foundation
import LedgerKit

/// 队列处理结果。M5a：单次语音可能产生多笔，processed 带数组。
public enum OfflineQueueResult: Equatable {
    case processed([Entry])
    case queued
    case clientMissing

    public static func == (l: OfflineQueueResult, r: OfflineQueueResult) -> Bool {
        switch (l, r) {
        case (.queued, .queued), (.clientMissing, .clientMissing): return true
        case (.processed(let a), .processed(let b)): return a.map(\.id) == b.map(\.id)
        default: return false
        }
    }
}

@MainActor
final class OfflineQueueService {

    private let store: LedgerStore
    private let clientOverride: VoiceParseClient?
    private weak var envRef: AppEnvironment?

    init(store: LedgerStore, client: VoiceParseClient? = nil) {
        self.store = store
        self.clientOverride = client
    }

    init(env: AppEnvironment) {
        self.store = env.store
        self.clientOverride = nil
        self.envRef = env
    }

    private var effectiveClient: VoiceParseClient? {
        clientOverride ?? envRef?.client
    }

    /// 立刻尝试处理一条新文本。成功 → entry 数组入账；失败 → 入队（retry_count=1）。
    /// M5d：如果 /parse 还返回了 trades（买卖），把 trade 的 entry 一起入账,holding 也本地 upsert。
    /// `idempotencyKey` 用于 SSE 中断 fallback 场景,同 key 服务端走缓存不重跑。
    @discardableResult
    func enqueueAndProcess(
        rawText: String, recordedAt: Int, idempotencyKey: String? = nil
    ) async -> OfflineQueueResult {
        guard let client = effectiveClient else {
            _ = (try? store.enqueue(rawText: rawText, recordedAt: recordedAt))
            return .clientMissing
        }
        do {
            let resp = try await client.parseVoice(
                ParseRequest(
                    text: rawText, nowTs: recordedAt,
                    tz: TimeZone.current.identifier,
                    idempotencyKey: idempotencyKey
                )
            )
            let allEntries = _applyParseResponse(resp)
            return .processed(allEntries)
        } catch {
            let id = (try? store.enqueue(rawText: rawText, recordedAt: recordedAt)) ?? ""
            if !id.isEmpty {
                try? store.markFailure(id: id, error: String(describing: error))
            }
            return .queued
        }
    }

    /// upsert entries + trade entries 到本地,trade holdings 也 upsert。
    /// 返回所有 entry（给 UI 吐司用）。
    private func _applyParseResponse(_ resp: ParseResponse) -> [Entry] {
        var all: [Entry] = []
        for e in resp.entries {
            try? store.upsertEntry(e)
            all.append(e)
        }
        for trade in resp.trades {
            try? store.upsertEntry(trade.entry)
            all.append(trade.entry)
            if let h = trade.holding {
                try? store.upsertHolding(h)
            } else {
                // holding 为 nil 意味着清仓 → 本地也要删（按 account+symbol）
                // 这里没 id，需要先查。简单做法：同步会拉最新状态，暂不处理。
            }
        }
        return all
    }

    /// 跑一遍队列：对每条待处理 raw_text 试调 /parse，成功就删、失败就 markFailure。
    /// 返回成功处理的**队列条目数**（不是 entry 数）。
    @discardableResult
    func drain() async -> Int {
        guard let client = effectiveClient else { return 0 }
        let items: [LedgerStore.QueueItem]
        do { items = try store.pendingQueueItems() }
        catch { return 0 }

        var processed = 0
        var anyNewEntry = false
        for item in items {
            do {
                let resp = try await client.parseVoice(
                    ParseRequest(text: item.rawText, nowTs: item.recordedAt,
                                 tz: TimeZone.current.identifier)
                )
                let all = _applyParseResponse(resp)
                if !all.isEmpty { anyNewEntry = true }
                try? store.removeFromQueue(id: item.id)
                processed += 1
            } catch {
                try? store.markFailure(id: item.id, error: String(describing: error))
            }
        }
        if anyNewEntry {
            envRef?.bumpDataVersion()
        }
        return processed
    }
}

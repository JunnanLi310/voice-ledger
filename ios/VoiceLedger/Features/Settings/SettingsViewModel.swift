import Foundation
import Observation
import LedgerKit

@Observable
@MainActor
final class SettingsViewModel {
    enum ConnectionState: Equatable {
        case unknown
        case testing
        case online(version: String)
        case offline(reason: String)
    }

    var urlText: String
    var tokenText: String
    var connectionState: ConnectionState = .unknown
    var lastError: String?

    private let env: AppEnvironment

    init(env: AppEnvironment) {
        self.env = env
        self.urlText = env.config.baseURL?.absoluteString ?? ""
        self.tokenText = env.config.authToken
    }

    /// 将表单值写回 config、持久化、重建 client。
    /// 返回成功与否（失败时设置 lastError）。
    @discardableResult
    func save() -> Bool {
        lastError = nil
        connectionState = .unknown
        var draft = env.config
        draft.setBaseURLString(urlText)
        draft.authToken = tokenText

        if !urlText.trimmingCharacters(in: .whitespaces).isEmpty && draft.baseURL == nil {
            lastError = "URL 格式不正确（需 http:// 或 https://）"
            return false
        }

        draft.save()
        env.config = draft
        env.rebuildClient()
        return true
    }

    /// M5c：恢复默认分类。调服务端 seed_defaults（幂等），然后本地重 sync 拉新分类。
    /// 返回值写到 `seedResult` 给 UI 显示（"已添加 N 条"或"分类已是完整状态"）。
    var seedResult: String?

    // MARK: - Editorial Finance Redesign (2026-04-18): hero 卡支撑数据

    /// 最近一次 testConnection 测得的响应时间（毫秒）。testing 态时清空。
    var latencyMs: Int?

    /// 最近一次成功 syncAll 的时间戳（由 ConnectionStatusHero 读）。
    /// 本 spec 不主动维护——保留 nil 作为 "no data"，等后续接入 SyncCoordinator 后再填。
    var lastSyncAt: Date?

    /// 离线队列长度——spec 暂用 0 作为占位；后续 OfflineQueueService 加 `pendingCount()` 后再接。
    var offlineQueueCount: Int = 0

    /// 从 urlText 里剥掉 scheme + port，拿裸 host（Bloomberg hero 展示用）。
    var hostFromURL: String {
        let trimmed = urlText.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: trimmed), let h = url.host else {
            if trimmed.isEmpty { return "" }
            let noScheme = trimmed
                .replacingOccurrences(of: "http://", with: "")
                .replacingOccurrences(of: "https://", with: "")
            if let colon = noScheme.firstIndex(of: ":") {
                return String(noScheme[..<colon])
            }
            return noScheme
        }
        return h
    }

    /// 连接是否在线（hero 色 / 动画用）。
    var isOnline: Bool {
        if case .online = connectionState { return true }
        return false
    }

    func seedDefaultCategories() async {
        seedResult = nil
        lastError = nil
        guard let client = env.client else {
            lastError = "未连接后端，请先保存配置"
            return
        }
        do {
            let added = try await client.seedDefaultCategories()
            // 同步一次把新分类落到本地
            let coord = SyncCoordinator(store: env.store, client: client)
            try await coord.syncAll()
            env.bumpDataVersion()
            seedResult = added == 0
                ? "分类已完整，无需恢复"
                : "已添加 \(added) 条默认分类"
        } catch {
            lastError = "恢复失败：\(error)"
        }
    }

    /// 按当前 env.client（保存后的配置）发一个 /health 看是否通。
    func testConnection() async {
        guard let client = env.client else {
            connectionState = .offline(reason: "未配置后端")
            latencyMs = nil
            return
        }
        connectionState = .testing
        latencyMs = nil
        let start = Date()
        do {
            let h = try await client.health()
            latencyMs = Int(Date().timeIntervalSince(start) * 1000)
            connectionState = .online(version: h.version)
        } catch LedgerClientError.unauthenticated {
            connectionState = .offline(reason: "Token 无效")
        } catch LedgerClientError.transport(let msg) {
            connectionState = .offline(reason: "网络不通: \(msg)")
        } catch {
            connectionState = .offline(reason: String(describing: error))
        }
    }
}

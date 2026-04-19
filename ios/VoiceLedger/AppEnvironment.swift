import Foundation
import Observation
import LedgerKit

/// 应用级依赖容器。使用 @Observable 让 View 能响应 client 的 nil→非 nil 变化
/// （后端配置完成后激活同步能力）。
@Observable
@MainActor
final class AppEnvironment {
    let store: LedgerStore
    var client: LedgerClient?
    var sseClient: SSEClient?
    var config: BackendConfig

    /// 每次 entry CRUD（新增/更新/删除/同步）后 bump 一次。
    /// 各 Tab 的 VM 通过 `.task(id: env.dataVersion)` 监听，触发 reload。
    /// 修 bug：之前账户 Tab 的余额依赖动态 DB 查询，SwiftUI 不跟踪 DB 状态，导致录音后账户余额不更新。
    var dataVersion: Int = 0

    init(store: LedgerStore, config: BackendConfig, client: LedgerClient? = nil) {
        self.store = store
        self.config = config
        self.client = client
        self.sseClient = Self.buildSSE(config: config)
    }

    /// entry CRUD 成功后调用，各 Tab 会自动 reload。
    func bumpDataVersion() {
        dataVersion &+= 1
    }

    /// 删除 trade-linked entry 后重新同步 holdings 到本地。服务端 DELETE 可能精确反扣
    /// 数量、重算 avg_cost、或删整个 holding。no-op 时(client nil 或网络失败)保留本地。
    func resyncHoldings() async {
        guard let client,
              let fresh = try? await client.listHoldings(accountId: nil) else { return }
        let localAll = (try? store.listHoldings()) ?? []
        let freshIds = Set(fresh.map(\.id))
        for old in localAll where !freshIds.contains(old.id) {
            try? store.deleteHolding(id: old.id)
        }
        for h in fresh { try? store.upsertHolding(h) }
    }

    /// 用当前 config 构造 client；若 URL/Token 缺失则 client = nil。
    func rebuildClient() {
        guard let url = config.baseURL, !config.authToken.isEmpty else {
            client = nil
            sseClient = nil
            return
        }
        client = LedgerClient(baseURL: url, authToken: config.authToken)
        sseClient = SSEClient(baseURL: url, token: config.authToken)
    }

    private static func buildSSE(config: BackendConfig) -> SSEClient? {
        guard let url = config.baseURL, !config.authToken.isEmpty else { return nil }
        return SSEClient(baseURL: url, token: config.authToken)
    }
}

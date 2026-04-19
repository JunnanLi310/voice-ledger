import Foundation
import Observation
import LedgerKit

protocol FXClient: Sendable {
    func fetchFXLatest() async throws -> FXLatestResponse
    func fetchFXTrend(quote: Currency, days: Int) async throws -> FXTrendResponse
}

extension LedgerClient: FXClient {}

@Observable
@MainActor
final class FXViewModel {
    var items: [FXRateItem] = []
    var trends: [Currency: [FXTrendSample]] = [:]
    var lastError: String?

    private let env: AppEnvironment
    private let clientOverride: FXClient?

    init(env: AppEnvironment, client: FXClient? = nil) {
        self.env = env
        self.clientOverride = client
    }

    private var client: FXClient? { clientOverride ?? env.client }

    func loadLatest() async {
        lastError = nil
        guard let client else {
            lastError = "未连接后端"
            return
        }
        do {
            let resp = try await client.fetchFXLatest()
            items = resp.rates
        } catch {
            lastError = "获取汇率失败：\(error)"
        }
    }

    func loadTrends(days: Int = 7) async {
        guard let client else { return }
        var next: [Currency: [FXTrendSample]] = [:]
        for item in items {
            guard item.rate != nil else { continue }
            do {
                let t = try await client.fetchFXTrend(quote: item.quote, days: days)
                next[item.quote] = t.samples.reversed()  // UI 要升序画图
            } catch {
                // 单个趋势失败不打断整体
            }
        }
        trends = next
    }
}

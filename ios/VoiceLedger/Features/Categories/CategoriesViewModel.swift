import Foundation
import Observation
import LedgerKit
import struct LedgerKit.Category

public protocol CategoriesClient: Sendable {
    func createCategory(_ req: CategoryCreateRequest) async throws -> Category
}

extension LedgerClient: CategoriesClient {}

@Observable
@MainActor
final class CategoriesViewModel {
    var expense: [Category] = []
    var income: [Category] = []
    var lastError: String?

    /// 所有本月（含当月 1 号 00:00 起）已确认的 entries 缓存——hero stats 用。
    private var monthEntries: [Entry] = []

    private let env: AppEnvironment
    private let clientOverride: CategoriesClient?

    init(env: AppEnvironment, client: CategoriesClient? = nil) {
        self.env = env
        self.clientOverride = client
    }

    private var client: CategoriesClient? { clientOverride ?? env.client }

    func reload() {
        do {
            let all = try env.store.listCategories()
            expense = all.filter { $0.kind == .expense }
            income = all.filter { $0.kind == .income }

            let monthStart = Self.currentMonthStart()
            let cutoff = Int(monthStart.timeIntervalSince1970)
            // LedgerStore.listEntries 签名是 (since:limit:)——传 0 + 一个很大 limit 拿全量，再本地过滤。
            monthEntries = try env.store.listEntries(since: 0, limit: 100_000).filter {
                $0.occurredAt >= cutoff && $0.status == .confirmed
            }
        } catch {
            lastError = "读取本地分类失败: \(error)"
        }
    }

    // MARK: - Hero stats (Editorial Finance Redesign 2026-04-18)

    func monthlyTotal(kind: CategoryKind) -> Double {
        let type: EntryType = (kind == .expense) ? .expense : .income
        return monthEntries.filter { $0.type == type }.reduce(0) { $0 + $1.amount }
    }

    func distinctCategoriesUsed(kind: CategoryKind) -> Int {
        let type: EntryType = (kind == .expense) ? .expense : .income
        let ids = monthEntries.filter { $0.type == type }.compactMap { $0.categoryId }
        return Set(ids).count
    }

    func monthEntryCount(kind: CategoryKind) -> Int {
        let type: EntryType = (kind == .expense) ? .expense : .income
        return monthEntries.filter { $0.type == type }.count
    }

    private static func currentMonthStart() -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let comps = cal.dateComponents([.year, .month], from: Date())
        return cal.date(from: comps) ?? Date(timeIntervalSince1970: 0)
    }

    // MARK: - Create

    @discardableResult
    func create(
        name: String,
        kind: CategoryKind,
        iconName: String? = nil,
        iconColor: String? = nil
    ) async -> Bool {
        lastError = nil
        guard let client else {
            lastError = "未连接后端，请先在设置里配置"
            return false
        }
        do {
            let c = try await client.createCategory(
                CategoryCreateRequest(name: name, kind: kind, iconName: iconName, iconColor: iconColor)
            )
            try env.store.upsertCategory(c)
            reload()
            return true
        } catch {
            lastError = "创建失败: \(error)"
            return false
        }
    }
}

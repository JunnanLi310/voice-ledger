import Foundation
import Observation
import LedgerKit

public protocol ManualEntryClient: Sendable {
    func createManualEntry(_ req: EntryManualRequest) async throws -> Entry
}

extension LedgerClient: ManualEntryClient {}

@Observable
@MainActor
final class ManualEntryViewModel {
    // 表单状态
    var type: EntryType = .expense
    var amountText: String = ""
    var currency: Currency = .cny
    var accountId: String?
    var counterAccountId: String?
    var categoryId: String?
    var merchant: String = ""
    var note: String = ""
    var occurredAt: Date = Date()

    var lastError: String?

    private let env: AppEnvironment
    private let clientOverride: ManualEntryClient?

    init(env: AppEnvironment, client: ManualEntryClient? = nil) {
        self.env = env
        self.clientOverride = client
    }

    private var client: ManualEntryClient? { clientOverride ?? env.client }

    @discardableResult
    func submit() async -> Bool {
        lastError = nil

        guard let client else {
            lastError = "未连接后端"
            return false
        }

        guard let amount = Double(amountText.trimmingCharacters(in: .whitespaces)), amount > 0 else {
            lastError = "金额不正确"
            return false
        }

        guard let accountId, !accountId.isEmpty else {
            lastError = "请选择账户"
            return false
        }

        let effectiveCategory: String?
        let effectiveCounter: String?
        switch type {
        case .expense, .income:
            guard let cat = categoryId, !cat.isEmpty else {
                lastError = "请选择分类"
                return false
            }
            effectiveCategory = cat
            effectiveCounter = nil
        case .transfer:
            guard let counter = counterAccountId, !counter.isEmpty else {
                lastError = "转账必须选目标账户"
                return false
            }
            guard counter != accountId else {
                lastError = "目标账户不能和源账户相同"
                return false
            }
            effectiveCategory = nil
            effectiveCounter = counter
        }

        let req = EntryManualRequest(
            type: type, amount: amount, currency: currency,
            accountId: accountId,
            counterAccountId: effectiveCounter,
            categoryId: effectiveCategory,
            merchant: merchant.isEmpty ? nil : merchant,
            note: note.isEmpty ? nil : note,
            occurredAt: Int(occurredAt.timeIntervalSince1970)
        )

        do {
            let saved = try await client.createManualEntry(req)
            try env.store.upsertEntry(saved)
            env.bumpDataVersion()
            return true
        } catch {
            lastError = "保存失败: \(error)"
            return false
        }
    }
}

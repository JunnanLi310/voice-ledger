import XCTest
@testable import LedgerKit

final class ModelTests: XCTestCase {
    func test_currency_raw_values_match_server() {
        XCTAssertEqual(Currency.cny.rawValue, "CNY")
        XCTAssertEqual(Currency.usd.rawValue, "USD")
        XCTAssertEqual(Currency.hkd.rawValue, "HKD")
        XCTAssertEqual(Currency.sgd.rawValue, "SGD")
        XCTAssertEqual(Currency.jpy.rawValue, "JPY")
        XCTAssertEqual(Currency.krw.rawValue, "KRW")
        XCTAssertEqual(Currency.eur.rawValue, "EUR")
    }

    func test_currency_all_cases_count() {
        XCTAssertEqual(Currency.allCases.count, 7)
    }

    func test_currency_decodes_from_server_string() throws {
        let json = #""CNY""#.data(using: .utf8)!
        let c = try JSONDecoder().decode(Currency.self, from: json)
        XCTAssertEqual(c, .cny)
    }

    // MARK: Account

    func test_accountType_raw_values_match_server() {
        XCTAssertEqual(AccountType.cash.rawValue, "cash")
        XCTAssertEqual(AccountType.bank.rawValue, "bank")
        XCTAssertEqual(AccountType.payment.rawValue, "payment")
        XCTAssertEqual(AccountType.credit.rawValue, "credit")
        XCTAssertEqual(AccountType.investment.rawValue, "investment")
    }

    func test_account_decodes_from_server_json() throws {
        let json = """
        {
          "id": "acc-1",
          "name": "支付宝",
          "type": "payment",
          "currency": "CNY",
          "initial_balance": 100.0,
          "is_archived": false,
          "created_at": 1700000000,
          "updated_at": 1700000001
        }
        """.data(using: .utf8)!
        let a = try JSONDecoder.ledger.decode(Account.self, from: json)
        XCTAssertEqual(a.id, "acc-1")
        XCTAssertEqual(a.name, "支付宝")
        XCTAssertEqual(a.type, .payment)
        XCTAssertEqual(a.currency, .cny)
        XCTAssertEqual(a.initialBalance, 100.0)
        XCTAssertFalse(a.isArchived)
        XCTAssertEqual(a.createdAt, 1700000000)
    }

    func test_account_encodes_to_server_json() throws {
        let a = Account(
            id: "acc-2", name: "微信", type: .payment, currency: .cny,
            initialBalance: 0, isArchived: false,
            createdAt: 100, updatedAt: 100
        )
        let data = try JSONEncoder.ledger.encode(a)
        let dict = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(dict["id"] as? String, "acc-2")
        XCTAssertEqual(dict["initial_balance"] as? Double, 0)
        XCTAssertEqual(dict["is_archived"] as? Bool, false)
    }

    // MARK: Category

    func test_categoryKind_raw_values() {
        XCTAssertEqual(CategoryKind.expense.rawValue, "expense")
        XCTAssertEqual(CategoryKind.income.rawValue, "income")
    }

    func test_category_decodes_from_server_json() throws {
        let json = """
        {"id":"cat-1","name":"餐饮","kind":"expense","is_archived":false}
        """.data(using: .utf8)!
        let c = try JSONDecoder.ledger.decode(Category.self, from: json)
        XCTAssertEqual(c.id, "cat-1")
        XCTAssertEqual(c.name, "餐饮")
        XCTAssertEqual(c.kind, .expense)
        XCTAssertFalse(c.isArchived)
    }

    // MARK: Category icons (M6 R1)

    func test_category_decodes_icon_fields() throws {
        let json = """
        {"id":"cat-1","name":"餐饮","kind":"expense","is_archived":false,
         "icon_name":"fork.knife","icon_color":"orange"}
        """.data(using: .utf8)!
        let c = try JSONDecoder.ledger.decode(Category.self, from: json)
        XCTAssertEqual(c.iconName, "fork.knife")
        XCTAssertEqual(c.iconColor, "orange")
    }

    func test_category_icon_fields_optional() throws {
        let json = """
        {"id":"cat-1","name":"Old","kind":"expense","is_archived":false}
        """.data(using: .utf8)!
        let c = try JSONDecoder.ledger.decode(Category.self, from: json)
        XCTAssertNil(c.iconName)
        XCTAssertNil(c.iconColor)
    }

    // MARK: Entry

    func test_entryType_raw_values() {
        XCTAssertEqual(EntryType.expense.rawValue, "expense")
        XCTAssertEqual(EntryType.income.rawValue, "income")
        XCTAssertEqual(EntryType.transfer.rawValue, "transfer")
    }

    func test_entryStatus_raw_values() {
        XCTAssertEqual(EntryStatus.confirmed.rawValue, "confirmed")
        XCTAssertEqual(EntryStatus.pendingReview.rawValue, "pending_review")
        XCTAssertEqual(EntryStatus.failed.rawValue, "failed")
    }

    func test_entrySource_raw_values() {
        XCTAssertEqual(EntrySource.voice.rawValue, "voice")
        XCTAssertEqual(EntrySource.manual.rawValue, "manual")
        XCTAssertEqual(EntrySource.imported.rawValue, "imported")
    }

    func test_entry_decodes_from_server_json() throws {
        let json = """
        {
          "id": "e-1", "type": "expense", "amount": 35.0, "currency": "CNY",
          "account_id": "a-1", "counter_account_id": null, "category_id": "c-1",
          "merchant": "星巴克", "note": null,
          "occurred_at": 1700000000, "created_at": 1700000010,
          "status": "confirmed", "source": "manual",
          "suggested_category": null, "raw_text": null, "llm_meta": null,
          "fx_rate_to_base": 1.0
        }
        """.data(using: .utf8)!
        let e = try JSONDecoder.ledger.decode(Entry.self, from: json)
        XCTAssertEqual(e.id, "e-1")
        XCTAssertEqual(e.type, .expense)
        XCTAssertEqual(e.amount, 35.0)
        XCTAssertEqual(e.currency, .cny)
        XCTAssertEqual(e.categoryId, "c-1")
        XCTAssertEqual(e.merchant, "星巴克")
        XCTAssertEqual(e.status, .confirmed)
        XCTAssertEqual(e.source, .manual)
        XCTAssertEqual(e.fxRateToBase, 1.0)
    }

    func test_entry_signed_amount_expense_is_negative() {
        let e = Entry.makeTest(type: .expense, amount: 35)
        XCTAssertEqual(e.signedAmount(for: "a-1"), -35)
    }

    func test_entry_signed_amount_income_is_positive() {
        let e = Entry.makeTest(type: .income, amount: 1000)
        XCTAssertEqual(e.signedAmount(for: "a-1"), 1000)
    }

    func test_entry_signed_amount_transfer_source_negative_target_positive() {
        let e = Entry.makeTest(type: .transfer, amount: 500,
                               accountId: "a-src", counterAccountId: "a-dst")
        XCTAssertEqual(e.signedAmount(for: "a-src"), -500)
        XCTAssertEqual(e.signedAmount(for: "a-dst"), 500)
        XCTAssertEqual(e.signedAmount(for: "a-other"), 0)
    }
}

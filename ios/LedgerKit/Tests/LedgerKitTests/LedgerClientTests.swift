import XCTest
@testable import LedgerKit

final class LedgerClientTests: XCTestCase {
    var client: LedgerClient!

    override func setUp() {
        let session = URLSession(configuration: .testDefault())
        client = LedgerClient(
            baseURL: URL(string: "https://mac.test:8000")!,
            authToken: "secret-xyz",
            session: session
        )
    }

    override func tearDown() {
        TestURLProtocol.reset()
    }

    func test_health_succeeds() async throws {
        TestURLProtocol.register { req in
            XCTAssertEqual(req.url?.path, "/health")
            let body = #"{"status":"ok","version":"0.1.0"}"#.data(using: .utf8)!
            return (200, body, ["Content-Type": "application/json"])
        }
        let h = try await client.health()
        XCTAssertEqual(h.status, "ok")
        XCTAssertEqual(h.version, "0.1.0")
    }

    func test_auth_token_is_sent_as_header() async throws {
        TestURLProtocol.register { _ in
            (200, #"{"status":"ok","version":"0.1.0"}"#.data(using: .utf8)!, [:])
        }
        _ = try? await client.health()
        let requests = TestURLProtocol.requests()
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "X-Auth-Token"), "secret-xyz")
    }

    func test_401_throws_unauthenticated() async {
        TestURLProtocol.register { _ in
            (401, Data(), [:])
        }
        do {
            _ = try await client.health()
            XCTFail("expected throw")
        } catch LedgerClientError.unauthenticated {
            // expected
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    func test_500_throws_server() async {
        TestURLProtocol.register { _ in (500, Data(), [:]) }
        do {
            _ = try await client.health()
            XCTFail("expected throw")
        } catch LedgerClientError.server(let status, _) {
            XCTAssertEqual(status, 500)
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    // MARK: Accounts

    func test_list_accounts_parses_array() async throws {
        TestURLProtocol.register { req in
            XCTAssertEqual(req.url?.path, "/accounts")
            XCTAssertEqual(req.httpMethod, "GET")
            let body = """
            [{"id":"a1","name":"支付宝","type":"payment","currency":"CNY","initial_balance":0,"is_archived":false,"created_at":1,"updated_at":1}]
            """.data(using: .utf8)!
            return (200, body, [:])
        }
        let list = try await client.listAccounts()
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].name, "支付宝")
    }

    func test_create_account_sends_and_parses() async throws {
        TestURLProtocol.register { req in
            XCTAssertEqual(req.url?.path, "/accounts")
            XCTAssertEqual(req.httpMethod, "POST")
            let body = """
            {"id":"a1","name":"支付宝","type":"payment","currency":"CNY","initial_balance":100,"is_archived":false,"created_at":1,"updated_at":1}
            """.data(using: .utf8)!
            return (200, body, [:])
        }
        let created = try await client.createAccount(
            AccountCreateRequest(name: "支付宝", type: .payment, currency: .cny, initialBalance: 100)
        )
        XCTAssertEqual(created.id, "a1")
        XCTAssertEqual(created.initialBalance, 100)

        // 校验请求体里 snake_case
        let reqBody = TestURLProtocol.requests().first?.httpBody
        let dict = try JSONSerialization.jsonObject(with: reqBody!) as! [String: Any]
        XCTAssertEqual(dict["initial_balance"] as? Double, 100)
    }

    // MARK: Categories

    func test_list_categories_parses_array() async throws {
        TestURLProtocol.register { _ in
            (200, """
            [{"id":"c1","name":"餐饮","kind":"expense","is_archived":false}]
            """.data(using: .utf8)!, [:])
        }
        let list = try await client.listCategories()
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].kind, .expense)
    }

    func test_create_category_sends_and_parses() async throws {
        TestURLProtocol.register { req in
            XCTAssertEqual(req.url?.path, "/categories")
            XCTAssertEqual(req.httpMethod, "POST")
            return (200, """
            {"id":"c1","name":"餐饮","kind":"expense","is_archived":false}
            """.data(using: .utf8)!, [:])
        }
        let created = try await client.createCategory(
            CategoryCreateRequest(name: "餐饮", kind: .expense)
        )
        XCTAssertEqual(created.id, "c1")
    }

    // M6 R1: icon 字段端到端
    func test_list_categories_preserves_icons() async throws {
        TestURLProtocol.register { _ in
            (200, """
            [{"id":"c1","name":"餐饮","kind":"expense","is_archived":false,
              "icon_name":"fork.knife","icon_color":"orange"}]
            """.data(using: .utf8)!, [:])
        }
        let list = try await client.listCategories()
        XCTAssertEqual(list.first?.iconName, "fork.knife")
        XCTAssertEqual(list.first?.iconColor, "orange")
    }

    func test_create_category_sends_icon_in_body() async throws {
        TestURLProtocol.register { req in
            let body = try! JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
            XCTAssertEqual(body["icon_name"] as? String, "star.fill")
            XCTAssertEqual(body["icon_color"] as? String, "yellow")
            return (200, """
            {"id":"c1","name":"X","kind":"expense","is_archived":false,
             "icon_name":"star.fill","icon_color":"yellow"}
            """.data(using: .utf8)!, [:])
        }
        let created = try await client.createCategory(
            CategoryCreateRequest(name: "X", kind: .expense, iconName: "star.fill", iconColor: "yellow")
        )
        XCTAssertEqual(created.iconName, "star.fill")
    }

    // MARK: Entries

    func test_list_entries_with_since_and_limit() async throws {
        TestURLProtocol.register { req in
            XCTAssertEqual(req.url?.path, "/entries")
            XCTAssertTrue(req.url?.query?.contains("since=100") ?? false)
            XCTAssertTrue(req.url?.query?.contains("limit=5") ?? false)
            return (200, "[]".data(using: .utf8)!, [:])
        }
        let list = try await client.listEntries(since: 100, limit: 5)
        XCTAssertEqual(list.count, 0)
    }

    func test_create_manual_entry_sends_body_and_parses() async throws {
        TestURLProtocol.register { req in
            XCTAssertEqual(req.url?.path, "/entries/manual")
            XCTAssertEqual(req.httpMethod, "POST")
            let reqBody = try! JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
            XCTAssertEqual(reqBody["type"] as? String, "expense")
            XCTAssertEqual(reqBody["account_id"] as? String, "a1")
            XCTAssertEqual(reqBody["category_id"] as? String, "c1")

            let respBody = """
            {"id":"e1","type":"expense","amount":35,"currency":"CNY",
             "account_id":"a1","counter_account_id":null,"category_id":"c1",
             "merchant":null,"note":null,"occurred_at":1700000000,"created_at":1700000010,
             "status":"confirmed","source":"manual","suggested_category":null,
             "raw_text":null,"llm_meta":null,"fx_rate_to_base":1.0}
            """.data(using: .utf8)!
            return (200, respBody, [:])
        }

        let created = try await client.createManualEntry(
            EntryManualRequest(
                type: .expense, amount: 35, currency: .cny,
                accountId: "a1", categoryId: "c1",
                occurredAt: 1_700_000_000
            )
        )
        XCTAssertEqual(created.id, "e1")
        XCTAssertEqual(created.status, .confirmed)
        XCTAssertEqual(created.fxRateToBase, 1.0)
    }

    func test_delete_entry_sends_delete() async throws {
        TestURLProtocol.register { req in
            XCTAssertEqual(req.url?.path, "/entries/e-x")
            XCTAssertEqual(req.httpMethod, "DELETE")
            return (204, Data(), [:])
        }
        try await client.deleteEntry(id: "e-x")
    }

    func test_listEntries_propagates_400_as_badRequest() async {
        TestURLProtocol.register { _ in
            (400, Data("bad since".utf8), [:])
        }
        do {
            _ = try await client.listEntries(since: -1, limit: 5)
            XCTFail("expected throw")
        } catch LedgerClientError.badRequest(let msg) {
            XCTAssertTrue(msg.contains("bad since"))
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    func test_deleteEntry_rejects_200_with_body() async {
        TestURLProtocol.register { _ in
            (200, Data("unexpected body".utf8), [:])
        }
        do {
            try await client.deleteEntry(id: "e-x")
            XCTFail("expected throw")
        } catch LedgerClientError.server(let status, _) {
            XCTAssertEqual(status, 200)
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    func test_deleteAccount_sends_DELETE() async throws {
        var receivedPath: String?
        var receivedMethod: String?
        TestURLProtocol.register { req in
            receivedPath = req.url?.path
            receivedMethod = req.httpMethod
            return (204, Data(), [:])
        }
        try await client.deleteAccount(id: "a-xyz")
        XCTAssertEqual(receivedPath, "/accounts/a-xyz")
        XCTAssertEqual(receivedMethod, "DELETE")
    }

    // MARK: Balance Adjust (M11)

    func test_adjustBalance_encodes_snake_case_payload() async throws {
        TestURLProtocol.register { req in
            XCTAssertEqual(req.url?.path, "/accounts/acc-123/adjust-balance")
            XCTAssertEqual(req.httpMethod, "POST")
            let body = req.httpBody!
            let json = try! JSONSerialization.jsonObject(with: body) as! [String: Any]
            XCTAssertEqual(json["target_balance"] as? Double, 1200.5)
            XCTAssertEqual(json["note"] as? String, "券商 Q1 利息")
            let resp = """
            {"account":{"id":"acc-123","name":"招行","type":"bank","currency":"CNY","initial_balance":0,"is_archived":false,"created_at":1,"updated_at":2},"entry_created":null}
            """.data(using: .utf8)!
            return (200, resp, ["Content-Type": "application/json"])
        }
        _ = try await client.adjustBalance(
            accountId: "acc-123", target: 1200.5, note: "券商 Q1 利息"
        )
    }

    func test_adjustBalance_decodes_response_with_entry() async throws {
        TestURLProtocol.register { _ in
            let resp = """
            {"account":{"id":"acc-1","name":"现金","type":"cash","currency":"CNY","initial_balance":0,"is_archived":false,"created_at":1,"updated_at":2},"entry_created":{"id":"e-1","type":"income","amount":200.0,"currency":"CNY","account_id":"acc-1","counter_account_id":null,"category_id":"cat-1","merchant":null,"note":"对账 2026-04-18 21:30","occurred_at":1800000000,"created_at":1800000000,"status":"confirmed","source":"manual","suggested_category":null,"raw_text":null,"llm_meta":"{\\"source\\":\\"balance_adjust\\"}","fx_rate_to_base":1.0,"holding_ref_id":null}}
            """.data(using: .utf8)!
            return (200, resp, ["Content-Type": "application/json"])
        }
        let r = try await client.adjustBalance(accountId: "acc-1", target: 1200, note: nil)
        XCTAssertEqual(r.account.name, "现金")
        XCTAssertNotNil(r.entryCreated)
        XCTAssertEqual(r.entryCreated?.amount, 200.0)
        XCTAssertEqual(r.entryCreated?.type, .income)
        XCTAssertEqual(r.entryCreated?.note, "对账 2026-04-18 21:30")
    }

    // MARK: Parse

    func test_parseVoice_sends_request_and_parses_entries_array() async throws {
        TestURLProtocol.register { req in
            XCTAssertEqual(req.url?.path, "/parse")
            XCTAssertEqual(req.httpMethod, "POST")
            let reqBody = try! JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
            XCTAssertEqual(reqBody["text"] as? String, "今天花了35块")
            XCTAssertEqual(reqBody["tz"] as? String, "Asia/Shanghai")

            let body = """
            {
              "entries": [{
                "id":"e1","type":"expense","amount":35,"currency":"CNY",
                "account_id":"a1","counter_account_id":null,"category_id":"c1",
                "merchant":null,"note":null,
                "occurred_at":1700000000,"created_at":1700000010,
                "status":"pending_review","source":"voice",
                "suggested_category":null,"raw_text":"今天花了35块","llm_meta":null,
                "fx_rate_to_base":1.0,
                "issues":["account not found: '支付宝'"]
              }]
            }
            """.data(using: .utf8)!
            return (200, body, [:])
        }
        let resp = try await client.parseVoice(ParseRequest(
            text: "今天花了35块", nowTs: 1_700_000_000, tz: "Asia/Shanghai"
        ))
        XCTAssertEqual(resp.entries.count, 1)
        XCTAssertEqual(resp.entries[0].id, "e1")
        XCTAssertEqual(resp.entries[0].status, .pendingReview)
        XCTAssertEqual(resp.entries[0].issues, ["account not found: '支付宝'"])
        XCTAssertEqual(resp.trades.count, 0)
    }

    func test_parseVoice_multi_entry_response() async throws {
        TestURLProtocol.register { _ in
            let body = """
            {
              "entries": [
                {
                  "id":"e1","type":"expense","amount":30,"currency":"CNY",
                  "account_id":"a1","counter_account_id":null,"category_id":"c1",
                  "merchant":"星巴克","note":null,
                  "occurred_at":1700000000,"created_at":1700000010,
                  "status":"confirmed","source":"voice",
                  "suggested_category":null,"raw_text":"星巴克30肯德基50","llm_meta":null,
                  "fx_rate_to_base":1.0,"issues":[]
                },
                {
                  "id":"e2","type":"expense","amount":50,"currency":"CNY",
                  "account_id":"a1","counter_account_id":null,"category_id":"c1",
                  "merchant":"肯德基","note":null,
                  "occurred_at":1700000000,"created_at":1700000011,
                  "status":"confirmed","source":"voice",
                  "suggested_category":null,"raw_text":"星巴克30肯德基50","llm_meta":null,
                  "fx_rate_to_base":1.0,"issues":[]
                }
              ]
            }
            """.data(using: .utf8)!
            return (200, body, [:])
        }
        let resp = try await client.parseVoice(ParseRequest(
            text: "星巴克30肯德基50", nowTs: 1_700_000_000
        ))
        XCTAssertEqual(resp.entries.count, 2)
        XCTAssertEqual(resp.entries.map { $0.merchant }, ["星巴克", "肯德基"])
    }

    func test_parseVoice_with_trades_response() async throws {
        TestURLProtocol.register { _ in
            let body = """
            {
              "entries": [],
              "trades": [{
                "holding": {
                  "id":"h1","account_id":"a1","symbol":"AAPL",
                  "quantity":100,"avg_cost":200,
                  "currency":"USD","market":"us",
                  "created_at":1,"updated_at":1
                },
                "entry": {
                  "id":"e-buy","type":"expense","amount":20000,"currency":"USD",
                  "account_id":"a1","counter_account_id":null,"category_id":"c-buy",
                  "merchant":"AAPL","note":"buy",
                  "occurred_at":1,"created_at":1,
                  "status":"confirmed","source":"manual",
                  "suggested_category":null,"raw_text":null,"llm_meta":null,
                  "fx_rate_to_base":7.2,"issues":[]
                }
              }]
            }
            """.data(using: .utf8)!
            return (200, body, [:])
        }
        let resp = try await client.parseVoice(ParseRequest(
            text: "买了100股AAPL 200美元", nowTs: 1
        ))
        XCTAssertEqual(resp.entries.count, 0)
        XCTAssertEqual(resp.trades.count, 1)
        XCTAssertEqual(resp.trades[0].holding?.symbol, "AAPL")
        XCTAssertEqual(resp.trades[0].entry.amount, 20000)
    }

    // MARK: Patch

    func test_patchEntry_sends_patch_and_parses_updated() async throws {
        TestURLProtocol.register { req in
            XCTAssertEqual(req.url?.path, "/entries/e1")
            XCTAssertEqual(req.httpMethod, "PATCH")
            let reqBody = try! JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
            XCTAssertEqual(reqBody["amount"] as? Double, 42.0)

            let respBody = """
            {
              "id":"e1","type":"expense","amount":42,"currency":"CNY",
              "account_id":"a1","counter_account_id":null,"category_id":"c1",
              "merchant":null,"note":null,
              "occurred_at":1700000000,"created_at":1700000010,
              "status":"confirmed","source":"voice",
              "suggested_category":null,"raw_text":null,"llm_meta":null,
              "fx_rate_to_base":1.0
            }
            """.data(using: .utf8)!
            return (200, respBody, [:])
        }

        let updated = try await client.patchEntry(
            id: "e1",
            EntryPatchRequest(amount: 42, status: .confirmed)
        )
        XCTAssertEqual(updated.amount, 42)
        XCTAssertEqual(updated.status, .confirmed)
    }

    // MARK: FX

    func test_fetchFXLatest_parses_items() async throws {
        TestURLProtocol.register { req in
            XCTAssertEqual(req.url?.path, "/fx-rates/latest")
            XCTAssertEqual(req.httpMethod, "GET")
            let body = """
            {
              "base": "CNY",
              "rates": [
                {"quote":"USD","rate":7.2,"fetched_at":1700000000},
                {"quote":"EUR","rate":7.8,"fetched_at":1700000000},
                {"quote":"SGD","rate":null,"fetched_at":null}
              ]
            }
            """.data(using: .utf8)!
            return (200, body, [:])
        }
        let resp = try await client.fetchFXLatest()
        XCTAssertEqual(resp.base, "CNY")
        XCTAssertEqual(resp.rates.count, 3)
        let usd = resp.rates.first(where: { $0.quote == .usd })
        XCTAssertEqual(usd?.rate, 7.2)
        XCTAssertEqual(usd?.fetchedAt, 1_700_000_000)
        let sgd = resp.rates.first(where: { $0.quote == .sgd })
        XCTAssertNil(sgd?.rate)
        XCTAssertNil(sgd?.fetchedAt)
    }

    func test_fetchFXTrend_sends_query_params() async throws {
        TestURLProtocol.register { req in
            XCTAssertEqual(req.url?.path, "/fx-rates")
            XCTAssertTrue(req.url?.query?.contains("quote=USD") ?? false)
            XCTAssertTrue(req.url?.query?.contains("days=7") ?? false)
            let body = """
            {
              "base":"CNY","quote":"USD",
              "samples":[
                {"rate":7.25,"fetched_at":1700200000},
                {"rate":7.20,"fetched_at":1700100000}
              ]
            }
            """.data(using: .utf8)!
            return (200, body, [:])
        }
        let trend = try await client.fetchFXTrend(quote: .usd, days: 7)
        XCTAssertEqual(trend.quote, .usd)
        XCTAssertEqual(trend.samples.count, 2)
        XCTAssertEqual(trend.samples[0].rate, 7.25)
    }
}

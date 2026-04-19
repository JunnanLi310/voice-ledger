import XCTest
import LedgerKit
@testable import VoiceLedger

@MainActor
final class FXViewModelTests: XCTestCase {

    private var store: LedgerStore!

    override func setUpWithError() throws { store = try LedgerStore(path: ":memory:") }
    override func tearDown() { store = nil }

    private func env() -> AppEnvironment {
        AppEnvironment(store: store,
                       config: BackendConfig(defaults: UserDefaults(suiteName: "fxvm-\(UUID().uuidString)")!))
    }

    final class FakeFXClient: FXClient, @unchecked Sendable {
        var latest: FXLatestResponse = .init(base: "CNY", rates: [])
        var trendByQuote: [Currency: FXTrendResponse] = [:]
        var latestCalls = 0
        var trendCalls: [Currency] = []
        func fetchFXLatest() async throws -> FXLatestResponse {
            latestCalls += 1
            return latest
        }
        func fetchFXTrend(quote: Currency, days: Int) async throws -> FXTrendResponse {
            trendCalls.append(quote)
            return trendByQuote[quote] ?? FXTrendResponse(base: "CNY", quote: quote, samples: [])
        }
    }

    func test_loadLatest_populates_items() async {
        let client = FakeFXClient()
        client.latest = FXLatestResponse(base: "CNY", rates: [
            FXRateItem(quote: .usd, rate: 7.2, fetchedAt: 1_700_000_000),
            FXRateItem(quote: .eur, rate: 7.8, fetchedAt: 1_700_000_000),
        ])
        let vm = FXViewModel(env: env(), client: client)
        await vm.loadLatest()
        XCTAssertEqual(vm.items.count, 2)
        XCTAssertEqual(vm.items[0].quote, .usd)
        XCTAssertNil(vm.lastError)
    }

    func test_loadTrends_fetches_each_quote() async {
        let client = FakeFXClient()
        let vm = FXViewModel(env: env(), client: client)
        vm.items = [
            FXRateItem(quote: .usd, rate: 7.2, fetchedAt: 1),
            FXRateItem(quote: .eur, rate: 7.8, fetchedAt: 1),
        ]
        await vm.loadTrends(days: 7)
        XCTAssertEqual(Set(client.trendCalls), [.usd, .eur])
    }

    func test_load_surfaces_network_error() async {
        final class ThrowingClient: FXClient, @unchecked Sendable {
            func fetchFXLatest() async throws -> FXLatestResponse {
                throw LedgerClientError.transport("mock")
            }
            func fetchFXTrend(quote: Currency, days: Int) async throws -> FXTrendResponse {
                throw LedgerClientError.transport("mock")
            }
        }
        let vm = FXViewModel(env: env(), client: ThrowingClient())
        await vm.loadLatest()
        XCTAssertNotNil(vm.lastError)
        XCTAssertTrue(vm.items.isEmpty)
    }

    func test_without_client_shows_error() async {
        let vm = FXViewModel(env: env(), client: nil)
        await vm.loadLatest()
        XCTAssertNotNil(vm.lastError)
    }
}

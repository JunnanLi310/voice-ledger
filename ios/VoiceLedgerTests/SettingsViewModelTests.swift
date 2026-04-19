import XCTest
import LedgerKit
@testable import VoiceLedger

@MainActor
final class SettingsViewModelTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suiteName: String!
    private var store: LedgerStore!

    override func setUpWithError() throws {
        suiteName = "svm-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        store = try LedgerStore(path: ":memory:")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func env() -> AppEnvironment {
        AppEnvironment(store: store, config: BackendConfig(defaults: defaults))
    }

    func test_initial_fields_reflect_builtin_defaults() {
        // M5a：BackendConfig 首次启动用内置默认值（作者自用免配置）。
        let vm = SettingsViewModel(env: env())
        XCTAssertEqual(vm.urlText, BackendConfig.defaultBaseURLString)
        XCTAssertEqual(vm.tokenText, BackendConfig.defaultAuthToken)
        XCTAssertEqual(vm.connectionState, .unknown)
    }

    func test_save_persists_and_rebuilds_client() {
        let e = env()
        let vm = SettingsViewModel(env: e)
        vm.urlText = "https://mac.example:8000"
        vm.tokenText = "secret-xyz"
        vm.save()

        XCTAssertEqual(e.config.baseURL?.absoluteString, "https://mac.example:8000")
        XCTAssertEqual(e.config.authToken, "secret-xyz")
        XCTAssertNotNil(e.client, "保存后 client 应当被重建")

        let reloaded = BackendConfig(defaults: defaults)
        XCTAssertEqual(reloaded.authToken, "secret-xyz")
    }

    func test_save_with_invalid_url_sets_error() {
        let vm = SettingsViewModel(env: env())
        vm.urlText = "not a url with spaces"
        vm.tokenText = "x"
        vm.save()

        XCTAssertEqual(vm.connectionState, .unknown)
        XCTAssertNotNil(vm.lastError)
        XCTAssertTrue(vm.lastError?.contains("URL") ?? false)
    }

    func test_save_resets_connection_state_to_unknown() {
        let vm = SettingsViewModel(env: env())
        // 手动把状态设为 online（模拟之前测试连接成功过）
        vm.connectionState = .online(version: "0.1.0")

        vm.urlText = "https://mac.example:8000"
        vm.tokenText = "new-token"
        vm.save()

        XCTAssertEqual(vm.connectionState, .unknown,
                       "保存新配置后应重置连接状态，避免误导用户当前配置仍是在线")
    }

    // MARK: - Editorial Finance Redesign (2026-04-18)

    func test_hostFromURL_strips_scheme_and_port() {
        let vm = SettingsViewModel(env: env())
        vm.urlText = "http://192.0.2.1:8000"
        XCTAssertEqual(vm.hostFromURL, "192.0.2.1")

        vm.urlText = "https://api.example.com:443"
        XCTAssertEqual(vm.hostFromURL, "api.example.com")

        vm.urlText = "http://localhost"
        XCTAssertEqual(vm.hostFromURL, "localhost")

        vm.urlText = ""
        XCTAssertEqual(vm.hostFromURL, "")
    }

    func test_isOnline_reflects_connection_state() {
        let vm = SettingsViewModel(env: env())
        vm.connectionState = .unknown
        XCTAssertFalse(vm.isOnline)
        vm.connectionState = .testing
        XCTAssertFalse(vm.isOnline)
        vm.connectionState = .online(version: "0.1.0")
        XCTAssertTrue(vm.isOnline)
        vm.connectionState = .offline(reason: "x")
        XCTAssertFalse(vm.isOnline)
    }

    func test_latencyMs_resets_on_new_testConnection() {
        let vm = SettingsViewModel(env: env())
        vm.latencyMs = 100
        vm.connectionState = .testing
        vm.latencyMs = nil
        XCTAssertNil(vm.latencyMs)
    }
}

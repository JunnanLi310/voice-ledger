import XCTest
@testable import VoiceLedger

final class BackendConfigTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "test-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func test_initial_config_uses_builtin_defaults() {
        // 首次启动免配置：BackendConfig 用内置的 Tailscale URL + dev token,
        // 用户切到设置 Tab 只需点"测试连接"即可开始用。
        let c = BackendConfig(defaults: defaults)
        XCTAssertEqual(c.baseURL, URL(string: BackendConfig.defaultBaseURLString))
        XCTAssertEqual(c.authToken, BackendConfig.defaultAuthToken)
        XCTAssertTrue(c.isComplete)
    }

    func test_save_and_reload() {
        var c = BackendConfig(defaults: defaults)
        c.setBaseURLString("https://mac.tail-xxx.ts.net:8000")
        c.authToken = "secret-abc"
        c.save()

        let reloaded = BackendConfig(defaults: defaults)
        XCTAssertEqual(reloaded.baseURL, URL(string: "https://mac.tail-xxx.ts.net:8000"))
        XCTAssertEqual(reloaded.authToken, "secret-abc")
        XCTAssertTrue(reloaded.isComplete)
    }

    func test_setBaseURLString_rejects_empty_string() {
        var c = BackendConfig(defaults: defaults)
        c.setBaseURLString("")
        XCTAssertNil(c.baseURL)
    }

    func test_setBaseURLString_rejects_invalid_url() {
        var c = BackendConfig(defaults: defaults)
        c.setBaseURLString("not a url with spaces and stuff")
        XCTAssertNil(c.baseURL)
    }

    func test_is_complete_requires_both_url_and_token() {
        var c = BackendConfig(defaults: defaults)
        // 内置默认值下已经 complete
        XCTAssertTrue(c.isComplete)

        c.setBaseURLString("")  // 用户清空 URL
        XCTAssertFalse(c.isComplete)

        c.setBaseURLString("https://mac:8000")
        c.authToken = ""  // 用户清空 token
        XCTAssertFalse(c.isComplete)

        c.authToken = "x"
        XCTAssertTrue(c.isComplete)
    }
}

import XCTest
@testable import LedgerKit

final class SmokeTests: XCTestCase {
    func test_version_is_set() {
        XCTAssertEqual(LedgerKit.version, "0.1.0")
    }
}

import XCTest
@testable import VoiceLedger

final class SmokeTests: XCTestCase {
    func test_bundle_loads() {
        XCTAssertNotNil(Bundle.main.bundleIdentifier)
    }
}

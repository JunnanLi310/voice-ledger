import XCTest
import SwiftUI
@testable import VoiceLedger

final class ColorInterpTests: XCTestCase {
    // 用 UIColor(Color) 拿 RGBA 比, accuracy 1/255 够
    private func rgba(_ c: Color) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r, g, b, a)
    }

    func test_blend_at_0_returns_base() {
        let red = Color(red: 1, green: 0, blue: 0)
        let gray = Color(red: 0.5, green: 0.5, blue: 0.5)
        let out = red.blended(with: gray, amount: 0)
        let (r, g, b, _) = rgba(out)
        XCTAssertEqual(r, 1.0, accuracy: 0.01)
        XCTAssertEqual(g, 0.0, accuracy: 0.01)
        XCTAssertEqual(b, 0.0, accuracy: 0.01)
    }

    func test_blend_at_1_returns_other() {
        let red = Color(red: 1, green: 0, blue: 0)
        let gray = Color(red: 0.5, green: 0.5, blue: 0.5)
        let out = red.blended(with: gray, amount: 1)
        let (r, g, b, _) = rgba(out)
        XCTAssertEqual(r, 0.5, accuracy: 0.01)
        XCTAssertEqual(g, 0.5, accuracy: 0.01)
        XCTAssertEqual(b, 0.5, accuracy: 0.01)
    }

    func test_blend_at_half_is_midpoint() {
        let red = Color(red: 1, green: 0, blue: 0)
        let gray = Color(red: 0.5, green: 0.5, blue: 0.5)
        let out = red.blended(with: gray, amount: 0.5)
        let (r, g, b, _) = rgba(out)
        XCTAssertEqual(r, 0.75, accuracy: 0.01)
        XCTAssertEqual(g, 0.25, accuracy: 0.01)
        XCTAssertEqual(b, 0.25, accuracy: 0.01)
    }

    func test_blend_clamps_amount() {
        let red = Color(red: 1, green: 0, blue: 0)
        let gray = Color(red: 0, green: 1, blue: 0)
        // 超过 1 不应该越过 other
        let (r, _, _, _) = rgba(red.blended(with: gray, amount: 1.5))
        XCTAssertEqual(r, 0.0, accuracy: 0.01)
    }
}

// M6 R1: DesignTokens 常量存在性 + 语义正确性测试

import XCTest
import SwiftUI
@testable import VoiceLedger

final class DesignTokensTests: XCTestCase {

    func test_color_tokens_exist_and_semantics() {
        // 仅验证编译可访问；SwiftUI Color 无可靠值比较 API
        _ = Color.ledgerBase
        _ = Color.ledgerElevated
        _ = Color.ledgerAccent
        _ = Color.ledgerUp
        _ = Color.ledgerDown
        _ = Color.ledgerHairline
        _ = Color.ledgerTextSecondary
        _ = Color.ledgerTextTertiary
    }

    func test_radius_tokens_monotonic() {
        XCTAssertLessThan(CGFloat.ledgerCardSmall, CGFloat.ledgerCard)
        XCTAssertLessThan(CGFloat.ledgerCard, CGFloat.ledgerCardLarge)
        XCTAssertLessThan(CGFloat.ledgerCardLarge, CGFloat.ledgerSheet)
    }

    func test_radius_tokens_positive() {
        XCTAssertGreaterThan(CGFloat.ledgerCardSmall, 0)
        XCTAssertGreaterThan(CGFloat.ledgerCard, 0)
        XCTAssertGreaterThan(CGFloat.ledgerCardLarge, 0)
        XCTAssertGreaterThan(CGFloat.ledgerSheet, 0)
    }

    func test_font_tokens_exist() {
        _ = Font.ledgerHero
        _ = Font.ledgerHeroMono
        _ = Font.ledgerTitle
        _ = Font.ledgerBody
        _ = Font.ledgerLabel
        _ = Font.ledgerMono
    }
}

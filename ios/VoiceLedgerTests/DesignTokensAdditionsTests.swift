// 2026-04-18 Editorial Finance redesign: 新增 token 存在性 + 单调性测试

import XCTest
import SwiftUI
@testable import VoiceLedger

final class DesignTokensAdditionsTests: XCTestCase {

    func test_new_font_tokens_exist() {
        _ = Font.ledgerSerif
        _ = Font.ledgerSerifSmall
        _ = Font.ledgerAmountInput
        _ = Font.ledgerCaption
        _ = Font.ledgerInputValue
    }

    func test_new_color_tokens_exist() {
        _ = Color.ledgerConnected
        _ = Color.ledgerInputCard
    }

    func test_new_cgfloat_tokens_exist_and_sane() {
        XCTAssertGreaterThan(CGFloat.ledgerRowPadding, 0)
        XCTAssertGreaterThan(CGFloat.ledgerCaptionTracking, 0)
        XCTAssertEqual(CGFloat.ledgerRowPadding, 18)
        XCTAssertEqual(CGFloat.ledgerCaptionTracking, 1.6, accuracy: 0.01)
    }
}

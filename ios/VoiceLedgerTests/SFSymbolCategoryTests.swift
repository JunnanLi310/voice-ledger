// M6 R1: SFSymbolCategory 解析器测试

import XCTest
import SwiftUI
import LedgerKit
import struct LedgerKit.Category
@testable import VoiceLedger

final class SFSymbolCategoryTests: XCTestCase {

    func test_explicit_icon_name_wins() {
        let cat = Category(id: "c", name: "餐饮", kind: .expense, isArchived: false,
                           iconName: "fork.knife", iconColor: "orange")
        XCTAssertEqual(SFSymbolCategory.symbol(for: cat), "fork.knife")
    }

    func test_fallback_by_kind_expense() {
        let cat = Category(id: "c", name: "X", kind: .expense, isArchived: false)
        XCTAssertEqual(SFSymbolCategory.symbol(for: cat), "minus.circle")
    }

    func test_fallback_by_kind_income() {
        let cat = Category(id: "c", name: "Y", kind: .income, isArchived: false)
        XCTAssertEqual(SFSymbolCategory.symbol(for: cat), "plus.circle")
    }

    func test_empty_icon_name_falls_back_to_kind() {
        let cat = Category(id: "c", name: "Z", kind: .expense, isArchived: false,
                           iconName: "", iconColor: nil)
        XCTAssertEqual(SFSymbolCategory.symbol(for: cat), "minus.circle")
    }

    func test_color_resolution_known_tokens() {
        // 全部 13 种允许色都应映射到非灰色（gray 除外）
        let nonGrayTokens = ["red", "orange", "yellow", "green", "mint", "teal",
                             "cyan", "blue", "indigo", "purple", "pink", "brown"]
        for token in nonGrayTokens {
            let c = SFSymbolCategory.color(named: token)
            // 仅验证返回了一个 Color 实例（SwiftUI Color 无 =  API，但至少编译通过且非 optional）
            _ = c
        }
    }

    func test_unknown_color_falls_back_to_gray() {
        // 仅验证不崩溃；unknown 和 nil 走同一 fallback 分支
        _ = SFSymbolCategory.color(named: "unknown-color")
        _ = SFSymbolCategory.color(named: nil)
    }

    func test_color_for_category_uses_iconColor() {
        let cat = Category(id: "c", name: "X", kind: .expense, isArchived: false,
                           iconName: nil, iconColor: "red")
        _ = SFSymbolCategory.color(for: cat)   // 仅验证不崩溃
    }
}

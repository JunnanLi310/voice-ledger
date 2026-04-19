// M6 R1: Sparkline augmentation 测试（只测 trend 逻辑，视觉靠 preview 验收）

import XCTest
import SwiftUI
@testable import VoiceLedger

final class SparklineTests: XCTestCase {

    func test_empty_data_trend_is_flat() {
        let s = Sparkline(values: [])
        XCTAssertEqual(s.trend, .flat)
    }

    func test_single_point_trend_is_flat() {
        let s = Sparkline(values: [42])
        XCTAssertEqual(s.trend, .flat)
    }

    func test_monotonic_up_trend() {
        let s = Sparkline(values: [1, 2, 3, 4, 5])
        XCTAssertEqual(s.trend, .up)
    }

    func test_monotonic_down_trend() {
        let s = Sparkline(values: [5, 4, 3, 2, 1])
        XCTAssertEqual(s.trend, .down)
    }

    func test_flat_values_trend_is_flat() {
        let s = Sparkline(values: [3, 3, 3, 3])
        XCTAssertEqual(s.trend, .flat)
    }

    func test_trend_uses_first_and_last_not_middle() {
        // 头尾相同但中间波动——算 flat
        let s = Sparkline(values: [100, 50, 200, 30, 100])
        XCTAssertEqual(s.trend, .flat)
    }

    func test_trend_tolerates_tiny_noise() {
        // 0.001% 级别的浮动视为持平（避免浮点误差触发 up/down）
        let s = Sparkline(values: [100.0, 100.00001])
        XCTAssertEqual(s.trend, .flat)
    }

    func test_legacy_api_still_constructs() {
        // 旧 FXView 调用：Sparkline(values: ...) 不传任何新字段
        _ = Sparkline(values: [1.0, 2.0, 3.0])
    }
}

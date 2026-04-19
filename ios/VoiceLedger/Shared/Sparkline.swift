// M6 R1 augmentation: 在原 path-based Sparkline 基础上加
// - trend 自动染色（涨红跌绿）
// - 可选 area 填充（下方 gradient）
// - 尾点高亮
//
// 保持 FXView 的既有调用 `Sparkline(values: ...)` 工作（旧 API 向后兼容）。

import SwiftUI

struct Sparkline: View {

    enum Trend: Equatable { case up, down, flat }

    let values: [Double]
    /// 显式颜色；传了就覆盖 trend 自动色。未传时按 `useTrendColor` 判断。
    var color: Color = .accentColor
    /// 是否按 trend 自动选色（涨红跌绿持平灰），覆盖 `color`
    var useTrendColor: Bool = false
    /// 是否绘制 line 下方的 area gradient
    var showArea: Bool = false
    /// 是否高亮尾点
    var showEndDot: Bool = false

    /// 首尾比较决定趋势。<2 个点一律 flat。
    var trend: Trend {
        guard values.count >= 2, let first = values.first, let last = values.last else {
            return .flat
        }
        let diff = last - first
        let epsilon = abs(first) * 0.0001
        if diff > epsilon { return .up }
        if diff < -epsilon { return .down }
        return .flat
    }

    private var effectiveColor: Color {
        guard useTrendColor else { return color }
        switch trend {
        case .up:   return .ledgerUp
        case .down: return .ledgerDown
        case .flat: return .ledgerTextTertiary
        }
    }

    var body: some View {
        GeometryReader { geo in
            if values.count < 2 {
                Color.clear
            } else {
                let minV = values.min() ?? 0
                let maxV = values.max() ?? 1
                let range = max(maxV - minV, 0.0001)
                let stepX = geo.size.width / CGFloat(values.count - 1)

                let points: [CGPoint] = values.enumerated().map { (i, v) in
                    CGPoint(
                        x: CGFloat(i) * stepX,
                        y: geo.size.height * (1 - CGFloat((v - minV) / range))
                    )
                }

                ZStack {
                    if showArea {
                        Path { path in
                            guard let first = points.first else { return }
                            path.move(to: CGPoint(x: first.x, y: geo.size.height))
                            path.addLine(to: first)
                            for p in points.dropFirst() { path.addLine(to: p) }
                            if let last = points.last {
                                path.addLine(to: CGPoint(x: last.x, y: geo.size.height))
                            }
                            path.closeSubpath()
                        }
                        .fill(
                            LinearGradient(
                                colors: [effectiveColor.opacity(0.3), effectiveColor.opacity(0)],
                                startPoint: .top, endPoint: .bottom
                            )
                        )
                    }

                    Path { path in
                        guard let first = points.first else { return }
                        path.move(to: first)
                        for p in points.dropFirst() { path.addLine(to: p) }
                    }
                    .stroke(effectiveColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))

                    if showEndDot, let last = points.last {
                        Circle()
                            .fill(effectiveColor)
                            .frame(width: 4, height: 4)
                            .position(x: last.x, y: last.y)
                    }
                }
            }
        }
        .frame(height: 24)
    }
}

#if DEBUG
#Preview("Sparkline · 向后兼容 + M6 增强") {
    VStack(alignment: .leading, spacing: 16) {
        Text("旧 API · FXView 现状：").font(.ledgerLabel).foregroundStyle(.white)
        Sparkline(values: [7.1, 7.12, 7.10, 7.15, 7.14, 7.18, 7.22]).frame(width: 180)

        Divider().background(Color.ledgerHairline)

        Text("新 API · 涨红 + area + 尾点：").font(.ledgerLabel).foregroundStyle(.white)
        Sparkline(
            values: [100, 101, 103, 102, 106, 108, 112],
            useTrendColor: true, showArea: true, showEndDot: true
        ).frame(width: 180, height: 34)

        Text("新 API · 跌绿 + area + 尾点：").font(.ledgerLabel).foregroundStyle(.white)
        Sparkline(
            values: [100, 98, 99, 95, 92, 90, 86],
            useTrendColor: true, showArea: true, showEndDot: true
        ).frame(width: 180, height: 34)

        Text("新 API · 持平灰：").font(.ledgerLabel).foregroundStyle(.white)
        Sparkline(
            values: [100, 100.1, 99.9, 100.0, 100.05, 99.95, 100.0],
            useTrendColor: true, showArea: true, showEndDot: true
        ).frame(width: 180, height: 34)
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Color.ledgerBase)
}
#endif

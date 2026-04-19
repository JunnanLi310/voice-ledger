// M7 post-landing feedback (2026-04-18): 左滑删除取代长按 contextMenu。
// `.swipeActions(edge:)` 只在 SwiftUI List 里生效；voice-ledger 的行都在
// 自定义 VStack / ScrollView 容器里（InsetGroupedCard / HomeView / AccountDetailView），
// 所以手搓一个 DragGesture 驱动的 swipe-to-reveal delete。
//
// 设计迭代（v2）：
//   - 灵敏度：minimumDistance 5（下调自 10），手指移动即跟随，不加 onChanged 动画
//   - 方向判定：水平位移大于垂直才拦截，让外层 ScrollView 能正常竖向滚动
//   - 边界处理：过 -deleteWidth 走 30% rubber-band，不硬停
//   - 释放判定：位移阈值 + velocity 双路——flick（快速轻滑）也能触发
//   - 动画：.interactiveSpring(response:0.28, damping:0.85)，比 .bouncy 贴手指
//
// 视觉（v2）：
//   - 左→右 alpha gradient（透明→红），红色"从屏幕边缘浮出"而非贴色卡
//   - icon: outline `trash`（不是 `trash.fill`），配 Editorial 其它 outline SF Symbol 体系
//   - 字号字距：trash 20pt · 删除 11pt medium tracking 0.3

import SwiftUI

struct SwipeToDeleteRow<Content: View>: View {
    let onDelete: () -> Void
    /// 若提供，点击行（未打开状态下）会调它——取代在 content 里包 NavigationLink / Button。
    /// 这样 tap 完全在 SwipeToDeleteRow 自己管控，避免 SwiftUI 仲裁错把 swipe 误认为 tap。
    var onTap: (() -> Void)? = nil
    /// 外边框圆角。默认 0（直角行，配 InsetGroupedCard 里的平铺行）。
    /// 带独立圆角卡片的行（如 AccountDetailView 的持仓卡）传 `.ledgerCard`。
    var cornerRadius: CGFloat = 0
    @ViewBuilder let content: () -> Content

    @State private var offset: CGFloat = 0
    @State private var isOpen: Bool = false
    /// 每次 drag 的方向在首个有效 onChanged 时锁定，之后不变。
    /// nil = 未定；.horizontal = 我们处理 offset；.vertical = 让 ScrollView 自己滚。
    @State private var committedDirection: DragDirection? = nil

    private enum DragDirection { case horizontal, vertical }

    private let deleteWidth: CGFloat = 84
    private let openThreshold: CGFloat = 52
    private let velocityThreshold: CGFloat = 250
    /// 高 minimumDistance 让外层 ScrollView 有头等权——用户开始竖滚时
    /// 15pt 内我们不介入，ScrollView 先接管；超过 15pt 才激活判方向。
    /// iOS tap 的 movement-cancel 阈值也大致是 10pt，15 保险。
    private let dragMinDistance: CGFloat = 15

    var body: some View {
        ZStack(alignment: .trailing) {
            // content 在 back layer —— 负责 tap/drag/导航
            content()
                .contentShape(Rectangle())
                .offset(x: offset)
                .overlay(closeOverlay)
                // 方向锁定：
                //   - minimumDistance=15 让 ScrollView 有头等权，竖滚 15pt 内完全归它
                //   - 超过 15pt 才激活 → 判方向：横 > 竖*1.2 为 horizontal（我们管）
                //     竖 > 横*1.2 为 vertical（return 让 ScrollView 继续）
                .simultaneousGesture(dragGesture)
                // 只有 onTap 提供时才装自己的 tap 识别。若没有 onTap（HomeView /
                // AccountDetailView 这种只要删除无导航的行），tap 会在 iOS 自带的
                // movement-cancels-tap 机制下自动作废，不碰。
                .ifLet(onTap) { view, tap in
                    view.onTapGesture {
                        if isOpen {
                            closeSwipe()
                        } else {
                            tap()
                        }
                    }
                }

            // delete 在 front layer —— 保证打开时 tap 先到 deleteButton
            // 关闭时 allowsHitTesting(false) 让 tap 穿透到下层 content
            deleteButton
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    // MARK: - Delete button (back layer)

    private var deleteButton: some View {
        Button {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            onDelete()
            closeSwipe()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: "trash")
                    .font(.system(size: 20, weight: .regular))
                    .symbolVariant(.none)
                Text("删除")
                    .font(.system(size: 11, weight: .medium))
                    .tracking(0.3)
            }
            .foregroundStyle(.white)
            .frame(maxHeight: .infinity)
            .frame(width: deleteWidth)
            .background(
                LinearGradient(
                    colors: [
                        Color.ledgerAccent.opacity(0.0),
                        Color.ledgerAccent.opacity(0.75),
                        Color.ledgerAccent,
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
        }
        .buttonStyle(.plain)
        .opacity(min(1.0, abs(offset) / deleteWidth))
        .allowsHitTesting(isOpen)
    }

    // MARK: - Close-on-tap overlay (only while open)

    @ViewBuilder
    private var closeOverlay: some View {
        if isOpen {
            Color.black.opacity(0.0001)     // 近透明但可点击（Color.clear 不接收 tap）
                .contentShape(Rectangle())
                .onTapGesture { closeSwipe() }
        }
    }

    // MARK: - Drag gesture

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: dragMinDistance)
            .onChanged { value in
                // 首个有效更新时锁定方向。之后这一次 drag 不再改变。
                if committedDirection == nil {
                    let absW = abs(value.translation.width)
                    let absH = abs(value.translation.height)
                    // 要求横 > 竖 * 1.2 才锁定 horizontal，避免斜滑误吃竖滚
                    if absW > absH * 1.2 {
                        committedDirection = .horizontal
                    } else if absH > absW * 1.2 {
                        committedDirection = .vertical
                    } else {
                        return   // 方向模糊，等下一帧
                    }
                }

                // 竖滚方向：完全不管，让 ScrollView 自己处理
                guard committedDirection == .horizontal else { return }

                let dx = value.translation.width
                let raw: CGFloat = isOpen ? (-deleteWidth + dx) : dx
                // 左边 rubber band：过 -deleteWidth 的超出部分用 30% 系数
                if raw < -deleteWidth {
                    let overshoot = -raw - deleteWidth
                    offset = -deleteWidth - overshoot * 0.3
                } else if raw > 0 {
                    // 右拖超过起点不展开反向按钮，最多 rubber band 少许
                    offset = min(12, raw * 0.3)
                } else {
                    offset = raw
                }
            }
            .onEnded { value in
                defer { committedDirection = nil }

                // 竖滚或方向模糊释放——啥都不动
                guard committedDirection == .horizontal else { return }

                let dx = value.translation.width
                let velocity = value.predictedEndLocation.x - value.location.x

                // 双判：位移过阈 或 flick 足够快
                let shouldOpen = !isOpen && (dx < -openThreshold || velocity < -velocityThreshold)
                let shouldClose = isOpen && (dx > 20 || velocity > velocityThreshold)

                if shouldOpen {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }

                withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.85)) {
                    if shouldOpen {
                        offset = -deleteWidth
                        isOpen = true
                    } else if shouldClose {
                        offset = 0
                        isOpen = false
                    } else {
                        offset = isOpen ? -deleteWidth : 0
                    }
                }
            }
    }

    private func closeSwipe() {
        withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.85)) {
            offset = 0
            isOpen = false
        }
    }
}

// MARK: - ifLet 辅助

private extension View {
    /// 若 optional 非空则套 transform；否则原样返回。用于条件性安装 onTapGesture。
    @ViewBuilder
    func ifLet<T, V: View>(_ value: T?, @ViewBuilder transform: (Self, T) -> V) -> some View {
        if let v = value {
            transform(self, v)
        } else {
            self
        }
    }
}

#if DEBUG
#Preview("SwipeToDeleteRow") {
    VStack(spacing: 0) {
        SwipeToDeleteRow(onDelete: { print("deleted 1") }) {
            HStack {
                Text("招商银行储蓄")
                    .foregroundStyle(.white)
                Spacer()
                Text("¥198,432.18")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.white)
            }
            .padding(16)
            .background(Color.ledgerBase)
        }
        Rectangle().fill(Color.ledgerHairline).frame(height: 0.5)
        SwipeToDeleteRow(onDelete: { print("deleted 2") }) {
            HStack {
                Text("支付宝")
                    .foregroundStyle(.white)
                Spacer()
                Text("¥48,386.92")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.white)
            }
            .padding(16)
            .background(Color.ledgerBase)
        }
    }
    .background(Color.ledgerInputCard)
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    .padding(.horizontal, 20)
    .frame(maxHeight: .infinity, alignment: .top)
    .padding(.top, 40)
    .background(Color.ledgerBase)
    .preferredColorScheme(.dark)
}
#endif

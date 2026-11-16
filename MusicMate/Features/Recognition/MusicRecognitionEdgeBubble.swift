import MusicMateCore
import SwiftUI
import UIKit

// MARK: - 位置（持久化）

/// 听歌识曲侧边气泡贴在哪一边（屏幕的物理左右）。
nonisolated enum MusicRecognitionBubbleSide: String, Codable, Sendable {
    case left
    case right
}

/// 侧边气泡的位置：贴哪一边 + 竖直比例（0 为可放范围的最上端、1 为最下端，见 `MusicRecognitionBubbleLayout.verticalRange`）。
/// 存比例而不是点数：换机型、旋转、分屏后仍落在同一相对高度。
nonisolated struct MusicRecognitionBubblePosition: Codable, Equatable, Sendable {
    var side: MusicRecognitionBubbleSide
    /// 0...1（创建时截断；不是有限数时用默认值）。
    var verticalFraction: Double

    /// 默认：右缘、靠下（`MusicRecognitionBubbleLayout.defaultFraction`）。
    static let `default` = MusicRecognitionBubblePosition(side: .right, verticalFraction: MusicRecognitionBubbleLayout.defaultFraction)

    init(side: MusicRecognitionBubbleSide, verticalFraction: Double) {
        self.side = side
        self.verticalFraction = MusicRecognitionBubbleLayout.clampedFraction(verticalFraction)
    }

    private enum CodingKeys: String, CodingKey {
        case side
        case verticalFraction
    }

    /// 缺字段或认不出的值各自用默认值，不让整份位置作废。
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let side = try? container.decodeIfPresent(MusicRecognitionBubbleSide.self, forKey: .side)
        let fraction = try? container.decodeIfPresent(Double.self, forKey: .verticalFraction)
        self.init(side: side ?? .right, verticalFraction: fraction ?? MusicRecognitionBubbleLayout.defaultFraction)
    }
}

extension StoreKey {
    /// 听歌识曲侧边气泡的位置（`MusicRecognitionBubblePosition`）。
    nonisolated static let recognitionBubble = StoreKey(rawValue: "recognitionBubble")
}

/// 侧边气泡的位置：创建时从 JSON 存储读（没有或读不出用默认值），改动后马上保存；保存失败只记错误码，本次运行照常用新位置。
/// 不用 UserDefaults（隐私清单声明未使用）。整个进程只有这一个（`AppEnvironment.recognitionBubble`）。
@Observable
final class MusicRecognitionBubbleSettings {
    private(set) var position: MusicRecognitionBubblePosition

    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let log: AppLog

    init(store: JSONFileStore, log: AppLog) {
        self.store = store
        self.log = log
        position = store.load(MusicRecognitionBubblePosition.self, forKey: .recognitionBubble) ?? .default
    }

    func update(_ newPosition: MusicRecognitionBubblePosition) {
        guard newPosition != position else { return }
        position = newPosition
        do {
            try store.save(newPosition, forKey: .recognitionBubble)
        } catch {
            log.error(.music, "save recognition bubble position failed: \(AppLog.code(of: error))")
        }
    }
}

// MARK: - 尺寸与位置（纯函数）

/// 侧边气泡的尺寸与位置计算（纯函数，单测见 `MusicRecognitionBubbleLayoutTests`）。
/// 坐标是铺满内容区（含安全区）的容器本地坐标，原点在左上角；`safeTop` / `safeBottom` 是容器的安全区上下边距：
/// 上边只有状态栏（导航栏在导航栈里面，另让出 `topClearance`），下边已含标签栏与迷你播放条。
nonisolated enum MusicRecognitionBubbleLayout {
    /// 平时露出的部分：44 pt 高的圆一半藏在屏幕外，只露出 22 pt 宽的半圆，大致落在页面 16–20 pt 的边距里。
    static let peekSize = CGSize(width: 22, height: 44)
    /// 拖动时的完整圆（与竖条里的圆按钮同大）。
    static let expandedDiameter: CGFloat = 52
    /// 半圆里的图标相对完整圆里（26 pt）的缩放，约 17 pt；都是固定大小，不随动态字体变化。
    static let peekIconScale: CGFloat = 0.65
    /// 安全区上缘以下先让出导航栏（44 pt），再留 12 pt。
    static let topClearance: CGFloat = 56
    /// 安全区下缘（标签栏 / 迷你播放条上方）再留的间距。
    static let bottomClearance: CGFloat = 12
    /// 默认竖直比例：靠下，迷你播放条上方不远。页面上部常有“播放全部 / 随机播放”、入口卡片、分段控件，右缘贴着它们；
    /// 靠下多是列表，右侧通常是空的（iPhone 18 Pro 上首页、为你推荐、猜你喜欢、每日推荐、搜索、收听日志都不压控件）。
    static let defaultFraction = 0.85

    static func clampedFraction(_ fraction: Double) -> Double {
        guard fraction.isFinite else { return defaultFraction }
        return min(max(fraction, 0), 1)
    }

    /// 气泡中心可放的竖直范围（按完整圆算，拖动时也不越界）：导航栏下方到标签栏 / 迷你播放条上方。
    /// 容器太矮放不下时收成上下两端正中的一点。
    static func verticalRange(containerHeight: CGFloat, safeTop: CGFloat, safeBottom: CGFloat) -> ClosedRange<CGFloat> {
        let half = expandedDiameter / 2
        let top = safeTop + topClearance + half
        let bottom = containerHeight - safeBottom - bottomClearance - half
        guard bottom >= top else {
            let middle = (top + bottom) / 2
            return middle...middle
        }
        return top...bottom
    }

    static func centerY(fraction: Double, in range: ClosedRange<CGFloat>) -> CGFloat {
        range.lowerBound + (range.upperBound - range.lowerBound) * CGFloat(clampedFraction(fraction))
    }

    /// `centerY(fraction:in:)` 的反函数（先截进范围）；范围收成一点时为 nil（这时不改存着的比例）。
    static func fraction(centerY: CGFloat, in range: ClosedRange<CGFloat>) -> Double? {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return nil }
        let clamped = min(max(centerY, range.lowerBound), range.upperBound)
        return Double((clamped - range.lowerBound) / span)
    }

    /// 松手后吸附哪一边：按松手时的速度预估的落点（`DragGesture.Value.predictedEndLocation.x`）离哪边近；正中算右边。
    static func snappedSide(predictedX: CGFloat, containerWidth: CGFloat) -> MusicRecognitionBubbleSide {
        predictedX < containerWidth / 2 ? .left : .right
    }

    /// 拖动中完整圆的中心：跟着手指，整圆留在容器左右边以内，竖直方向截进 `range`。
    static func expandedCenter(finger: CGPoint, containerWidth: CGFloat, range: ClosedRange<CGFloat>) -> CGPoint {
        let half = expandedDiameter / 2
        let x = containerWidth >= expandedDiameter ? min(max(finger.x, half), containerWidth - half) : containerWidth / 2
        return CGPoint(x: x, y: min(max(finger.y, range.lowerBound), range.upperBound))
    }

    /// 平时露出部分（`peekSize`）的中心：紧贴 `position.side` 那一边。
    static func restingCenter(position: MusicRecognitionBubblePosition, containerWidth: CGFloat, range: ClosedRange<CGFloat>) -> CGPoint {
        let x = position.side == .left ? peekSize.width / 2 : containerWidth - peekSize.width / 2
        return CGPoint(x: x, y: centerY(fraction: position.verticalFraction, in: range))
    }
}

// MARK: - 视图

/// 没有竖向栏时叠在标签内容区上的听歌识曲侧边气泡（`musicRecognitionButton(scope: .content)` 那一层）。
/// - 平时：贴在左 / 右缘的半圆（44 pt 的圆一半藏在屏幕外，露出 22 pt），玻璃材质 + 轻阴影、0.9 不透明度，图标固定大小。
/// - 点按：与竖条里的圆按钮相同，开始识别并弹出识别面板。
/// - 拖动：变成 52 pt 的完整圆跟手；松手按预估落点吸附到最近的左 / 右缘、回到半藏，位置存进 `MusicRecognitionBubbleSettings`。
///   竖直方向限制在导航栏下方到标签栏 / 迷你播放条上方（`MusicRecognitionBubbleLayout.verticalRange`）。
/// - 动画用弹簧；开启“减少动态效果”时直接到位。
/// - 键盘弹出时隐藏、收起后再出现：只改透明度与点按，不移出视图树（识别面板挂在气泡上，移走会把面板一起关掉）。
struct MusicRecognitionEdgeBubbleLayer: View {
    private static let coordinateSpaceName = "musicRecognitionEdgeBubble"

    @Environment(MusicRecognitionService.self) private var recognition: MusicRecognitionService?
    @Environment(MusicRecognitionBubbleSettings.self) private var settings: MusicRecognitionBubbleSettings?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 没有 `MusicRecognitionBubbleSettings`（预览等）时用的位置，不保存。
    @State private var fallbackPosition = MusicRecognitionBubblePosition.default
    /// 拖动中手指在容器里的位置；nil 为没在拖（半藏在边上）。
    @State private var fingerLocation: CGPoint?
    /// 手势进行中。只用来发现被系统取消的拖动（取消时不调 `onEnded`），这时收回边上。
    @GestureState private var isGestureActive = false
    @State private var isKeyboardVisible = false
    @State private var isShowingSheet = false

    var body: some View {
        if let recognition {
            GeometryReader { safe in
                let insets = safe.safeAreaInsets
                GeometryReader { full in
                    let range = MusicRecognitionBubbleLayout.verticalRange(
                        containerHeight: full.size.height, safeTop: insets.top, safeBottom: insets.bottom
                    )
                    ZStack(alignment: .topLeading) {
                        bubble(recognition: recognition, containerWidth: full.size.width, range: range)
                    }
                    .frame(width: full.size.width, height: full.size.height, alignment: .topLeading)
                    .coordinateSpace(.named(Self.coordinateSpaceName))
                }
                .ignoresSafeArea()
            }
            // 不算键盘的安全区：键盘弹出时气泡本来就隐藏，免得竖直范围跟着变、收起时跳一下。
            .ignoresSafeArea(.keyboard)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                setKeyboardVisible(true)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                setKeyboardVisible(false)
            }
            .onChange(of: isGestureActive) { _, isActive in
                // 正常松手时 `onEnded` 已经收回（fingerLocation 为 nil）；这里只处理被取消的拖动。
                if !isActive, fingerLocation != nil {
                    withAnimation(snapAnimation) { fingerLocation = nil }
                }
            }
        }
    }

    private var position: MusicRecognitionBubblePosition { settings?.position ?? fallbackPosition }

    /// 吸附、换边用的弹簧；减少动态效果时没有动画。
    private var snapAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.74)
    }

    private func bubble(recognition: MusicRecognitionService, containerWidth: CGFloat, range: ClosedRange<CGFloat>) -> some View {
        let center = fingerLocation.map {
            MusicRecognitionBubbleLayout.expandedCenter(finger: $0, containerWidth: containerWidth, range: range)
        } ?? MusicRecognitionBubbleLayout.restingCenter(position: position, containerWidth: containerWidth, range: range)
        return MusicRecognitionEdgeBubble(side: position.side, isExpanded: fingerLocation != nil) {
            recognition.start()
            isShowingSheet = true
        }
        // 移动超过 6 pt 才算拖动并压过点按；没移动时点按照常触发。
        .highPriorityGesture(dragGesture(containerWidth: containerWidth, range: range))
        .accessibilityAction(named: Text("移到左侧")) { move(to: .left) }
        .accessibilityAction(named: Text("移到右侧")) { move(to: .right) }
        .sheet(isPresented: $isShowingSheet, onDismiss: { recognition.reset() }) {
            MusicRecognitionSheet()
        }
        .position(center)
        .opacity(isKeyboardVisible ? 0 : 1)
        .allowsHitTesting(!isKeyboardVisible)
        .accessibilityHidden(isKeyboardVisible)
    }

    private func dragGesture(containerWidth: CGFloat, range: ClosedRange<CGFloat>) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.coordinateSpaceName))
            .updating($isGestureActive) { _, isActive, _ in isActive = true }
            .onChanged { value in
                // 刚开始拖：从边上弹出成完整圆；之后紧跟手指。
                let animation: Animation? = if reduceMotion {
                    nil
                } else if fingerLocation == nil {
                    .spring(response: 0.28, dampingFraction: 0.78)
                } else {
                    .interactiveSpring(response: 0.16, dampingFraction: 0.86)
                }
                withAnimation(animation) { fingerLocation = value.location }
            }
            .onEnded { value in
                let side = MusicRecognitionBubbleLayout.snappedSide(
                    predictedX: value.predictedEndLocation.x, containerWidth: containerWidth
                )
                let center = MusicRecognitionBubbleLayout.expandedCenter(
                    finger: value.location, containerWidth: containerWidth, range: range
                )
                let fraction = MusicRecognitionBubbleLayout.fraction(centerY: center.y, in: range) ?? position.verticalFraction
                withAnimation(snapAnimation) {
                    fingerLocation = nil
                    setPosition(MusicRecognitionBubblePosition(side: side, verticalFraction: fraction))
                }
            }
    }

    /// 无障碍操作“移到左侧 / 移到右侧”：竖直位置不变，只换边。
    private func move(to side: MusicRecognitionBubbleSide) {
        withAnimation(snapAnimation) {
            setPosition(MusicRecognitionBubblePosition(side: side, verticalFraction: position.verticalFraction))
        }
        AccessibilityNotification.Announcement(
            side == .left ? String(localized: "已移到左侧") : String(localized: "已移到右侧")
        ).post()
    }

    private func setPosition(_ newPosition: MusicRecognitionBubblePosition) {
        if let settings {
            settings.update(newPosition)
        } else {
            fallbackPosition = newPosition
        }
    }

    private func setKeyboardVisible(_ isVisible: Bool) {
        guard isKeyboardVisible != isVisible else { return }
        withAnimation(.easeInOut(duration: 0.2)) { isKeyboardVisible = isVisible }
    }
}

/// 气泡本体：平时是贴边的半圆（平的一边贴着屏幕边缘），拖动时是完整圆。尺寸与图标都固定，最大辅助字号下也不变形。
private struct MusicRecognitionEdgeBubble: View {
    let side: MusicRecognitionBubbleSide
    let isExpanded: Bool
    let action: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        let shape = Self.shape(side: side, isExpanded: isExpanded)
        let diameter = MusicRecognitionBubbleLayout.expandedDiameter
        let size = isExpanded ? CGSize(width: diameter, height: diameter) : MusicRecognitionBubbleLayout.peekSize
        Button(action: action) {
            Image(systemName: "shazam.logo.fill")
                .font(.system(size: 26, weight: .semibold))
                .scaleEffect(isExpanded ? 1 : MusicRecognitionBubbleLayout.peekIconScale)
                .foregroundStyle(theme.colors.accent)
                .frame(width: size.width, height: size.height)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular, in: shape)
        .background { EdgeBubbleShadow(shape: shape) }
        .opacity(isExpanded ? 1 : 0.9)
        .accessibilityLabel(Text("听歌识曲"))
        .accessibilityHint(Text("轻点两下开始识别；可拖动到屏幕另一侧"))
    }

    /// 平时平的一边贴着所在的屏幕边缘（贴右缘 → 左边是半圆），展开时四角半径都是 26，即完整圆。
    static func shape(side: MusicRecognitionBubbleSide, isExpanded: Bool) -> UnevenRoundedRectangle {
        if isExpanded {
            let r = MusicRecognitionBubbleLayout.expandedDiameter / 2
            return UnevenRoundedRectangle(
                topLeadingRadius: r, bottomLeadingRadius: r, bottomTrailingRadius: r, topTrailingRadius: r, style: .circular
            )
        }
        let r = MusicRecognitionBubbleLayout.peekSize.height / 2
        switch side {
        case .right:
            return UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: r, style: .circular)
        case .left:
            return UnevenRoundedRectangle(bottomTrailingRadius: r, topTrailingRadius: r, style: .circular)
        }
    }
}

/// 气泡的轻阴影：只画在气泡外面（玻璃半透明，阴影画进里面会把气泡压暗）。
private struct EdgeBubbleShadow: View {
    let shape: UnevenRoundedRectangle

    var body: some View {
        shape.fill(.black)
            .shadow(color: .black.opacity(0.22), radius: 5, x: 0, y: 2)
            .mask {
                ZStack {
                    Rectangle().padding(-24)
                    shape.blendMode(.destinationOut)
                }
                .compositingGroup()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

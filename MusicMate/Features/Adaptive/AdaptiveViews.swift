import SwiftUI

// 自适应布局的视图层：半折叠检测（注入 `\.nowPlayingHalfFold`）、halfFold 两块排版（ArrangementView / HalfFoldLayout）、铰链反馈。
// Duo API 全部在 `#available(iOS 27.1, *)` 分支里，iOS 26 走普通自适应路径。

// MARK: - 读取保留区域

enum ReservedRegionReader {
    /// 读 GeometryProxy 的保留区域（物理方向，不随 RTL 镜像），换成轻量快照。
    @available(iOS 27.1, *)
    static func snapshots(in proxy: GeometryProxy, kind: ReservedRegion.Kind, includeInactive: Bool = false) -> [ReservedRegionSnapshot] {
        let options: ReservedRegion.QueryOptions = includeInactive ? .includeInactive : []
        return proxy.reservedRegions(kind: kind, options: options, layoutDirectionBehavior: .fixed)
            .map { ReservedRegionSnapshot(frame: $0.frame, isActive: $0.isActive) }
    }
}

// MARK: - 半折叠检测

extension View {
    /// 挂在正在播放页外层（全屏覆盖层、常驻栏）：iOS 27.1+ 用 GeometryReader 读激活的 division 保留区域，
    /// 经 `HalfFoldDetector` 换成 `HalfFoldInfo`（全局坐标）注入 `\.nowPlayingHalfFold`；没有激活折痕时保持上层的值。
    /// iOS 26 原样返回（调试面板的模拟折痕照常可用）。
    func halfFoldDetection() -> some View {
        modifier(HalfFoldDetectionModifier())
    }
}

private struct HalfFoldDetectionModifier: ViewModifier {
    @Environment(\.nowPlayingHalfFold) private var inherited

    init() {}

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            GeometryReader { proxy in
                content
                    .environment(\.nowPlayingHalfFold, Self.detect(in: proxy) ?? inherited)
            }
        } else {
            content
        }
    }

    @available(iOS 27.1, *)
    private static func detect(in proxy: GeometryProxy) -> HalfFoldInfo? {
        HalfFoldDetector.halfFold(
            from: ReservedRegionReader.snapshots(in: proxy, kind: .division),
            containerGlobalFrame: proxy.frame(in: .global)
        )
    }
}

// MARK: - halfFold 两块排版

/// halfFold 的两块排版（各模板共用，内容由 `NowPlayingTemplate.halfFoldPrimary(size:)` / `halfFoldSecondary(size:)` 提供）：
/// - 系统报告的折痕（`isSystemReported`）且 iOS 27.1+：`ArrangementView` + `.split`，主区放封面、次区放控制与队列，
///   `splitArrangementLayoutRatio` 按折痕中线（`HalfFoldSplit`）；两块里再按各自读到的 division 避让（`CreaseAvoidance`），
///   系统分界即使没有对齐折痕，关键按钮也不会压在折痕上；
/// - 其余（iOS 26、调试模拟折痕）：按 `HalfFoldLayout` 的物理位置摆放（折痕不随书写方向翻转，两块内部恢复原书写方向）。
struct NowPlayingHalfFoldArrangement<Primary: View, Secondary: View>: View {
    /// 折痕（容器坐标）。
    let fold: HalfFoldInfo
    let container: CGSize
    let primary: (CGSize) -> Primary
    let secondary: (CGSize) -> Secondary

    @Environment(\.layoutDirection) private var layoutDirection

    init(
        fold: HalfFoldInfo,
        container: CGSize,
        @ViewBuilder primary: @escaping (CGSize) -> Primary,
        @ViewBuilder secondary: @escaping (CGSize) -> Secondary
    ) {
        self.fold = fold
        self.container = container
        self.primary = primary
        self.secondary = secondary
    }

    var body: some View {
        if #available(iOS 27.1, *) {
            if fold.isSystemReported {
                systemSplit
            } else {
                physicalLayout
            }
        } else {
            physicalLayout
        }
    }

    @available(iOS 27.1, *)
    private var systemSplit: some View {
        let split = HalfFoldSplit(container: container, fold: fold)
        return ArrangementView {
            CreaseAvoidingPane(content: primary)
                .splitArrangementLayoutRatio(idealHorizontal: split.horizontalRatio, idealVertical: split.verticalRatio)
        } secondary: {
            CreaseAvoidingPane(content: secondary)
                .splitArrangementLayoutRatio(idealHorizontal: 1 - split.horizontalRatio, idealVertical: 1 - split.verticalRatio)
        }
        .arrangementViewStyle(.split)
        .frame(width: container.width, height: container.height)
    }

    private var physicalLayout: some View {
        let layout = HalfFoldLayout(container: container, fold: fold)
        return ZStack(alignment: .topLeading) {
            pane(in: layout.artworkRegion) { primary(layout.artworkRegion.size) }
            pane(in: layout.controlsRegion) { secondary(layout.controlsRegion.size) }
        }
        .frame(width: container.width, height: container.height, alignment: .topLeading)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func pane<Content: View>(in region: CGRect, @ViewBuilder content: () -> Content) -> some View {
        content()
            .environment(\.layoutDirection, layoutDirection)
            .frame(width: region.width, height: region.height)
            .offset(x: region.minX, y: region.minY)
    }
}

/// ArrangementView 的一块：读本块内激活的 division，把内容放进不与折痕相交的最大矩形。
@available(iOS 27.1, *)
private struct CreaseAvoidingPane<Content: View>: View {
    let content: (CGSize) -> Content

    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        GeometryReader { proxy in
            let creases = ReservedRegionReader.snapshots(in: proxy, kind: .division).filter(\.isActive).map(\.frame)
            let rect = CreaseAvoidance.contentRect(in: CGRect(origin: .zero, size: proxy.size), avoiding: creases)
            content(rect.size)
                .environment(\.layoutDirection, layoutDirection)
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

// MARK: - 铰链反馈

extension View {
    /// 铰链细节反馈（iOS 27.1+ `onHingeChange`）：进入 / 退出半开时一次轻触感（Reduce Motion 时不给）并记日志（只记状态）。
    /// 不驱动布局——布局只看 division 保留区域。
    func hingeFeedback() -> some View {
        modifier(HingeFeedbackModifier())
    }
}

private struct HingeFeedbackModifier: ViewModifier {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hapticTrigger = 0

    init() {}

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content
                .onHingeChange { oldContext, newContext in
                    let transition = HingeTransition.between(
                        wasHalfOpen: oldContext.hinge.map { $0.status == .partiallyOpen } ?? false,
                        isHalfOpen: newContext.hinge.map { $0.status == .partiallyOpen } ?? false
                    )
                    guard let transition else { return }
                    environment.log.info(.app, transition.logMessage)
                    if HingeTransition.playsHaptic(reduceMotion: reduceMotion) {
                        hapticTrigger += 1
                    }
                }
                .sensoryFeedback(.impact(weight: .light), trigger: hapticTrigger)
        } else {
            content
        }
    }
}

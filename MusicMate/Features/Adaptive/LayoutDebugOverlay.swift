import SwiftUI
#if DEBUG_PANEL
import UIKit
#endif

extension View {
    /// 布局调试叠加层（只在 DEBUG_PANEL 构建）：由 `DebugLayoutSettings.shared.showsCreaseOverlay` 开关（启动参数 `-MMCreaseOverlay`，
    /// 调试面板接同一个开关）。红色半透明 = division（激活实心、未激活虚线框），黄色半透明 = occlusion，绿色虚线 = 安全区，
    /// 顶部一行：窗口尺寸、安全区（上 / 前 / 下 / 后）、区域数；iOS 27.1+ 第二行为 `toolbarVerticalEdge`（系统是否把标签栏摆成竖向栏、
    /// 在哪一边，读的是叠加层所在位置的环境——主界面挂在标签内容里）。其他构建原样返回。
    @ViewBuilder
    func layoutDebugOverlay() -> some View {
        #if DEBUG_PANEL
        modifier(LayoutDebugOverlayModifier())
        #else
        self
        #endif
    }
}

#if DEBUG_PANEL
/// 布局调试设置（D1 调试面板接 `showsCreaseOverlay` 开关）。
@Observable
final class DebugLayoutSettings {
    static let shared = DebugLayoutSettings()

    /// `-MMCreaseOverlay`（可跟 YES / NO）：打开折痕 / 保留区域 / 安全区叠加层。
    nonisolated static let overlayArgument = "-MMCreaseOverlay"
    /// 截图钩子 `-MMInterfaceOrientation landscape|portrait`：启动后请求一次界面方向（simctl 没有旋转命令）。iPad 支持多任务，系统忽略强制方向，实测无效。
    nonisolated static let orientationArgument = "-MMInterfaceOrientation"

    var showsCreaseOverlay: Bool
    let launchOrientation: String?

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        showsCreaseOverlay = Self.flag(Self.overlayArgument, in: arguments)
        launchOrientation = Self.value(after: Self.orientationArgument, in: arguments)
    }

    /// 参数出现即为开；紧跟 `NO` / `0` / `false` 时为关。
    nonisolated static func flag(_ name: String, in arguments: [String]) -> Bool {
        guard arguments.contains(name) else { return false }
        guard let next = value(after: name, in: arguments) else { return true }
        return !["no", "0", "false"].contains(next.lowercased())
    }

    /// 参数后面紧跟的值（下一个也是 `-` 开头的参数时为 nil）。
    nonisolated static func value(after name: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
        let next = arguments[index + 1]
        return next.hasPrefix("-") ? nil : next
    }

    func applyLaunchOrientation() {
        guard let launchOrientation else { return }
        let mask: UIInterfaceOrientationMask = launchOrientation.lowercased() == "portrait" ? .portrait : .landscape
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
        }
    }
}

private struct LayoutDebugOverlayModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.overlay {
            if DebugLayoutSettings.shared.showsCreaseOverlay {
                LayoutDebugOverlay()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct DebugRegions {
    var isAvailable = false
    var divisions: [ReservedRegionSnapshot] = []
    var occlusions: [ReservedRegionSnapshot] = []
}

/// 叠加层本体：在所挂视图的 GeometryReader 里读保留区域与安全区，向外扩出安全区画满整个窗口。
private struct LayoutDebugOverlay: View {
    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let window = CGSize(
                width: proxy.size.width + insets.leading + insets.trailing,
                height: proxy.size.height + insets.top + insets.bottom
            )
            let safeArea = CGRect(x: insets.leading, y: insets.top, width: proxy.size.width, height: proxy.size.height)
            let regions = Self.regions(in: proxy, shift: CGPoint(x: insets.leading, y: insets.top))
            Canvas { context, _ in
                for region in regions.divisions {
                    if region.isActive {
                        context.fill(Path(region.frame), with: .color(.red.opacity(0.35)))
                    }
                    context.stroke(
                        Path(region.frame), with: .color(.red),
                        style: StrokeStyle(lineWidth: 1.5, dash: region.isActive ? [] : [4, 4])
                    )
                }
                for region in regions.occlusions {
                    context.fill(Path(region.frame), with: .color(.yellow.opacity(region.isActive ? 0.45 : 0.2)))
                }
                context.stroke(
                    Path(safeArea.insetBy(dx: 1, dy: 1)), with: .color(.green),
                    style: StrokeStyle(lineWidth: 2, dash: [6, 4])
                )
            }
            .frame(width: window.width, height: window.height)
            .overlay(alignment: .top) {
                VStack(spacing: 0) {
                    Text(verbatim: Self.caption(window: window, insets: insets, regions: regions))
                    if #available(iOS 27.1, *) {
                        ToolbarVerticalEdgeCaption()
                    }
                }
                .font(.caption2.monospaced())
                .foregroundStyle(.white)
                .padding(4)
                .background(.black.opacity(0.65), in: .rect(cornerRadius: 4))
                .padding(.top, insets.top + 2)
            }
            .offset(x: -insets.leading, y: -insets.top)
        }
    }

    private static func regions(in proxy: GeometryProxy, shift: CGPoint) -> DebugRegions {
        guard #available(iOS 27.1, *) else { return DebugRegions() }
        func shifted(_ list: [ReservedRegionSnapshot]) -> [ReservedRegionSnapshot] {
            list.map { ReservedRegionSnapshot(frame: $0.frame.offsetBy(dx: shift.x, dy: shift.y), isActive: $0.isActive) }
        }
        return DebugRegions(
            isAvailable: true,
            divisions: shifted(ReservedRegionReader.snapshots(in: proxy, kind: .division, includeInactive: true)),
            occlusions: shifted(ReservedRegionReader.snapshots(in: proxy, kind: .occlusion, includeInactive: true))
        )
    }

    private static func caption(window: CGSize, insets: EdgeInsets, regions: DebugRegions) -> String {
        func n(_ value: CGFloat) -> String { String(Int(value.rounded())) }
        var text = "窗口 \(n(window.width))×\(n(window.height))  安全区 \(n(insets.top))/\(n(insets.leading))/\(n(insets.bottom))/\(n(insets.trailing))"
        guard regions.isAvailable else { return text + "  保留区域需 iOS 27.1" }
        let active = regions.divisions.filter(\.isActive).count
        text += "  division \(active)/\(regions.divisions.count)"
        if let first = regions.divisions.first?.frame {
            text += " [\(n(first.minX)),\(n(first.minY)) \(n(first.width))×\(n(first.height))]"
        }
        text += "  occlusion \(regions.occlusions.count)"
        return text
    }
}

/// 竖向栏（iOS 27.1）：系统把标签栏 / 工具栏摆成竖条时为所在边，否则 nil（只读，没有 API 能指定）；
/// 后接状态栏矩形（`SceneStatusBar`，窗口坐标；全屏播放页按它把收起按钮放在竖条里的时钟下方，见 `NowPlayingCloseButtonPlacement`）。
@available(iOS 27.1, *)
private struct ToolbarVerticalEdgeCaption: View {
    @Environment(\.toolbarVerticalEdge) private var edge

    var body: some View {
        let statusBar = SceneStatusBar.frame().map { frame in
            func n(_ value: CGFloat) -> String { String(Int(value.rounded())) }
            return "\(n(frame.minX)),\(n(frame.minY)) \(n(frame.width))×\(n(frame.height))"
        } ?? "nil"
        Text(verbatim: "toolbarVerticalEdge " + (edge.map { $0 == .leading ? "leading" : "trailing" } ?? "nil")
            + "  状态栏 " + statusBar)
    }
}
#endif

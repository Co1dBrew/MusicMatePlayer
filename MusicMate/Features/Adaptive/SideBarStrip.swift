import SwiftUI

// 竖向栏竖条的中心线（F6）。iOS 27.1 起 iPhone Duo 有竖向栏（`toolbarVerticalEdge` 非 nil）时，系统把时钟与状态图标、
// 导航栏按钮、标签组摆在屏幕一侧的竖条里，竖条所在边的安全区 inset 就是这条竖条。系统竖条约 72 pt 宽、贴着内容区那一侧，
// inset 更宽时靠屏幕边留出余量（外屏竖持 / 横持 inset 约 84 pt，余约 12 pt），所以系统元素的中心在内容区边界往屏幕边
// 36 pt 处，而不在 inset 正中。我们画进竖条的识曲按钮、收藏组合与全屏播放页的收起按钮原来放在 inset 正中，比系统元素
// 偏向屏幕边约 6 pt（用户 11-19 真机截图）；现在都按这里的中心线摆。

/// 竖向栏竖条里系统元素的中心线（纯函数，单测覆盖）。
nonisolated enum SideBarStrip {
    /// 系统竖条宽度的一半：系统竖条约 72 pt 宽、贴着内容区边界，系统元素（时钟、返回按钮、标签组）的中心离内容区边界
    /// 36 pt（模拟器 iPhone Duo 外屏竖持：窗口宽 466 pt、inset 84 pt，系统元素中心离屏幕边 48 pt、离内容区边界 36 pt）。
    static let systemHalfWidth: CGFloat = 36

    /// 中心线离屏幕边的距离：inset − 36（贴着内容区边界的系统竖条的中心），至少取 inset 正中——inset 不到 72 pt 时
    /// 放不下这么宽的系统竖条，按正中摆最稳妥（原来的位置）。
    static func centerDistanceFromScreenEdge(edgeInset: CGFloat) -> CGFloat {
        max(edgeInset - systemHalfWidth, edgeInset / 2)
    }

    /// 中心线的 x：铺满窗口的容器本地坐标，按书写方向从 leading 量起（SwiftUI `offset` / `position` 的坐标）。
    /// `edge`（`toolbarVerticalEdge`）与 `edgeInset`（`EdgeInsets.leading` / `.trailing`）也都按书写方向，RTL 时三者
    /// 一起镜像，所以不再单独看布局方向——再按方向翻一次反而翻错边。
    /// - Parameters:
    ///   - windowWidth: 铺满窗口的容器宽（含安全区）。
    ///   - edge: 竖条所在边。
    ///   - edgeInset: 该边的安全区 inset（竖条宽）。
    static func centerX(windowWidth: CGFloat, edge: HorizontalEdge, edgeInset: CGFloat) -> CGFloat {
        let distance = centerDistanceFromScreenEdge(edgeInset: edgeInset)
        return edge == .leading ? distance : windowWidth - distance
    }
}

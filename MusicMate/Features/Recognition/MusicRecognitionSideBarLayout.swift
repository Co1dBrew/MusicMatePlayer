import SwiftUI

// 竖向栏（iOS 27.1+ `toolbarVerticalEdge` 非 nil，iPhone Duo 横持等）时，主界面竖条里“听歌识曲”按钮组放哪（F2）。
// 竖条从上到下是：时钟与状态图标（竖持时有）→ 当前页面的导航栏按钮（系统一个接一个往下排）→ 空白 → 标签组（贴底）。
// 原来按钮固定在约 1/3 高度，竖条矮或页面按钮多（资料库）时压在导航栏按钮上（用户 11-18 截图）。现在识曲按钮固定在
// 标签组正上方（各页面同一位置），有正在播放且放得下时“收藏 / 添加到歌单”组合在它上面；与导航栏按钮之间留不出间距时
// 先不放收藏组合，再放不下就不显示。导航栏按钮数由页面出现时登记（`sideBarToolbarItems(_:in:)`）；尺寸常量按模拟器
// iPhone Duo 外屏（466×678，竖持 / 横持）截图量出。
// 推入的页面（F5）：多数只有返回按钮、不登记，按 1 个估计；另有导航栏按钮的推入页（每日推荐、重复歌曲、智能歌单列表与详情、
// 本地歌单详情）各自登记实际个数（含返回按钮，记在当前标签）。原来推入页一律按最多 4 个估，外屏竖持放不下，主题中心、设置子页
// 等二级页面的竖条里识曲按钮与收藏组合都不显示（用户 11-19 真机截图）。
// 只登记真在竖条里的按钮（F3）：Duo 内屏横持时内容区的导航栏是横的（页面层 `toolbarVerticalEdge` 为 nil），竖条里只有标签组，
// 登记 0 个，并按标签记住“不在竖条”，推入的页面也按 0 个算。原来照登记完整按钮数、推入页按最多估计，被判放不下，
// 识曲按钮与收藏组合都撤掉了（用户 11-19 真机截图）。

// MARK: - 纯函数

/// 主界面竖条里识曲按钮组的位置（纯函数，单测覆盖）；放不下时 `resolve` 返回 nil（不显示）。
nonisolated struct MusicRecognitionSideBarLayout: Equatable, Sendable {
    /// 识曲按钮中心的 y（铺满窗口的容器本地坐标）。
    var buttonCenterY: CGFloat
    /// 按钮上方是否放“收藏 / 添加到歌单”组合：有正在播放且放得下；否则这两个按钮留在播放器的曲目信息里。
    var showsSaveGroup: Bool

    /// 识曲按钮边长（`MusicRecognitionButton.side`）。
    static let buttonSide: CGFloat = 52
    /// 收藏组合与识曲按钮的间距。
    static let saveGroupSpacing: CGFloat = 10
    /// 收藏组合（两个按钮竖排，`NowPlayingSaveGroup`）的高度：默认字号实测约 95 pt，字号放大（限 xxxLarge）会再高些，多留一点。
    static let saveGroupHeight: CGFloat = 104
    /// 按钮组与导航栏按钮、标签组之间至少留的间距。
    static let clearance: CGFloat = 12
    /// 竖条顶部有状态栏时第一个导航栏按钮的上沿：竖持时摄像头下方竖排时间、Wi-Fi，实测第一个按钮从 174 pt 起。
    static let toolbarTopBelowStatusBar: CGFloat = 174
    /// 竖条顶部没有状态栏时（横持时系统隐藏状态栏）第一个导航栏按钮的上沿：实测 82 pt。
    static let toolbarTopWithoutStatusBar: CGFloat = 82
    /// 每个导航栏按钮在竖条里占的高度：两个按钮一组实测约 101 pt；分成几组时组间还有间距，取 52。
    static let toolbarItemHeight: CGFloat = 52
    /// 标签组（4 个页面标签，贴底）连同底边距占的高度：竖持 / 横持实测标签组上沿离底边 235 / 236 pt。
    static let tabGroupHeight: CGFloat = 236
    /// 没有页面登记（推入的页面）时按这么多个导航栏按钮估计：只有返回按钮。另有导航栏按钮的推入页自己登记实际个数（F5）。
    static let unknownPageToolbarItems = 1

    /// - Parameters:
    ///   - containerHeight: 铺满窗口的容器高度（含安全区）。
    ///   - statusBarInSideBar: 竖条顶部有没有时钟与状态图标（取不到按有）。
    ///   - toolbarItems: 当前页面在竖条里的导航栏按钮数（含系统搜索按钮、返回按钮）；不知道为 nil（推入的页面，按只有返回按钮）。
    ///   - hasNowPlaying: 是否有正在播放（有才放收藏组合）。
    static func resolve(
        containerHeight: CGFloat,
        statusBarInSideBar: Bool,
        toolbarItems: Int?,
        hasNowPlaying: Bool
    ) -> Self? {
        guard containerHeight > 0 else { return nil }
        let items = max(toolbarItems ?? unknownPageToolbarItems, 0)
        let toolbarBottom = (statusBarInSideBar ? toolbarTopBelowStatusBar : toolbarTopWithoutStatusBar)
            + CGFloat(items) * toolbarItemHeight
        // 按钮组上沿不高于 `top`（导航栏按钮下方留间距），识曲按钮下沿就在 `bottom`（标签组上方留间距）。
        let top = toolbarBottom + clearance
        let bottom = containerHeight - tabGroupHeight - clearance
        let available = bottom - top
        guard available >= buttonSide else { return nil }
        return Self(
            buttonCenterY: bottom - buttonSide / 2,
            showsSaveGroup: hasNowPlaying && available >= buttonSide + saveGroupSpacing + saveGroupHeight
        )
    }

    /// 按钮组的上沿（有收藏组合时是收藏组合按 `saveGroupHeight` 估计的上沿）。
    var stackTop: CGFloat {
        buttonCenterY - Self.buttonSide / 2 - (showsSaveGroup ? Self.saveGroupSpacing + Self.saveGroupHeight : 0)
    }
}

// MARK: - 页面登记

/// 竖向栏时当前页面在竖条里有几个导航栏按钮：页面出现时登记、消失时注销（`sideBarToolbarItems(_:in:)`），
/// 主界面的听歌识曲按钮据此避开。推入页面时根页面会消失、注销；只有返回按钮的推入页不登记，`visibleItemCount(in:)` 为 nil
/// （按 1 个估计），另有导航栏按钮的推入页登记在当前标签（F5）。
/// 只登记真在竖条里的按钮（F3）：页面的导航栏不在竖条里（Duo 内屏横持，内容区的导航栏是横的）时按 0 个登记，并按标签记住
/// “不在竖条”（注销时不清掉）：推入的页面没有登记时按 0 个算。
/// 只算选中标签里的页面：切标签时旧标签的页面若没收到消失回调，残留的登记不算（截图钩子切标签时实测会残留）。
/// 由 `MainTabView` 持有并放进环境。写入只来自页面出现、消失与环境值变化（`SideBarToolbarRegistration`），相同的值不写；
/// 布局结果不回写页面（见 `MusicRecognitionButtonPlacement` 里的说明）。
@Observable
final class SideBarToolbarRegistry {
    private struct Entry: Equatable {
        var tab: AppTab
        var count: Int
    }

    private var entries: [UUID: Entry] = [:]
    /// 各标签的导航栏在不在竖条里（最近一次登记或环境值变化时记下）。注销时不清掉：推入的页面多数不登记，靠它区分“0 个”与“不知道”。
    private var toolbarInSideBar: [AppTab: Bool] = [:]

    /// `tab` 里登记中的页面最多的按钮数（过渡中两个页面可能同时在场，取大的）。没有页面登记时：已知 `tab` 的导航栏不在竖条里
    /// 为 0，否则为 nil（按只有返回按钮估计）；`tab` 为 nil 时为 nil。
    func visibleItemCount(in tab: AppTab?) -> Int? {
        guard let tab else { return nil }
        if let count = entries.values.filter({ $0.tab == tab }).map(\.count).max() { return count }
        return toolbarInSideBar[tab] == false ? 0 : nil
    }

    /// - Parameter inSideBar: 本页的导航栏在不在竖条里（页面层 `toolbarVerticalEdge` 非 nil）；不在时按 0 个登记。
    func register(_ count: Int, in tab: AppTab, for id: UUID, inSideBar: Bool = true) {
        let entry = Entry(tab: tab, count: inSideBar ? count : 0)
        if entries[id] != entry { entries[id] = entry }
        noteToolbar(inSideBar: inSideBar, in: tab)
    }

    func unregister(_ id: UUID) {
        if entries[id] != nil { entries[id] = nil }
    }

    /// 只记下 `tab` 的导航栏在不在竖条里、不动登记：页面被推入的页面盖住期间环境值变了（折叠、旋转）时用。
    func noteToolbar(inSideBar: Bool, in tab: AppTab) {
        if toolbarInSideBar[tab] != inSideBar { toolbarInSideBar[tab] = inSideBar }
    }
}

extension View {
    /// 告诉主界面本页在竖向栏的竖条里有几个导航栏按钮（含系统搜索按钮；推入的页面含返回按钮），只在本页显示期间算数；
    /// 本页的导航栏不在竖条里（页面层 `toolbarVerticalEdge` 为 nil，如 Duo 内屏横持）时按 0 个算。
    /// 挂在页面根视图上（导航栈里，读到页面层的环境）；没有环境里的 `SideBarToolbarRegistry` 时什么也不做。
    /// `tab` 是本页所在的标签（只算选中标签里的页面）；推入的页面不传，用出现时选中的标签（`AppRouter.selectedTab`）。
    func sideBarToolbarItems(_ count: Int, in tab: AppTab? = nil) -> some View {
        modifier(SideBarToolbarItemsReporter(count: count, tab: tab))
    }
}

/// 读页面层的 `toolbarVerticalEdge`（iOS 27.1+；更早的系统没有竖向栏，按不在竖条），交给 `SideBarToolbarRegistration` 登记。
private struct SideBarToolbarItemsReporter: ViewModifier {
    let count: Int
    let tab: AppTab?

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.modifier(EdgeAware(count: count, tab: tab))
        } else {
            content.modifier(SideBarToolbarRegistration(count: count, tab: tab, inSideBar: false))
        }
    }

    @available(iOS 27.1, *)
    private struct EdgeAware: ViewModifier {
        let count: Int
        let tab: AppTab?
        @Environment(\.toolbarVerticalEdge) private var verticalEdge

        func body(content: Content) -> some View {
            content.modifier(SideBarToolbarRegistration(count: count, tab: tab, inSideBar: verticalEdge != nil))
        }
    }
}

/// 页面出现时登记、消失时注销；显示期间按钮数或导航栏位置变了再登记。只在这几处写入，相同的值登记表不写。
private struct SideBarToolbarRegistration: ViewModifier {
    let count: Int
    /// 本页所在的标签；nil 时用出现时选中的标签（推入的页面）。
    let tab: AppTab?
    let inSideBar: Bool

    @Environment(SideBarToolbarRegistry.self) private var registry: SideBarToolbarRegistry?
    @Environment(AppRouter.self) private var router: AppRouter?
    @State private var id = UUID()
    @State private var isVisible = false
    /// 没传 `tab` 时，出现那一刻选中的标签（之后切标签也不变：本页仍在那个标签里）。
    @State private var appearedTab: AppTab?

    private var resolvedTab: AppTab? { tab ?? appearedTab }

    func body(content: Content) -> some View {
        content
            .onAppear {
                isVisible = true
                guard let tab = resolvedTab ?? router?.selectedTab else { return }
                if self.tab == nil, appearedTab == nil { appearedTab = tab }
                registry?.register(count, in: tab, for: id, inSideBar: inSideBar)
            }
            .onDisappear {
                isVisible = false
                registry?.unregister(id)
            }
            // 只在显示期间更新按钮数：离开本页时（例如推入页面后退出选择模式）不再登记回去。
            .onChange(of: count) { _, newCount in
                if isVisible, let resolvedTab { registry?.register(newCount, in: resolvedTab, for: id, inSideBar: inSideBar) }
            }
            // 导航栏进出竖条（折叠、旋转）：显示期间重新登记；被推入的页面盖住时只记下位置，推入的页面据此估计。
            .onChange(of: inSideBar) { _, newValue in
                guard let resolvedTab else { return }
                if isVisible {
                    registry?.register(count, in: resolvedTab, for: id, inSideBar: newValue)
                } else {
                    registry?.noteToolbar(inSideBar: newValue, in: resolvedTab)
                }
            }
    }
}

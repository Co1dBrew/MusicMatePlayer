import Foundation
import SwiftUI
import Testing
@testable import MusicMate

/// 竖向栏时主界面竖条里听歌识曲按钮组的位置（`MusicRecognitionSideBarLayout`，F2）。
/// 用到的尺寸：模拟器 iPhone Duo 外屏竖持 466×678（竖条顶部有状态栏）、横持 678×466（没有状态栏）。
struct MusicRecognitionSideBarLayoutTests {
    private typealias Layout = MusicRecognitionSideBarLayout

    /// 导航栏按钮区的下沿（与实现同一估计）。
    private static func toolbarBottom(statusBar: Bool, items: Int?) -> CGFloat {
        (statusBar ? Layout.toolbarTopBelowStatusBar : Layout.toolbarTopWithoutStatusBar)
            + CGFloat(items ?? Layout.unknownPageToolbarItems) * Layout.toolbarItemHeight
    }

    /// 标签组上方留出间距后的位置（识曲按钮下沿）。
    private static func tabGroupLimit(_ height: CGFloat) -> CGFloat {
        height - Layout.tabGroupHeight - Layout.clearance
    }

    @Test func pageWithoutToolbarItemsGetsButtonAboveTabGroupAndSaveGroupAboveIt() throws {
        let home = try #require(Layout.resolve(containerHeight: 678, statusBarInSideBar: true, toolbarItems: 0, hasNowPlaying: true))
        #expect(home.showsSaveGroup)
        #expect(home.buttonCenterY + Layout.buttonSide / 2 == Self.tabGroupLimit(678))
        #expect(home.stackTop >= Self.toolbarBottom(statusBar: true, items: 0) + Layout.clearance)
    }

    @Test func withoutNowPlayingThereIsNoSaveGroup() throws {
        let home = try #require(Layout.resolve(containerHeight: 678, statusBarInSideBar: true, toolbarItems: 0, hasNowPlaying: false))
        #expect(!home.showsSaveGroup)
        #expect(home.stackTop == home.buttonCenterY - Layout.buttonSide / 2)
    }

    @Test func buttonStaysPutAcrossPagesAndDropsTheSaveGroupFirst() throws {
        // 简化后的资料库（“更多” + 搜索）：放得下按钮、放不下收藏组合；按钮与首页同一位置。
        let home = try #require(Layout.resolve(containerHeight: 678, statusBarInSideBar: true, toolbarItems: 0, hasNowPlaying: true))
        let library = try #require(Layout.resolve(containerHeight: 678, statusBarInSideBar: true, toolbarItems: 2, hasNowPlaying: true))
        #expect(!library.showsSaveGroup)
        #expect(library.buttonCenterY == home.buttonCenterY)
        #expect(library.stackTop >= Self.toolbarBottom(statusBar: true, items: 2) + Layout.clearance)
    }

    @Test func tooManyToolbarItemsHideTheButton() {
        // 简化前的资料库（5 个按钮）在竖持外屏的竖条里没有空位；每日推荐更新中又在选择模式（返回 + 3 个，登记 4 个）也放不下。
        #expect(Layout.resolve(containerHeight: 678, statusBarInSideBar: true, toolbarItems: 5, hasNowPlaying: false) == nil)
        #expect(Layout.resolve(containerHeight: 678, statusBarInSideBar: true, toolbarItems: 4, hasNowPlaying: false) == nil)
    }

    /// F5：推入的页面不登记时按只有返回按钮（1 个）估计：外屏竖持的主题中心、设置子页放得下识曲按钮与收藏组合，
    /// 横持（没有状态栏）放得下识曲按钮。原来按 4 个估，两种朝向都不显示（用户 11-19 真机截图）。
    @Test func pushedPageDefaultsToOnlyTheBackButton() throws {
        #expect(Layout.unknownPageToolbarItems == 1)
        let home = try #require(Layout.resolve(containerHeight: 678, statusBarInSideBar: true, toolbarItems: 0, hasNowPlaying: true))
        let pushed = try #require(Layout.resolve(containerHeight: 678, statusBarInSideBar: true, toolbarItems: nil, hasNowPlaying: true))
        #expect(pushed == Layout.resolve(containerHeight: 678, statusBarInSideBar: true, toolbarItems: 1, hasNowPlaying: true))
        #expect(pushed.showsSaveGroup)
        #expect(pushed.buttonCenterY == home.buttonCenterY)
        #expect(pushed.stackTop >= Self.toolbarBottom(statusBar: true, items: 1) + Layout.clearance)
        let landscape = try #require(Layout.resolve(containerHeight: 466, statusBarInSideBar: false, toolbarItems: nil, hasNowPlaying: true))
        #expect(!landscape.showsSaveGroup)
    }

    /// F5：另有导航栏按钮的推入页登记实际个数（含返回按钮），按登记的个数让位，而不是默认的 1 个。
    @Test func pushedPageRegistrationOverridesTheDefault() throws {
        // 重复歌曲（返回 +“选择”）：放得下按钮、放不下收藏组合。
        let duplicates = try #require(Layout.resolve(containerHeight: 678, statusBarInSideBar: true, toolbarItems: 2, hasNowPlaying: true))
        #expect(!duplicates.showsSaveGroup)
        // 选择模式（返回 +“全选”“完成”）：只放得下按钮。
        let selecting = try #require(Layout.resolve(containerHeight: 678, statusBarInSideBar: true, toolbarItems: 3, hasNowPlaying: false))
        #expect(selecting.stackTop >= Self.toolbarBottom(statusBar: true, items: 3) + Layout.clearance)
        // 横持外屏同样两个按钮：不显示（不压导航栏按钮）。
        #expect(Layout.resolve(containerHeight: 466, statusBarInSideBar: false, toolbarItems: 2, hasNowPlaying: true) == nil)
    }

    @Test func shortContainerKeepsOnlyWhatFits() throws {
        // 横持外屏（466 pt 高、没有状态栏）：没有导航栏按钮时只放得下识曲按钮，有正在播放也不放收藏组合。
        let home = try #require(Layout.resolve(containerHeight: 466, statusBarInSideBar: false, toolbarItems: 0, hasNowPlaying: true))
        #expect(!home.showsSaveGroup)
        #expect(home.buttonCenterY + Layout.buttonSide / 2 == Self.tabGroupLimit(466))
        // 资料库（2 个按钮）连按钮也放不下：不显示，不压标签组（“听歌识曲”改在“更多”菜单里）。
        #expect(Layout.resolve(containerHeight: 466, statusBarInSideBar: false, toolbarItems: 2, hasNowPlaying: true) == nil)
        // 同样高度但竖条顶部有状态栏：首页也放不下。
        #expect(Layout.resolve(containerHeight: 466, statusBarInSideBar: true, toolbarItems: 0, hasNowPlaying: false) == nil)
        // 更矮、零高度：什么都不放。
        #expect(Layout.resolve(containerHeight: 300, statusBarInSideBar: false, toolbarItems: 0, hasNowPlaying: false) == nil)
        #expect(Layout.resolve(containerHeight: 0, statusBarInSideBar: false, toolbarItems: 0, hasNowPlaying: false) == nil)
    }

    @Test func tallContainerFitsEverythingEvenOnPushedPages() throws {
        let pushed = try #require(Layout.resolve(containerHeight: 900, statusBarInSideBar: true, toolbarItems: nil, hasNowPlaying: true))
        #expect(pushed.showsSaveGroup)
        #expect(pushed == Layout.resolve(containerHeight: 900, statusBarInSideBar: true, toolbarItems: Layout.unknownPageToolbarItems, hasNowPlaying: true))
    }

    @Test func neverOverlapsToolbarItemsOrTabGroup() {
        for height in stride(from: 200, through: 1100, by: 7) as StrideThrough<CGFloat> {
            for items in [nil, 0, 1, 2, 3, 4, 5, 6] as [Int?] {
                for statusBar in [false, true] {
                    for playing in [false, true] {
                        guard let layout = Layout.resolve(
                            containerHeight: height, statusBarInSideBar: statusBar, toolbarItems: items, hasNowPlaying: playing
                        ) else { continue }
                        #expect(layout.stackTop >= Self.toolbarBottom(statusBar: statusBar, items: items) + Layout.clearance)
                        #expect(layout.buttonCenterY + Layout.buttonSide / 2 <= Self.tabGroupLimit(height))
                        if !playing { #expect(!layout.showsSaveGroup) }
                    }
                }
            }
        }
    }
}

/// 页面登记竖条里的导航栏按钮数（`SideBarToolbarRegistry`）。
@MainActor
struct SideBarToolbarRegistryTests {
    @Test func countsOnlyPagesOfTheSelectedTab() {
        let registry = SideBarToolbarRegistry()
        #expect(registry.visibleItemCount(in: .library) == nil)
        let library = UUID(), home = UUID(), detail = UUID()
        registry.register(2, in: .library, for: library)
        // 别的标签残留的登记（切标签时没收到消失回调）不算。
        registry.register(0, in: .home, for: home)
        #expect(registry.visibleItemCount(in: .library) == 2)
        #expect(registry.visibleItemCount(in: .home) == 0)
        #expect(registry.visibleItemCount(in: nil) == nil)
        // 同一标签里过渡中两个页面同时在场：取大的。
        registry.register(3, in: .library, for: detail)
        #expect(registry.visibleItemCount(in: .library) == 3)
        registry.unregister(detail)
        // 推入页面后根页面注销：不知道按钮数（按只有返回按钮估计）。
        registry.unregister(library)
        #expect(registry.visibleItemCount(in: .library) == nil)
        // 同一页面更新按钮数（进入选择模式）。
        registry.register(2, in: .library, for: library)
        registry.register(3, in: .library, for: library)
        #expect(registry.visibleItemCount(in: .library) == 3)
    }

    /// F5：带导航栏按钮的推入页登记在当前标签，盖过“不知道”（默认 1 个）；离开后回到默认。
    @Test func pushedPageRegistrationOverridesTheDefault() {
        let registry = SideBarToolbarRegistry()
        let library = UUID(), duplicates = UUID(), settings = UUID()
        registry.register(2, in: .library, for: library)
        registry.register(0, in: .settings, for: settings)
        // 推入重复歌曲：根页面注销，推入页登记返回 +“选择”。
        registry.unregister(library)
        registry.register(2, in: .library, for: duplicates)
        #expect(registry.visibleItemCount(in: .library) == 2)
        // 进入选择模式：返回 +“全选”“完成”。
        registry.register(3, in: .library, for: duplicates)
        #expect(registry.visibleItemCount(in: .library) == 3)
        // 返回到根页面之前推入页先注销：不知道（按只有返回按钮估计），不沿用推入页的个数。
        registry.unregister(duplicates)
        #expect(registry.visibleItemCount(in: .library) == nil)
        // 设置推入主题中心（不登记）：同样按默认估计，不受别的标签影响。
        registry.unregister(settings)
        #expect(registry.visibleItemCount(in: .settings) == nil)
    }

    /// F3：Duo 内屏横持时内容区的导航栏是横的，竖条里只有标签组：资料库显示完整 5 个按钮，但竖条里一个也没有。
    @Test func toolbarOutsideSideBarCountsAsZeroAndIsRemembered() {
        let registry = SideBarToolbarRegistry()
        let library = UUID(), settings = UUID()
        registry.register(5, in: .library, for: library, inSideBar: false)
        registry.register(0, in: .settings, for: settings, inSideBar: false)
        #expect(registry.visibleItemCount(in: .library) == 0)
        // 推入页面后根页面注销：已知导航栏不在竖条里，推入页按 0 个算（不按返回按钮估计）。
        registry.unregister(library)
        registry.unregister(settings)
        #expect(registry.visibleItemCount(in: .library) == 0)
        #expect(registry.visibleItemCount(in: .settings) == 0)
        // 没登记过的标签仍是不知道。
        #expect(registry.visibleItemCount(in: .search) == nil)
        // 被盖住期间导航栏进了竖条（折到外屏）：推入页又按只有返回按钮估计。
        registry.noteToolbar(inSideBar: true, in: .library)
        #expect(registry.visibleItemCount(in: .library) == nil)
        // 回到根页面、导航栏在竖条里：按登记的按钮数；之后再推入，按只有返回按钮估计（外屏行为不变）。
        registry.register(3, in: .library, for: library, inSideBar: true)
        #expect(registry.visibleItemCount(in: .library) == 3)
        registry.unregister(library)
        #expect(registry.visibleItemCount(in: .library) == nil)
        // 显示期间导航栏离开竖条：重新登记为 0。
        registry.register(3, in: .library, for: library, inSideBar: true)
        registry.register(3, in: .library, for: library, inSideBar: false)
        #expect(registry.visibleItemCount(in: .library) == 0)
    }
}

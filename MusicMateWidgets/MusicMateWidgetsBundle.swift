import SwiftUI
import WidgetKit

/// 小组件扩展入口（PRD FR-WX-13）。
///
/// 本 target 不设默认 MainActor 隔离（App target 设了）：WidgetKit 在后台线程调用 `TimelineProvider`，
/// 时间线与读共享缓存的代码保持 nonisolated；视图与 `Widget` 的 MainActor 隔离来自 SwiftUI / WidgetKit 协议本身。
@main
struct MusicMateWidgetsBundle: WidgetBundle {
    var body: some Widget {
        WeatherMusicWidget()
        // 控制中心按钮（FR-WX-14）。
        WeatherPlayControl()
        // 情境播放的实时活动（FR-WX-15）：锁屏横幅与灵动岛，由 App 开始、更新、结束。
        WeatherSceneLiveActivityWidget()
    }
}

/// 小组件种类（`StaticConfiguration(kind:)` / `StaticControlConfiguration(kind:)`）。系统按它认出用户已添加的小组件、控制，
/// 发布后不要改；App 按种类刷新（`WidgetCenter.shared.reloadTimelines(ofKind:)`）时要用同一个字符串。
enum MusicMateWidgetKind {
    /// 天气与音乐。
    static let weatherMusic = "WeatherMusic"
    /// 控制中心按钮“播放适合天气的歌”。
    static let weatherPlayControl = "WeatherPlayControl"
}

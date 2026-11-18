import ActivityKit
import MusicMateCore
import SwiftUI
import WidgetKit

/// 情境播放的实时活动（PRD FR-WX-15）：锁屏横幅与灵动岛。App 开始 / 更新 / 结束活动（`WeatherSceneLiveActivityController`），
/// 视图在两个 target 共用的 `MusicMateShared/WeatherSceneLiveActivityViews.swift`。
///
/// - 锁屏横幅、灵动岛展开区：情境、温度、正在播放的歌；有温度时带 Apple 天气标识与“法律说明”链接（R14）。
/// - 灵动岛紧凑 / 最小：只放情境图标与名字，不放温度。
/// - 整体点按打开 App 的首页天气卡片（`.weatherHome`）；“法律说明”链接另外打开法律说明页。
/// - Apple 天气标识图读 App Group（`WeatherWidgetPublisher` 写入，与小组件同一份；读不到时显示文字），只在显示温度时读。
struct WeatherSceneLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WeatherSceneActivityAttributes.self) { context in
            WeatherSceneActivityBanner(state: context.state, marks: Self.marks(for: context.state))
                .widgetURL(WeatherSceneActivityAttributes.tapURL)
        } dynamicIsland: { context in
            let marks = Self.marks(for: context.state)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    WeatherSceneActivityExpandedLeading(state: context.state)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    WeatherSceneActivityExpandedTrailing(state: context.state)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    WeatherSceneActivityExpandedBottom(state: context.state, marks: marks)
                }
            } compactLeading: {
                WeatherSceneActivitySceneIcon(state: context.state)
            } compactTrailing: {
                WeatherSceneActivityCompactName(state: context.state)
            } minimal: {
                WeatherSceneActivitySceneIcon(state: context.state)
            }
            .widgetURL(WeatherSceneActivityAttributes.tapURL)
        }
    }

    /// 没有温度（不显示标识区）时不读图。
    private nonisolated static func marks(
        for state: WeatherSceneActivityAttributes.ContentState
    ) -> WeatherSceneActivityMarks {
        guard state.temperatureText != nil else { return WeatherSceneActivityMarks() }
        return WeatherSceneActivityMarks.load(containerURL: AppGroup.current?.containerURL())
    }
}

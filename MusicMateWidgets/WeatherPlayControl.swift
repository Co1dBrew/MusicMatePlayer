import AppIntents
import MusicMateCore
import SwiftUI
import WidgetKit

/// 控制中心按钮“播放适合天气的歌”（PRD FR-WX-14）：一键开始此刻情境的连续播放，也可以放到锁屏或操作按钮。
///
/// 点按打开 `musicmate://weather/play`（同小组件点按）：App 的 `DeepLinkHandler` 用此刻的情境开播；还没设位置、取不到天气时回首页，
/// 天气卡片会引导选城市。冷启动时 App 等恢复队列、读完授权再播。图标用与情境无关的天气图标（按钮不随天气刷新）。
struct WeatherPlayControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: MusicMateWidgetKind.weatherPlayControl) {
            ControlWidgetButton(action: OpenURLIntent(MusicMateDeepLink.playScene(nil).url)) {
                Label("播放适合天气的歌", systemImage: "cloud.sun.fill")
            }
        }
        .displayName("播放适合天气的歌")
        .description("打开 MusicMate，按此刻的天气情境开始连续播放。")
    }
}

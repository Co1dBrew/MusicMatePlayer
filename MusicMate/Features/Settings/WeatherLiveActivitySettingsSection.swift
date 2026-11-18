import SwiftUI
import UIKit

/// 设置 > 天气与通知 >“实时活动”（FR-WX-15）：开关“情境播放时显示实时活动”（`WeatherSettings.sceneLiveActivityEnabled`，默认关；
/// 只存本机，不参与 iCloud 同步）。开关变了由 `WeatherSceneLiveActivityController` 跟着开始 / 结束。
/// 系统设置里关了本 App 的实时活动时，开关下面提示并给出“打开系统设置”；出现、回到前台时重读一次。
struct WeatherLiveActivitySettingsSection: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(WeatherStore.self) private var weather
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { weather.settings.sceneLiveActivityEnabled },
                set: { weather.setSceneLiveActivityEnabled($0) }
            )) {
                Text("情境播放时显示实时活动")
                    .themedFont(.body)
                    .foregroundStyle(theme.colors.textPrimary)
            }
            .themedListRowBackground()
            .task { environment.weatherLiveActivity.refreshSystemPermission() }
            .onChange(of: scenePhase) { _, phase in
                // 从系统设置回来时可能变了（下面的提示随之出现 / 消失）。
                guard phase == .active else { return }
                environment.weatherLiveActivity.refreshSystemPermission()
            }
            if !environment.weatherLiveActivity.isSystemEnabled {
                VStack(alignment: .leading, spacing: 4) {
                    Text("实时活动已在系统设置中关闭")
                        .themedFont(.body)
                        .foregroundStyle(theme.colors.textPrimary)
                    Text("锁屏和灵动岛上不会显示。可以在系统设置中允许 MusicMate 显示实时活动。")
                        .themedFont(.footnote)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                .accessibilityElement(children: .combine)
                .themedListRowBackground()
                Button {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    openURL(url)
                } label: {
                    Text("打开系统设置")
                        .themedFont(.body)
                }
                .accessibilityHint(Text("打开系统设置里 MusicMate 的设置页"))
                .themedListRowBackground()
            }
        } header: {
            Text("实时活动")
        } footer: {
            Text("在锁屏和灵动岛显示情境名、温度和正在播放的歌曲。系统本来就会显示“正在播放”，这里只多显示天气。")
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
        }
    }
}

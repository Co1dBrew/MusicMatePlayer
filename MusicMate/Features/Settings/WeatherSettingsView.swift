import MusicMateCore
import SwiftUI

/// 设置 > 天气与通知（1.4；`SettingsRoute.weather` 推入，推入处挂 `.extendsToDockedPlayer()`）：
/// 位置（`WeatherLocationSection`，FR-WX-01）、推荐参考天气（FR-WX-02）、Apple 天气数据标识与法律说明。
/// 天气提醒（FR-WX-08）：“推荐”与“天气数据”之间的 `WeatherReminderSettingsSection`；页面出现、回到前台时读一次通知权限
/// （从系统设置回来可能变了），改位置后按新位置重排一次提醒（`env.weatherReminders.reschedule()`）。
/// 实时活动（FR-WX-15）：提醒之后的 `WeatherLiveActivitySettingsSection`（情境播放时显示实时活动，默认关）。
struct WeatherSettingsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(WeatherStore.self) private var weather
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.theme) private var theme

    var body: some View {
        List {
            WeatherLocationSection()
            recommendationSection
            WeatherReminderSettingsSection()
            WeatherLiveActivitySettingsSection()
            attributionSection
        }
        .scrollContentBackground(.hidden)
        .themedBackground()
        .navigationTitle(Text("天气与通知"))
        .task { await environment.weatherReminders.refreshAuthorizationStatus() }
        .onChange(of: scenePhase) { _, phase in
            // 从系统设置回来时通知权限可能变了（“通知已在系统设置中关闭”一行随之出现 / 消失）。
            guard phase == .active else { return }
            Task { await environment.weatherReminders.refreshAuthorizationStatus() }
        }
        .onChange(of: weather.settings.location) {
            // 改了位置：按新位置重排一次提醒（没开提醒时只撤掉已排的，不取天气）。
            Task { await environment.weatherReminders.reschedule() }
        }
    }

    private var recommendationSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { weather.settings.recommendationUsesWeather },
                set: { weather.setRecommendationUsesWeather($0) }
            )) {
                Text("推荐参考天气")
                    .themedFont(.body)
                    .foregroundStyle(theme.colors.textPrimary)
            }
            .themedListRowBackground()
        } header: {
            Text("推荐")
        } footer: {
            footer("打开后，猜你喜欢和每日推荐会参考当前天气稍微调整，关掉后与原来相同。")
        }
    }

    private var attributionSection: some View {
        Section {
            WeatherAttributionView()
                .themedListRowBackground()
        } header: {
            Text("天气数据")
        } footer: {
            footer("天气数据来自 Apple 天气。")
        }
    }

    private func footer(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .themedFont(.footnote)
            .foregroundStyle(theme.colors.textSecondary)
    }

    /// 设置页“天气与通知”行尾的位置：城市名 / “当前位置” / “未设置”。
    static func locationDetail(for location: WeatherLocationSetting) -> String {
        switch location {
        case .none: String(localized: "未设置")
        case let .manual(city): city.displayName
        case .currentLocation: String(localized: "当前位置")
        }
    }
}

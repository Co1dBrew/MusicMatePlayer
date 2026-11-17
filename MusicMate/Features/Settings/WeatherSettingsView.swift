import MusicMateCore
import SwiftUI

/// 设置 > 天气与通知（1.4；`SettingsRoute.weather` 推入，推入处挂 `.extendsToDockedPlayer()`）：
/// 位置（`WeatherLocationSection`，FR-WX-01）、推荐参考天气（FR-WX-02）、Apple 天气数据标识与法律说明。
/// 天气提醒各项（B5b）加在“推荐”与“天气数据”两组之间，每类提醒一组。
struct WeatherSettingsView: View {
    @Environment(WeatherStore.self) private var weather
    @Environment(\.theme) private var theme

    var body: some View {
        List {
            WeatherLocationSection()
            recommendationSection
            // 天气提醒（B5b）：在这里加分组。
            attributionSection
        }
        .scrollContentBackground(.hidden)
        .themedBackground()
        .navigationTitle(Text("天气与通知"))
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

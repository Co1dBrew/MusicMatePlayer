import SwiftUI
import UIKit

/// 天气位置小节（FR-WX-01 位置；设置 > 天气与通知 > 位置）：当前来源 + “更改”（打开 ``WeatherCityPickerView``）+ 一次性的位置提示。
///
/// 放在 List / Form 里直接用 `WeatherLocationSection()`；首页卡片等其他地方可单用 ``WeatherLocationRow`` 与 ``WeatherLocationNoticeView``。
/// 首页卡片没有位置时的两个按钮：“选择城市”弹出 `WeatherCityPickerView()`，“使用当前位置”调 `await weather.useCurrentLocation()`
/// （失败时 `weather.locationNotice` 给出提示，可用 `WeatherLocationNoticeView` 显示）。
struct WeatherLocationSection: View {
    @Environment(WeatherStore.self) private var weather

    var body: some View {
        Section {
            WeatherLocationRow()
            if let notice = weather.locationNotice {
                WeatherLocationNoticeView(notice: notice)
            }
        } header: {
            Text("位置")
        } footer: {
            Text("手选城市不需要定位权限。使用当前位置时只取粗略位置，每次取天气时定位一次，不在后台定位。")
        }
        .themedListRowBackground()
    }

    /// 当前来源的文字：“手选城市：上海” / “使用当前位置” / “未设置”。
    nonisolated static func summary(for location: WeatherLocationSetting) -> String {
        switch location {
        case .none: String(localized: "未设置")
        case let .manual(city): String(localized: "手选城市：\(city.displayName)")
        case .currentLocation: String(localized: "使用当前位置")
        }
    }
}

/// 当前位置来源 + “更改”按钮（打开城市选择 sheet）；``WeatherStore/useCurrentLocation()`` 进行中时显示进度。
struct WeatherLocationRow: View {
    @Environment(WeatherStore.self) private var weather
    @Environment(\.theme) private var theme
    @State private var isPickerPresented = false

    var body: some View {
        let location = weather.settings.location
        HStack(spacing: 12) {
            Image(systemName: Self.symbol(for: location))
                .foregroundStyle(theme.colors.accent)
                .frame(minWidth: 28)
                .accessibilityHidden(true)
            Text(verbatim: WeatherLocationSection.summary(for: location))
                .themedFont(.body)
                .foregroundStyle(theme.colors.textPrimary)
            Spacer(minLength: 8)
            if weather.isLocating {
                ProgressView()
                    .accessibilityLabel(Text("正在定位"))
            }
            Button {
                isPickerPresented = true
            } label: {
                Text("更改")
                    .themedFont(.body, weight: .medium)
                    .foregroundStyle(theme.colors.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(weather.isLocating)
            .accessibilityLabel(Text("更改天气位置"))
            .accessibilityHint(Text("选择城市或使用当前位置"))
        }
        .sheet(isPresented: $isPickerPresented) {
            WeatherCityPickerView()
        }
    }

    private static func symbol(for location: WeatherLocationSetting) -> String {
        switch location {
        case .none: "mappin.slash"
        case .manual: "mappin.and.ellipse"
        case .currentLocation: "location.fill"
        }
    }
}

/// 一次性的位置提示（``WeatherStore/locationNotice``）：说明文字；权限问题时加“打开系统设置”；“知道了”清掉提示。
struct WeatherLocationNoticeView: View {
    let notice: WeatherLocationNotice
    @Environment(WeatherStore.self) private var weather
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label {
                Text(verbatim: notice.message)
                    .themedFont(.footnote)
                    .foregroundStyle(theme.colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "location.slash")
                    .foregroundStyle(theme.colors.textSecondary)
            }
            .padding(.top, 8)
            HStack(spacing: 20) {
                if notice.suggestsSystemSettings {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } label: {
                        buttonLabel(Text("打开系统设置"))
                    }
                    .accessibilityHint(Text("在系统设置中允许 MusicMate 使用位置"))
                }
                Button {
                    weather.dismissLocationNotice()
                } label: {
                    buttonLabel(Text("知道了"))
                }
                .accessibilityLabel(Text("关闭位置提示"))
            }
            .buttonStyle(.borderless)
        }
    }

    private func buttonLabel(_ text: Text) -> some View {
        text
            .themedFont(.footnote, weight: .medium)
            .foregroundStyle(theme.colors.accent)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

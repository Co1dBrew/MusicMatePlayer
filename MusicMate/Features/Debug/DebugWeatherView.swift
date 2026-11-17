#if DEBUG_PANEL
import MusicMateCore
import SwiftUI

/// 调试面板 > 天气覆盖（FR-WX-01）：数据来源开关、模拟天气的覆盖、测试位置、立即刷新、当前状态与本月请求次数。
struct DebugWeatherView: View {
    @Bindable var model: DebugPanelModel

    private var weather: WeatherStore { model.environment.weather }

    var body: some View {
        List {
            Section {
                Toggle(isOn: $model.useMockWeather) {
                    Text("使用模拟天气").themedFont(.body)
                }
                .themedListRowBackground()
            } footer: {
                DebugWeatherFooter("模拟器上默认打开、真机默认关闭。切换时只换数据来源（WeatherStore 不变），清掉缓存的快照与来源标识后立即重新获取。")
            }
            if model.useMockWeather, let mock = model.environment.mockWeather {
                DebugWeatherOverridesSection(mock: mock, weather: weather, reminders: model.environment.weatherReminders)
            }
            DebugWeatherActionsSection(weather: weather, reminders: model.environment.weatherReminders)
            DebugWeatherRemindersSection(reminders: model.environment.weatherReminders, weather: weather)
            DebugWeatherStatusSection(weather: weather)
        }
        .scrollContentBackground(.hidden)
        .themedBackground()
        .navigationTitle(Text("天气覆盖"))
    }
}

private struct DebugWeatherOverridesSection: View {
    @Bindable var mock: MockWeatherProvider
    let weather: WeatherStore
    let reminders: WeatherReminderScheduler

    /// 每个温度带一个代表值。
    private static let temperatures: [Double] = [-5, 5, 18, 28, 35]
    private static let rainDelays = [5, 15, 20, 30]

    var body: some View {
        Section {
            Picker(selection: $mock.overrides.category) {
                ForEach(WeatherCategory.allCases, id: \.self) { category in
                    Text(verbatim: category.displayName).tag(category)
                }
            } label: {
                Text("天气类别").themedFont(.body)
            }
            .themedListRowBackground()
            Picker(selection: $mock.overrides.daylight) {
                ForEach(MockWeatherDaylight.allCases, id: \.self) { option in
                    Text(verbatim: option.title).tag(option)
                }
            } label: {
                Text("昼夜").themedFont(.body)
            }
            .themedListRowBackground()
            Picker(selection: $mock.overrides.apparentTemperature) {
                Text(verbatim: "默认（\(Int(MockWeatherProvider.defaultApparentTemperature))°C）").tag(Double?.none)
                ForEach(Self.temperatures, id: \.self) { value in
                    Text(verbatim: "\(Int(value))°C · \(TemperatureBand(apparentTemperature: value).displayName)").tag(Double?.some(value))
                }
            } label: {
                Text("体感温度").themedFont(.body)
            }
            .themedListRowBackground()
            Menu {
                ForEach(Self.rainDelays, id: \.self) { minutes in
                    Button {
                        mock.simulateRain(inMinutes: minutes)
                        // 拿到有雨的预报后重排，让降水提醒排上（E2E-23 的模拟器路径）。
                        Task {
                            await weather.refresh(force: true)
                            await reminders.reschedule()
                        }
                    } label: {
                        Text(verbatim: "\(minutes) 分钟后开始下雨")
                    }
                }
            } label: {
                Label("模拟 N 分钟后开始下雨", systemImage: "cloud.rain").themedFont(.body)
            }
            .themedListRowBackground()
            if let start = mock.overrides.rainStartsAt {
                SettingsValueRow("开始下雨", value: start.formatted(date: .omitted, time: .shortened))
                Button(role: .destructive) {
                    mock.cancelRainSimulation()
                } label: {
                    Text("取消下雨模拟").themedFont(.body)
                }
                .themedListRowBackground()
            }
        } header: {
            Text("覆盖（模拟天气）")
        } footer: {
            DebugWeatherFooter("改动后立即强制刷新。“N 分钟后开始下雨”从按下时算起：逐分钟降水在那之后有雨，逐小时从包含那一刻的小时起为雨，到时当前天气变成小雨；按下后刷新并重排天气提醒（打开了降水提醒、有通知权限时会排上一条降水提醒）。模拟的日出 6:30、日落 17:45。")
        }
        .onChange(of: mock.overrides) {
            Task { await weather.refresh(force: true) }
        }
    }
}

private struct DebugWeatherActionsSection: View {
    let weather: WeatherStore
    let reminders: WeatherReminderScheduler
    @State var testNotificationResult: String? = nil

    /// 快速切换的测试位置（不用在设置页搜索城市）。
    private static let locations = [
        WeatherLocation(displayName: "上海", latitude: 31.2304, longitude: 121.4737),
        WeatherLocation(displayName: "北京", latitude: 39.9042, longitude: 116.4074),
        WeatherLocation(displayName: "伦敦", latitude: 51.5072, longitude: -0.1276),
    ]

    var body: some View {
        Section {
            Menu {
                Button {
                    setLocation(WeatherLocationSetting.none)
                } label: {
                    Text(verbatim: "未设置")
                }
                ForEach(Self.locations, id: \.self) { location in
                    Button {
                        setLocation(.manual(location))
                    } label: {
                        Text(verbatim: location.displayName)
                    }
                }
            } label: {
                Label("设置测试位置", systemImage: "mappin.and.ellipse").themedFont(.body)
            }
            .themedListRowBackground()
            Button {
                Task { await weather.refresh(force: true) }
            } label: {
                Label("立即刷新", systemImage: "arrow.clockwise").themedFont(.body)
            }
            .disabled(weather.isRefreshing)
            .themedListRowBackground()
            Button {
                Task {
                    let sent = await reminders.sendTestNotification()
                    testNotificationResult = sent ? "已排好，5 秒后发出" : "没有通知权限（可以在系统设置中允许）"
                }
            } label: {
                Label("立即发一条测试通知", systemImage: "bell.badge").themedFont(.body)
            }
            .themedListRowBackground()
            if let testNotificationResult {
                SettingsValueRow("测试通知", value: testNotificationResult)
            }
        } header: {
            Text("操作")
        } footer: {
            DebugWeatherFooter("测试位置用来快速切换城市，不用去设置页搜索（城市名只显示在界面上，不写日志）。立即刷新忽略 30 分钟缓存，计一次请求。“立即发一条测试通知”5 秒后发出，不受每日上限与免打扰限制，用当前情境；还没决定过通知权限时先申请。")
        }
    }

    private func setLocation(_ location: WeatherLocationSetting) {
        weather.setLocation(location)
        Task { await weather.refresh() }
    }
}

/// 天气提醒（FR-WX-08）：通知权限、已排未发的提醒（时间 + 类型）、立即重排；“降水提醒”调试开关跳过说明页，只在调试时用。
private struct DebugWeatherRemindersSection: View {
    let reminders: WeatherReminderScheduler
    let weather: WeatherStore

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { weather.settings.reminders.precipitationEnabled },
                set: { enabled in
                    Task {
                        if enabled, await reminders.refreshAuthorizationStatus() == .notDetermined {
                            _ = await reminders.requestAuthorization()
                        }
                        await reminders.updateSettings { $0.setEnabled(enabled, for: .precipitation) }
                    }
                }
            )) {
                Text("降水提醒（调试开关）").themedFont(.body)
            }
            .themedListRowBackground()
            SettingsValueRow("通知权限", value: reminders.authorizationStatus?.logName ?? "未读取")
            if reminders.scheduled.isEmpty {
                SettingsValueRow("已排未发", value: "无")
            }
            ForEach(reminders.scheduled) { reminder in
                HStack {
                    Text(verbatim: reminder.fireDate.formatted(date: .abbreviated, time: .shortened)).themedFont(.body)
                    Spacer()
                    Text(verbatim: reminder.kind.displayName).themedFont(.body)
                }
                .accessibilityElement(children: .combine)
                .themedListRowBackground()
            }
            Button {
                Task { await reminders.reschedule() }
            } label: {
                Label("立即重排", systemImage: "arrow.triangle.2.circlepath").themedFont(.body)
            }
            .themedListRowBackground()
        } header: {
            Text("天气提醒")
        } footer: {
            DebugWeatherFooter("列出本 App 加进通知中心、还没到时间的天气提醒（时间 + 类型）。正式入口在 设置 > 天气与通知 > 天气提醒（先说明再请求权限）；这里的“降水提醒（调试开关）”跳过说明页，第一次会直接申请通知权限，再用“N 分钟后开始下雨”排一条。")
        }
        .task { await reminders.refreshAuthorizationStatus() }
    }
}

private struct DebugWeatherStatusSection: View {
    let weather: WeatherStore

    var body: some View {
        Section {
            SettingsValueRow("状态", value: stateText)
            SettingsValueRow("位置", value: locationText)
            SettingsValueRow("当前情境", value: weather.currentScene?.displayName ?? "—")
            SettingsValueRow("当前天气", value: currentText)
            SettingsValueRow("本月 WeatherKit 请求", value: "\(weather.monthlyRequestCount) 次")
            SettingsValueRow("最近错误码", value: weather.lastErrorCode ?? "无")
        } header: {
            Text("当前状态")
        } footer: {
            DebugWeatherFooter("当前情境按快照与此刻的时间算（日出日落取今天的逐日预报）。请求次数：每次调用数据来源取快照或逐分钟降水加 1，按公历月归零；使用模拟天气时也计数，用来检查缓存是否生效。")
        }
    }

    private var stateText: String {
        switch weather.state {
        case .idle: "未获取"
        case .loading: "获取中…"
        case let .available(snapshot):
            "可用（\(snapshot.fetchedAt.formatted(date: .omitted, time: .shortened)) 获取\(weather.isRefreshing ? "，正在刷新" : "")）"
        case .unavailable(.noLocation): "不可用：未设置位置"
        case .unavailable(.offline): "不可用：离线"
        case .unavailable(.failed): "不可用：请求失败"
        }
    }

    private var locationText: String {
        switch weather.settings.location {
        case .none: "未设置"
        case let .manual(location): "手选：\(location.displayName)"
        case .currentLocation: weather.coordinateSource == nil ? "当前位置（未接定位）" : "当前位置"
        }
    }

    private var currentText: String {
        guard let current = weather.current else { return "—" }
        let feelsLike = current.apparentTemperature.formatted(.number.precision(.fractionLength(0)))
        return "\(current.category.displayName) · \(current.isDaylight ? "白天" : "夜间") · 体感 \(feelsLike)°C（\(current.temperatureBand.displayName)）"
    }
}

private struct DebugWeatherFooter: View {
    let text: String
    @Environment(\.theme) private var theme

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(verbatim: text)
            .themedFont(.footnote)
            .foregroundStyle(theme.colors.textSecondary)
    }
}
#endif

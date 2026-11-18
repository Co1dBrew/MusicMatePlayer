import Foundation
import MusicMateCore

/// iCloud 同步的设置字段表（FR-SYNC-01，`SettingsSyncAdapter`）。
///
/// 加字段：在这里写键名（`Key`，上线后不能改）、读本机值、写回本机（走设置页同一代码路径，不弹说明框、权限框）与变更通知来源，
/// 再在 `AppEnvironment` 登记设置适配器时带上。状态里还没有的新字段由适配器按 `Date.distantPast` 补上本机值。
extension SettingsSyncField {
    nonisolated enum Key {
        static let listeningLog = "personalization.listeningLog"
        static let recommendationSignals = "personalization.recommendationSignals"
        static let themeID = "appearance.themeId"
        static let weatherBackgroundEffects = "appearance.weatherBackgroundEffects"
        static let iconFollowsTheme = "appearance.iconFollowsTheme"
        static let favoritesPlaylistID = "localPlaylists.favoritesPlaylistID"
        static let weatherLocation = "weather.location"
        static let weatherRecommendation = "weather.recommendationUsesWeather"
        static let weatherMorningTime = "weather.reminders.morningTime"
        static let weatherDailyLimit = "weather.reminders.dailyLimit"
        static let weatherQuietHours = "weather.reminders.quietHours"

        /// 天气提醒四类各自的开关。
        static func weatherReminder(_ kind: WeatherReminderKind) -> String {
            switch kind {
            case .precipitation: "weather.reminders.precipitation"
            case .weatherChange: "weather.reminders.weatherChange"
            case .sunset: "weather.reminders.sunset"
            case .morningGreeting: "weather.reminders.morningGreeting"
            }
        }
    }

    /// 个性化两个开关（偏好 `AppPreferences.listeningLogEnabled`、`recommendationSignalsEnabled`）；首启引导、各种邀请标记等
    /// 其余偏好不同步。写回经 `ListeningRecorder.setEnabled` / `PersonalizationSettings.setRecommendationSignalsEnabled`
    /// （关掉收听日志时丢弃进行中的会话，与设置页相同）；本机收听日志不可用时（设置页的开关也是禁用的）不写。
    static func personalization(listening: ListeningRecorder, personalization: PersonalizationSettings) -> [SettingsSyncField] {
        [
            SettingsSyncField(
                key: Key.listeningLog,
                source: SettingsSyncSource(id: "listening") { listening.onEnabledChange = $0 },
                read: { .bool(listening.isEnabled) },
                write: { value in
                    guard let enabled = value.boolValue, listening.isAvailable else { return }
                    listening.setEnabled(enabled)
                }
            ),
            SettingsSyncField(
                key: Key.recommendationSignals,
                source: SettingsSyncSource(id: "personalization") { personalization.onEnabledChange = $0 },
                read: { .bool(personalization.recommendationSignalsEnabled) },
                write: { value in
                    guard let enabled = value.boolValue else { return }
                    personalization.setRecommendationSignalsEnabled(enabled)
                }
            ),
        ]
    }

    /// 外观：主题选择（`ThemeStore.selectedThemeID`）、天气背景效果、App 图标是否跟随主题（PRD 只写了是否跟随，选的哪个图标不同步）。
    /// 主题写回走主题预览页“应用”的路径（`dismissFollowNotice` + `apply(themeID:)`；图标跟随主题时照常换图标）；
    /// 本机没有这个主题（导入的主题包不同步）或当前权益下锁定时保持原主题，不弹购买页。
    static func appearance(themes: ThemeStore, icons: AppIconManager, isPro: @escaping @MainActor () -> Bool) -> [SettingsSyncField] {
        let source = SettingsSyncSource(id: "appearance") { themes.onAppearanceChange = $0 }
        return [
            SettingsSyncField(
                key: Key.themeID,
                source: source,
                read: { .string(themes.selectedThemeID) },
                write: { value in
                    guard let id = value.stringValue, let theme = themes.theme(withID: id),
                          !themes.isLocked(theme, isPro: isPro()) else { return }
                    icons.dismissFollowNotice()
                    themes.apply(themeID: id)
                }
            ),
            SettingsSyncField(
                key: Key.weatherBackgroundEffects,
                source: source,
                read: { .bool(themes.weatherBackgroundEffectsEnabled) },
                write: { value in
                    guard let enabled = value.boolValue else { return }
                    themes.weatherBackgroundEffectsEnabled = enabled
                }
            ),
            SettingsSyncField(
                key: Key.iconFollowsTheme,
                source: source,
                read: { .bool(themes.iconMode == .followTheme) },
                write: { value in
                    guard let follows = value.boolValue else { return }
                    icons.iconFollowsTheme = follows
                }
            ),
        ]
    }

    /// 快速收藏的目标歌单（`LocalPlaylistStore.favoritesPlaylistID`，没选时为空字符串）。store 只接受本机已有的歌单，
    /// 而歌单记录可能比设置晚到：先不写，记下等歌单到了（store 通知）再写回，选择不丢。
    static func favoritesPlaylist(_ store: LocalPlaylistStore) -> SettingsSyncField {
        SettingsSyncField(
            key: Key.favoritesPlaylistID,
            source: SettingsSyncSource(id: "localPlaylists") { store.onAnyChange = $0 },
            read: { .string(store.favoritesPlaylistID?.uuidString ?? "") },
            write: { value in
                guard let text = value.stringValue else { return }
                if text.isEmpty {
                    try? store.setFavoritesPlaylist(id: nil)
                } else if let id = UUID(uuidString: text), store.playlist(id: id) != nil {
                    try? store.setFavoritesPlaylist(id: id)
                }
            },
            retriesPendingWrite: true
        )
    }

    /// 天气（`WeatherStore.settings`，来源 `WeatherStore.onSettingsChange`）：位置、推荐参考天气、天气提醒（四类开关、早晨时间、
    /// 每日上限、免打扰时段各一个字段）。上次手选的城市、最近定位的坐标、提醒的同意说明都是本机的，不同步。
    /// - 位置：手选城市（名称 + 坐标）或“使用当前位置”（值见 ``weatherLocationValue(_:)``）。写回后刷新天气、重排提醒（同城市选择
    ///   与设置页）。“使用当前位置”只在本机已有定位权限时切换，没有就保持本机原位置、不弹授权框；“未设置”（默认值，或定位失败
    ///   退回）不是用户的选择，不写回。
    /// - 提醒：写回经 `WeatherReminderScheduler.updateSettings`（预约 / 取消后台刷新并重排）；不弹同意说明、不申请通知权限，
    ///   本机没有通知权限时只是排不出提醒（设置页照常显示系统状态）。设置当场写入（适配器写完马上读回比较），重排随后完成。
    static func weather(_ weather: WeatherStore, reminders: WeatherReminderScheduler) -> [SettingsSyncField] {
        let source = SettingsSyncSource(id: "weather") { weather.onSettingsChange = $0 }
        func reminderField(
            _ key: String,
            read: @escaping @MainActor (WeatherReminderSettings) -> SyncValue,
            update: @escaping @MainActor (inout WeatherReminderSettings, SyncValue) -> Bool
        ) -> SettingsSyncField {
            SettingsSyncField(
                key: key,
                source: source,
                read: { read(weather.settings.reminders) },
                write: { value in
                    var settings = weather.settings.reminders
                    guard update(&settings, value) else { return }
                    // 立即开始：写入设置这一段在返回前完成，重排接着在后面做。
                    Task.immediate { [settings] in await reminders.updateSettings(settings) }
                }
            )
        }
        let toggles = WeatherReminderKind.allCases.map { kind in
            reminderField(Key.weatherReminder(kind), read: { .bool($0.isEnabled(kind)) }) { settings, value in
                guard let enabled = value.boolValue else { return false }
                settings.setEnabled(enabled, for: kind)
                return true
            }
        }
        let location = SettingsSyncField(
            key: Key.weatherLocation,
            source: source,
            read: { weatherLocationValue(weather.settings.location) },
            write: { value in
                guard let location = weatherLocation(from: value) else { return }
                switch location {
                case .none:
                    return
                case .currentLocation:
                    guard weather.coordinateSource?.isAuthorized == true else { return }
                case .manual:
                    break
                }
                weather.setLocation(location)
                Task {
                    await weather.refresh()
                    await reminders.reschedule()
                }
            }
        )
        let recommendation = SettingsSyncField(
            key: Key.weatherRecommendation,
            source: source,
            read: { .bool(weather.settings.recommendationUsesWeather) },
            write: { value in
                guard let enabled = value.boolValue else { return }
                weather.setRecommendationUsesWeather(enabled)
            }
        )
        return [location, recommendation] + toggles + [
            reminderField(Key.weatherMorningTime, read: { .int($0.morningTime.minutesSinceMidnight) }) { settings, value in
                guard let minutes = value.intValue else { return false }
                settings.morningTime = timeOfDay(minutes)
                return true
            },
            reminderField(Key.weatherDailyLimit, read: { .int($0.dailyLimit) }) { settings, value in
                guard let limit = value.intValue else { return false }
                settings.dailyLimit = limit
                return true
            },
            reminderField(Key.weatherQuietHours, read: { .string(quietHoursText($0)) }) { settings, value in
                let parts = value.stringValue?.split(separator: "-").compactMap { Int($0) } ?? []
                guard parts.count == 2 else { return false }
                settings.quietHoursStart = timeOfDay(parts[0])
                settings.quietHoursEnd = timeOfDay(parts[1])
                return true
            },
        ]
    }

    /// 天气位置在设置记录里的值：JSON（键名排序，同一位置编出的字节相同）`{"mode": "manual" | "currentLocation" | "none", "city": …}`，
    /// 城市沿用 `WeatherLocation` 的编码（名称与经纬度）。
    static func weatherLocationValue(_ location: WeatherLocationSetting) -> SyncValue {
        let payload = switch location {
        case .none: WeatherLocationPayload(mode: "none", city: nil)
        case let .manual(city): WeatherLocationPayload(mode: "manual", city: city)
        case .currentLocation: WeatherLocationPayload(mode: "currentLocation", city: nil)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return .data((try? encoder.encode(payload)) ?? Data())
    }

    /// ``weatherLocationValue(_:)`` 的反向；认不出的值为 nil（不写回）。
    static func weatherLocation(from value: SyncValue) -> WeatherLocationSetting? {
        guard case let .data(data) = value,
              let payload = try? JSONDecoder().decode(WeatherLocationPayload.self, from: data) else { return nil }
        switch payload.mode {
        case "none": return WeatherLocationSetting.none
        case "manual": return payload.city.map(WeatherLocationSetting.manual)
        case "currentLocation": return .currentLocation
        default: return nil
        }
    }

    /// 从午夜起的分钟数 → 时刻（超出范围的收进有效范围）。
    private static func timeOfDay(_ minutes: Int) -> WeatherReminderTimeOfDay {
        WeatherReminderTimeOfDay(hour: minutes / 60, minute: minutes % 60)
    }

    /// 免打扰时段：“开始-结束”，各为从午夜起的分钟数。
    private static func quietHoursText(_ settings: WeatherReminderSettings) -> String {
        "\(settings.quietHoursStart.minutesSinceMidnight)-\(settings.quietHoursEnd.minutesSinceMidnight)"
    }
}

/// 天气位置在设置记录里的 JSON（``SettingsSyncField/weatherLocationValue(_:)``）。
private nonisolated struct WeatherLocationPayload: Codable {
    var mode: String
    var city: WeatherLocation?
}

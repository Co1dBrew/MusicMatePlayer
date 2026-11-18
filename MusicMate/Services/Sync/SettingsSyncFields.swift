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
}

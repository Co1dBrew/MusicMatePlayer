#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 播放器对外可见的全部状态 + 引擎状态，用来比较主题切换前后是否完全一致。
private struct PlaybackState: Equatable {
    let queue: [QueueItem]
    let currentIndex: Int?
    let nowPlaying: TrackItem?
    let status: PlayerStatus
    let position: TimeInterval
    let duration: TimeInterval?
    let repeatMode: RepeatMode
    let shuffle: Bool
    let lastError: PlayerError?
    let isTrackingProgress: Bool
    let engineState: EngineState
    let engineTime: TimeInterval

    @MainActor
    init(_ player: PlayerCoordinator, _ engine: MockPlaybackEngine) {
        queue = player.queue
        currentIndex = player.currentIndex
        nowPlaying = player.nowPlaying
        status = player.status
        position = player.position
        duration = player.duration
        repeatMode = player.repeatMode
        shuffle = player.shuffle
        lastError = player.lastError
        isTrackingProgress = player.isTrackingProgress
        engineState = engine.state
        engineTime = engine.playbackTime
    }
}

@MainActor
struct ThemeSwitchPlaybackTests {
    /// E2E-02 的逻辑部分：播放中注册导入主题 → 预览 → 应用，再连续切换全部主题、外观策略、Pro 失效回退、强制默认，
    /// 播放器与引擎的状态完全不变，引擎没有收到任何命令（没有状态回调）。
    @Test func switchingThemesNeverTouchesPlayback() async throws {
        let log = AppLog()
        let auth = MusicAuthService(log: log, initialStatus: .notDetermined)
        auth.simulate(.authorizedSubscribed)
        let store = JSONFileStore(
            directory: URL.temporaryDirectory.appending(path: "ThemeSwitchPlaybackTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        )
        let engine = MockPlaybackEngine(autoAdvance: false)
        let player = PlayerCoordinator(
            engine: engine,
            repository: MockMusicRepository(latency: .zero),
            auth: auth,
            store: store,
            log: log,
            scheduler: ManualPlayerScheduler()
        )
        let tracks = (1 ... 4).map { number in
            TrackItem(
                id: "t\(number)",
                ref: TrackRef(catalogId: "c\(number)")!,
                title: "Song \(number)",
                artistName: "Artist",
                duration: 200,
                source: .catalog
            )
        }
        await player.play(tracks, startAt: 1)
        player.seek(to: 42)
        player.cycleRepeat()
        try #require(player.status == .playing)
        try #require(player.position == 42)
        await Task.yield()

        var engineCallbacks = 0
        let forward = engine.onStateChange
        engine.onStateChange = { state in
            engineCallbacks += 1
            forward?(state)
        }
        let before = PlaybackState(player, engine)

        let themes = ThemeStore(store: store, log: log)
        let imported = ThemeDefinition(
            manifest: ThemeManifest(
                id: "com.example.theme.sunset",
                name: "Sunset",
                appearance: .dark,
                darkColors: PartialThemeColors(DefaultTheme.darkColors)
            ),
            origin: .imported(directory: URL.temporaryDirectory.appending(path: "sunset", directoryHint: .isDirectory))
        )
        themes.register(installed: [imported])
        _ = themes.resolvedTokens(for: imported, systemIsDark: true)
        #expect(themes.apply(themeID: imported.id))
        for _ in 0 ..< 3 {
            for theme in themes.themes {
                themes.apply(themeID: theme.id)
                _ = themes.resolvedTokens(systemIsDark: false)
                _ = themes.resolvedTokens(systemIsDark: true)
            }
        }
        for mode in [AppearanceMode.dark, .light, .system] {
            themes.setAppearanceMode(mode)
        }
        // E2E-26：开关天气背景效果（只是渲染层；选择效果是纯函数）也不碰播放。
        for enabled in [true, false, true] {
            themes.weatherBackgroundEffectsEnabled = enabled
            _ = WeatherBackgroundEffect.select(
                enabled: themes.weatherBackgroundEffectsEnabled, category: .heavyRain, isDaylight: false,
                reduceMotion: true, lowPowerMode: false
            )
            themes.apply(themeID: BuiltInThemes.noirID)
            themes.apply(themeID: BuiltInThemes.defaultID)
        }
        themes.apply(themeID: "com.example.theme.missing")
        themes.apply(themeID: BuiltInThemes.vinylID)
        themes.enforceEntitlement(isPro: false)
        themes.register(installed: [])
        themes.forceDefaultTheme()
        await Task.yield()

        #expect(PlaybackState(player, engine) == before)
        #expect(engineCallbacks == 0)
        #expect(store.exists(forKey: .activeAppearance))
    }
}
#endif

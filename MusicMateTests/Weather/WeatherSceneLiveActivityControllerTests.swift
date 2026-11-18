import Foundation
import MusicMateCore
import Observation
import Testing
@testable import MusicMate

/// 假的 ActivityKit：记下调用；`activityIDs` 模拟系统里现有的活动。
@MainActor
private final class FakeActivityClient: WeatherSceneActivityClient {
    enum Call: Equatable {
        case start(WeatherSceneActivityAttributes.ContentState)
        case update(String, WeatherSceneActivityAttributes.ContentState)
        case end(String)
    }

    var areActivitiesEnabled = true
    var activityIDs: [String] = []
    var startError: (any Error)?
    private(set) var calls: [Call] = []
    private var nextNumber = 1

    func start(_ state: WeatherSceneActivityAttributes.ContentState) throws -> String {
        if let startError { throw startError }
        let id = "activity-\(nextNumber)"
        nextNumber += 1
        activityIDs.append(id)
        calls.append(.start(state))
        return id
    }

    func update(id: String, state: WeatherSceneActivityAttributes.ContentState) {
        calls.append(.update(id, state))
    }

    func end(id: String) {
        activityIDs.removeAll { $0 == id }
        calls.append(.end(id))
    }
}

private struct FakeStartError: Error {}

/// 控制器的输入（可观察：`start()` 之后的跟踪也能测）。
@MainActor
@Observable
private final class FakeSource {
    var value = WeatherSceneLiveActivityController.Source()
}

/// 情境播放的实时活动（FR-WX-15）：开始 / 更新 / 结束的规则、设置的旧数据、调试钩子。
@MainActor
struct WeatherSceneLiveActivityControllerTests {
    private let locale = Locale(identifier: "zh_CN")
    private let client = FakeActivityClient()
    private let source = FakeSource()

    private func makeController(foreground: Bool = true) -> WeatherSceneLiveActivityController {
        let source = self.source
        let controller = WeatherSceneLiveActivityController(client: client, log: AppLog(), locale: locale) { source.value }
        if foreground { controller.sceneDidBecomeActive() }
        controller.start()
        return controller
    }

    private func playScene(_ scene: WeatherScene?, song: String? = "Song A", temperature: Double? = 14) {
        source.value = .init(
            isEnabled: true, scene: scene, songTitle: song, artistName: "Artist", temperatureCelsius: temperature
        )
    }

    private func state(
        _ scene: WeatherScene, song: String? = "Song A", artist: String? = "Artist", temperature: Double? = 14
    ) -> WeatherSceneActivityAttributes.ContentState {
        WeatherSceneLiveActivityController.contentState(
            scene: scene, songTitle: song, artistName: artist, temperatureCelsius: temperature, locale: locale
        )
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("timed out")
    }

    // MARK: 开始

    @Test func startsWhenSceneStreamBegins() {
        let controller = makeController()
        #expect(client.calls.isEmpty)
        playScene(.rainy)
        controller.reconcile()
        let expected = state(.rainy)
        #expect(client.calls == [.start(expected)])
        #expect(expected.sceneRawValue == "rainy")
        #expect(expected.sceneName == "雨天")
        #expect(expected.symbolName == WeatherScene.rainy.symbolName)
        #expect(expected.temperatureText == WeatherTemperatureText.string(celsius: 14, locale: locale))
        #expect(expected.songTitle == "Song A")
        #expect(expected.artistName == "Artist")
    }

    @Test func staysOffWhenSettingIsOff() {
        let controller = makeController()
        source.value = .init(isEnabled: false, scene: .rainy, songTitle: "Song A")
        controller.reconcile()
        #expect(client.calls.isEmpty)
    }

    @Test func ignoresStreamsWithoutScene() {
        // “猜你喜欢”等非情境流：`PlaybackStreamInfo.scene` 为 nil。
        let controller = makeController()
        playScene(nil)
        controller.reconcile()
        #expect(client.calls.isEmpty)
    }

    @Test func startsOnlyInForeground() {
        let controller = makeController(foreground: false)
        playScene(.rainy)
        controller.reconcile()
        #expect(client.calls.isEmpty)
        // 回到前台时情境流还在：补上。
        controller.sceneDidBecomeActive()
        #expect(client.calls == [.start(state(.rainy))])
        // 在后台照常更新。
        controller.sceneDidEnterBackground()
        playScene(.rainy, song: "Song B")
        controller.reconcile()
        #expect(client.calls.last == .update("activity-1", state(.rainy, song: "Song B")))
    }

    @Test func respectsSystemSetting() {
        client.areActivitiesEnabled = false
        let controller = makeController()
        #expect(!controller.isSystemEnabled)
        playScene(.rainy)
        controller.reconcile()
        #expect(client.calls.isEmpty)
        client.areActivitiesEnabled = true
        controller.refreshSystemPermission()
        #expect(controller.isSystemEnabled)
        controller.reconcile()
        #expect(client.calls == [.start(state(.rainy))])
    }

    @Test func retriesAfterStartFails() {
        let controller = makeController()
        client.startError = FakeStartError()
        playScene(.rainy)
        controller.reconcile()
        #expect(client.calls.isEmpty)
        client.startError = nil
        playScene(.rainy, song: "Song B")
        controller.reconcile()
        #expect(client.calls == [.start(state(.rainy, song: "Song B"))])
    }

    // MARK: 更新

    @Test func updatesWhenSongOrTemperatureChanges() {
        let controller = makeController()
        playScene(.rainy)
        controller.reconcile()
        playScene(.rainy, song: "Song B")
        controller.reconcile()
        controller.reconcile()
        playScene(.rainy, song: "Song B", temperature: 9)
        controller.reconcile()
        playScene(.rainy, song: "Song B", temperature: nil)
        controller.reconcile()
        #expect(client.calls == [
            .start(state(.rainy)),
            .update("activity-1", state(.rainy, song: "Song B")),
            .update("activity-1", state(.rainy, song: "Song B", temperature: 9)),
            .update("activity-1", state(.rainy, song: "Song B", temperature: nil)),
        ])
        #expect(state(.rainy, temperature: nil).temperatureText == nil)
    }

    @Test func changingSceneUpdatesTheSameActivity() {
        let controller = makeController()
        playScene(.rainy)
        controller.reconcile()
        playScene(.snowy)
        controller.reconcile()
        #expect(client.calls == [.start(state(.rainy)), .update("activity-1", state(.snowy))])
    }

    @Test func doesNotRestartAfterUserDismissesInSameStream() {
        let controller = makeController()
        playScene(.rainy)
        controller.reconcile()
        client.activityIDs.removeAll() // 用户在锁屏上划掉
        playScene(.rainy, song: "Song B")
        controller.reconcile()
        #expect(client.calls == [.start(state(.rainy)), .update("activity-1", state(.rainy, song: "Song B"))])
        // 换了情境（新的情境流）：重新开始。
        playScene(.snowy)
        controller.reconcile()
        #expect(client.calls.last == .start(state(.snowy)))
    }

    @Test func followsSourceChangesAfterStart() async throws {
        let controller = makeController()
        playScene(.rainy)
        try await waitUntil { client.calls.count == 1 }
        playScene(.rainy, song: "Song B")
        try await waitUntil { client.calls.count == 2 }
        #expect(client.calls == [.start(state(.rainy)), .update("activity-1", state(.rainy, song: "Song B"))])
        withExtendedLifetime(controller) {}
    }

    // MARK: 结束

    @Test func endsWhenSceneStreamEnds() {
        let controller = makeController()
        playScene(.rainy)
        controller.reconcile()
        // 改播别的、停止、清空队列：`currentStream` 为 nil（或换成不带情境的流）。
        playScene(nil, song: "Other")
        controller.reconcile()
        controller.reconcile()
        #expect(client.calls == [.start(state(.rainy)), .end("activity-1")])
        #expect(client.activityIDs.isEmpty)
    }

    @Test func turningSettingOffEndsAndOnStartsAgain() {
        let controller = makeController()
        playScene(.rainy)
        controller.reconcile()
        source.value.isEnabled = false
        controller.reconcile()
        source.value.isEnabled = true
        controller.reconcile()
        #expect(client.calls == [.start(state(.rainy)), .end("activity-1"), .start(state(.rainy))])
    }

    @Test func endsLeftoverActivitiesOnStart() {
        client.activityIDs = ["old-1", "old-2"]
        _ = makeController()
        #expect(client.calls == [.end("old-1"), .end("old-2")])
        #expect(client.activityIDs.isEmpty)
    }

    // MARK: 内容与设置

    @Test func contentStateClampsLongText() {
        let long = String(repeating: "歌", count: 200)
        let clamped = state(.rainy, song: long, artist: long)
        #expect(clamped.songTitle?.count == WeatherSceneActivityAttributes.ContentState.maxTextLength)
        #expect(clamped.artistName?.count == WeatherSceneActivityAttributes.ContentState.maxTextLength)
    }

    @Test func weatherSettingsDefaultsLiveActivityOff() throws {
        #expect(!WeatherSettings().sceneLiveActivityEnabled)
        // 旧版本写的设置没有这个字段：读出来是关，其他字段照旧。
        let old = Data(#"{"recommendationUsesWeather":false}"#.utf8)
        let decoded = try JSONDecoder().decode(WeatherSettings.self, from: old)
        #expect(!decoded.sceneLiveActivityEnabled)
        #expect(!decoded.recommendationUsesWeather)
        var settings = WeatherSettings()
        settings.sceneLiveActivityEnabled = true
        let roundTrip = try JSONDecoder().decode(WeatherSettings.self, from: JSONEncoder().encode(settings))
        #expect(roundTrip.sceneLiveActivityEnabled)
    }

    #if DEBUG_PANEL
    @Test func demoScreenParsesLiveActivityPreview() {
        #expect(AppDemoScreen.parse("liveActivityPreview") == .liveActivityPreview(.rainy))
        #expect(AppDemoScreen.parse("liveActivityPreview:snowy") == .liveActivityPreview(.snowy))
        #expect(AppDemoScreen.parse("liveActivityPreview:storm") == nil)
    }
    #endif
}

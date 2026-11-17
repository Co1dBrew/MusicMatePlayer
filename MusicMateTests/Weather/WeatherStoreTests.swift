import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 缓存、强制刷新、并发合并、失败降级、换位置、持久化、按月计数、情境、来源标识。
@MainActor
struct WeatherStoreTests {
    private let fileStore = JSONFileStore(
        directory: URL.temporaryDirectory.appending(path: "WeatherStoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    )
    private let provider = FakeWeatherProvider()
    private let clock = WeatherTestClock(WeatherTestDates.date(2026, 11, 16, 12))
    private let shanghai = WeatherLocation(displayName: "上海", latitude: 31.2304, longitude: 121.4737)
    private let beijing = WeatherLocation(displayName: "北京", latitude: 39.9042, longitude: 116.4074)

    private func makeStore(provider: FakeWeatherProvider? = nil, allowsRequests: Bool = true) -> WeatherStore {
        let clock = clock
        return WeatherStore(
            provider: provider ?? self.provider,
            store: fileStore,
            log: AppLog(),
            allowsRequests: allowsRequests,
            calendar: WeatherTestDates.calendar,
            now: { clock.now }
        )
    }

    @Test func noLocationIsUnavailableWithoutRequest() async {
        let store = makeStore()
        #expect(store.state == .unavailable(.noLocation))
        await store.refresh()
        #expect(provider.snapshotCalls == 0)
        #expect(store.state == .unavailable(.noLocation))
        #expect(store.monthlyRequestCount == 0)
        #expect(store.currentScene == nil)
    }

    @Test func freshSnapshotIsNotRequestedAgainWithinThirtyMinutes() async {
        let store = makeStore()
        store.setLocation(.manual(shanghai))
        #expect(store.state == .idle)
        await store.refresh()
        #expect(provider.snapshotCalls == 1)
        #expect(store.snapshot?.fetchedAt == clock.now)
        clock.now += 29 * 60
        await store.refresh()
        #expect(provider.snapshotCalls == 1)
        clock.now += 60
        await store.refresh()
        #expect(provider.snapshotCalls == 2)
        #expect(store.monthlyRequestCount == 2)
    }

    @Test func forceRequestsEvenWhenFresh() async {
        let store = makeStore()
        store.setLocation(.manual(shanghai))
        await store.refresh()
        await store.refresh(force: true)
        #expect(provider.snapshotCalls == 2)
    }

    @Test func concurrentRefreshesShareOneRequest() async {
        provider.delay = .milliseconds(50)
        let store = makeStore()
        store.setLocation(.manual(shanghai))
        async let first: Void = store.refresh()
        async let second: Void = store.refresh()
        _ = await (first, second)
        #expect(provider.snapshotCalls == 1)
        #expect(store.snapshot != nil)
    }

    @Test func failuresBecomeUnavailableWithoutThrowing() async {
        let store = makeStore()
        store.setLocation(.manual(shanghai))
        provider.error = .offline
        await store.refresh()
        #expect(store.state == .unavailable(.offline))
        #expect(store.lastErrorCode == "offline")
        provider.error = .notAuthorized
        await store.refresh()
        #expect(store.state == .unavailable(.failed))
        provider.error = .requestFailed(code: "NSURLErrorDomain#-1011")
        await store.refresh()
        #expect(store.state == .unavailable(.failed))
        #expect(provider.snapshotCalls == 3)
        provider.error = nil
        await store.refresh()
        #expect(store.currentCategory == .clear)
        #expect(store.lastErrorCode == nil)
    }

    @Test func failedForcedRefreshKeepsFreshSnapshot() async {
        let store = makeStore()
        store.setLocation(.manual(shanghai))
        await store.refresh()
        provider.error = .offline
        await store.refresh(force: true)
        #expect(store.snapshot != nil)
        #expect(store.lastErrorCode == "offline")
    }

    @Test func changingLocationUsesNewCacheKey() async {
        let store = makeStore()
        store.setLocation(.manual(shanghai))
        await store.refresh()
        store.setLocation(.manual(beijing))
        #expect(store.state == .idle)
        await store.refresh()
        #expect(provider.requestedKeys == ["31.23,121.47", "39.90,116.41"])
        #expect(store.snapshot?.locationKey == "39.90,116.41")
        store.setLocation(WeatherLocationSetting.none)
        #expect(store.state == .unavailable(.noLocation))
    }

    @Test func persistedSnapshotIsUsedByNewStore() async {
        let first = makeStore()
        first.setLocation(.manual(shanghai))
        await first.refresh()

        let other = FakeWeatherProvider()
        let second = makeStore(provider: other)
        #expect(second.settings.location == .manual(shanghai))
        #expect(second.snapshot?.locationKey == "31.23,121.47")
        await second.refresh()
        #expect(other.snapshotCalls == 0)
        #expect(second.monthlyRequestCount == 1)
    }

    @Test func requestCountResetsEachMonth() async {
        clock.now = WeatherTestDates.date(2026, 11, 30, 23, 50)
        let store = makeStore()
        store.setLocation(.manual(shanghai))
        await store.refresh()
        await store.refresh(force: true)
        #expect(store.monthlyRequestCount == 2)
        clock.now = WeatherTestDates.date(2026, 12, 1, 0, 10)
        #expect(store.monthlyRequestCount == 0)
        await store.refresh(force: true)
        _ = try? await store.minuteForecast()
        #expect(provider.minuteCalls == 1)
        #expect(store.monthlyRequestCount == 2)
        #expect(store.requestUsage.month == "2026-12")
        #expect(makeStore().monthlyRequestCount == 2)
    }

    @Test func currentSceneFollowsSnapshotAndTime() async {
        let store = makeStore()
        store.setLocation(.manual(shanghai))
        provider.condition = .thunderstorms
        await store.refresh()
        #expect(store.currentCategory == .thunderstorm)
        #expect(store.currentScene == .rainy)

        provider.condition = .clear
        provider.isDaylight = false
        provider.apparentTemperature = 15
        clock.now = WeatherTestDates.date(2026, 11, 16, 22)
        await store.refresh(force: true)
        #expect(store.currentScene == .night)
        #expect(store.temperatureBand == .comfortable)
        #expect(store.today?.sunset == provider.sunset)
        // 日落后 10 分钟：日落时分优先于夜晚。
        #expect(store.scene(at: WeatherTestDates.date(2026, 11, 16, 17, 40)) == .sunset)

        #expect(store.recommendationScene == .night)
        store.setRecommendationUsesWeather(false)
        #expect(store.recommendationScene == nil)
    }

    @Test func attributionIsLoadedOnceAndClearedWithProvider() async {
        let store = makeStore()
        store.setLocation(.manual(shanghai))
        await store.loadAttribution()
        await store.loadAttribution()
        #expect(provider.attributionCalls == 1)
        #expect(store.attribution == .fallback)
        await store.refresh()

        let other = FakeWeatherProvider()
        store.replaceProvider(other)
        #expect(store.attribution == nil)
        #expect(store.state == .idle)
        await store.refresh()
        #expect(other.snapshotCalls == 1)
    }

    @Test func noRequestsWhenDisabled() async throws {
        let store = makeStore(allowsRequests: false)
        store.setLocation(.manual(shanghai))
        await store.refresh(force: true)
        await store.loadAttribution()
        #expect(try await store.minuteForecast() == nil)
        #expect(provider.snapshotCalls == 0)
        #expect(provider.minuteCalls == 0)
        #expect(provider.attributionCalls == 0)
        #expect(store.state == .idle)
    }
}

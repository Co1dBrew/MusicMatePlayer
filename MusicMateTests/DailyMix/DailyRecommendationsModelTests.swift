import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

// MARK: - 测试辅助

private enum F {
    /// 2026-11-15 04:00 UTC。
    static let day1 = Date(timeIntervalSince1970: 1_794_715_200)
    /// 第二天同一时间。
    static let day2 = day1.addingTimeInterval(86_400)

    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
}

/// 假的信号来源 + 无延迟的 Mock 仓库 + 临时目录里的缓存。
@MainActor
private final class Harness {
    let mock: MockMusicRepository
    let directory: URL
    let store: JSONFileStore
    var signals: PreferenceSignals
    var notSubscribed = false
    var now = F.day1
    var calendar = F.utc
    private let library: [String: TrackItem]
    private(set) var collectCount = 0
    /// 标为不可播放 / 需要订阅的曲目 id（见 `playability(of:)`）。
    var unplayable: Set<String> = []
    var locked: Set<String> = []
    /// 资料库查找按 libraryId 给出的另一首（模拟按 catalogId 匹配到了别的歌）。
    var substitutes: [String: TrackItem] = [:]

    /// 默认：资料库 120 首（Mock 资料库的前 120 首），收藏了其中前 6 首（有明确信号）。
    init(signals: PreferenceSignals? = nil) {
        let mock = MockMusicRepository(latency: .zero)
        let songs = Array(mock.data.librarySongs.prefix(120))
        self.mock = mock
        directory = URL.temporaryDirectory.appending(path: "DailyMixTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        store = JSONFileStore(directory: directory)
        library = Dictionary(songs.map { ($0.ref.preferredKey, $0) }, uniquingKeysWith: { first, _ in first })
        self.signals = signals ?? PreferenceSignals(
            library: songs.map(\.ruleTrack),
            savedTracks: songs.prefix(6).map { song in
                SavedTrackSignal(
                    track: song.ref, title: song.title, artistName: song.artistName,
                    addedAt: F.day1.addingTimeInterval(-3_600), isFavorite: true
                )
            }
        )
    }

    var cache: DailyRecommendationsCache? {
        store.load(DailyRecommendationsCache.self, forKey: .dailyRecommendations)
    }

    /// 同 `PlayerCoordinator.playability(of:)`：不可播放 → unavailable；曲库歌曲在确认未订阅（或标为 locked）时 → requiresSubscription。
    func playability(of track: TrackItem) -> Playability {
        guard track.isPlayable, !unplayable.contains(track.id) else { return .unavailable }
        if track.source == .catalog, notSubscribed || locked.contains(track.id) { return .requiresSubscription }
        return .playable
    }

    func makeModel() -> DailyRecommendationsModel {
        DailyRecommendationsModel(
            sources: DailyRecommendationsModel.Sources(
                collect: {
                    self.collectCount += 1
                    return self.signals
                },
                repository: { self.mock },
                isConfirmedNotSubscribed: { self.notSubscribed },
                libraryItem: { self.substitutes[$0.libraryId ?? ""] ?? self.library[$0.preferredKey] },
                libraryFailure: { nil },
                playability: { self.playability(of: $0) }
            ),
            store: store,
            now: { self.now },
            currentCalendar: { self.calendar }
        )
    }
}

@MainActor
extension Harness {
    /// 同 `makeModel()`，另给推荐参考天气的来源（App 里为 `WeatherStore.recommendationScene`）。
    func makeModel(weather: @escaping @MainActor () -> WeatherScene?) -> DailyRecommendationsModel {
        DailyRecommendationsModel(
            sources: DailyRecommendationsModel.Sources(
                collect: {
                    self.collectCount += 1
                    return self.signals
                },
                repository: { self.mock },
                isConfirmedNotSubscribed: { self.notSubscribed },
                libraryItem: { self.substitutes[$0.libraryId ?? ""] ?? self.library[$0.preferredKey] },
                libraryFailure: { nil },
                playability: { self.playability(of: $0) },
                recommendationScene: weather
            ),
            store: store,
            now: { self.now },
            currentCalendar: { self.calendar }
        )
    }
}

// MARK: - 推荐参考天气（FR-WX-02）

@MainActor
extension DailyRecommendationsModelTests {
    /// 关掉“推荐参考天气”或没有天气（来源返回 nil）：与不传这个来源（1.3）生成的条目、理由、缓存与请求数完全相同。
    @Test func recommendationWeatherOffMatchesPlainDailyMix() async throws {
        let plainHarness = Harness()
        let offHarness = Harness()
        let plain = plainHarness.makeModel()
        let off = offHarness.makeModel(weather: { nil })
        await plain.load()
        await off.load()
        #expect(!plain.entries.isEmpty)
        #expect(off.entries == plain.entries)
        #expect(off.entries.allSatisfy { $0.item.weatherReason == nil && $0.reason == $0.item.source.message })
        let plainMix = try #require(plainHarness.cache?.current)
        #expect(offHarness.cache?.current == plainMix)
        #expect(offHarness.mock.requestCount == plainHarness.mock.requestCount)
    }

    /// 雨天：只多 1 个天气搜索词（多一次曲库请求）；雨天对照表里的流派（爵士、R&B、古典）与天气搜索词搜到的条目理由写
    /// “适合雨天”并存进缓存，其他条目理由不变。
    @Test func recommendationWeatherAddsOneQueryAndRainyReasons() async throws {
        let plainHarness = Harness()
        let rainyHarness = Harness()
        let plain = plainHarness.makeModel()
        let rainy = rainyHarness.makeModel(weather: { .rainy })
        await plain.load()
        await rainy.load()
        #expect(rainyHarness.mock.requestCount == plainHarness.mock.requestCount + 1)
        let entries = rainy.entries
        #expect(entries.contains { $0.reason.hasPrefix("适合雨天") })
        let weather = RecommendationWeather(scene: .rainy)
        for entry in entries {
            let influenced = weather.isWeatherSearch(entry.item.source)
                || WeatherMapping.isStronglyInfluenced(affinity: weather.affinity(of: entry.track.ruleTrack))
            if influenced {
                #expect(entry.reason.hasPrefix("适合雨天"))
            } else {
                #expect(entry.reason == entry.item.source.message)
            }
        }
        let cached = try #require(rainyHarness.cache?.current)
        #expect(cached.items.contains { $0.weatherReason != nil })
    }

    /// 查询清单：没有天气原样；有天气只多 1 个这个情境的搜索词（每个 8 首），同一天总是同一个词，用户自己搜过就不加。
    @Test func weatherAddsOneSearchQueryToTheDailyPlan() throws {
        let planned = [DailyMixQuery(kind: .charts, limit: 30), DailyMixQuery(kind: .searchTerm(term: "周杰伦"), limit: 8)]
        let weather = RecommendationWeather(scene: .rainy)
        let day = "2026-11-15"
        #expect(DailyRecommendationsModel.queries(planned: planned, weather: nil, day: day) == planned)
        let rainy = DailyRecommendationsModel.queries(planned: planned, weather: weather, day: day)
        #expect(rainy.count == planned.count + 1)
        #expect(Array(rainy.prefix(planned.count)) == planned)
        let extra = try #require(rainy.last)
        guard case let .searchTerm(term) = extra.kind else {
            Issue.record("天气查询应为搜索词")
            return
        }
        #expect(WeatherMapping.searchTerms(for: .rainy).contains(term))
        #expect(extra.limit == RecommendationWeather.searchLimit)
        #expect(DailyRecommendationsModel.queries(planned: planned, weather: weather, day: day) == rainy)
        let searched = planned + [DailyMixQuery(kind: .searchTerm(term: term), limit: 8)]
        #expect(DailyRecommendationsModel.queries(planned: searched, weather: weather, day: day) == searched)
    }
}

// MARK: - 当天天气（FR-WX-05）

/// 当天天气的假来源（App 里为 `WeatherStore` 的当前情境、快照的逐小时预报、状态与 `refresh()`）。
/// 取天气要 `refreshDelay`，取完 `isPending` 变 false，情境 / 逐小时换成 `arrivingScene` / `arrivingHourly`。
@MainActor
private final class WeatherFixture {
    var scene: WeatherScene?
    var hourly: [WeatherHourlyForecast]?
    var isPending = false
    var refreshDelay: Duration = .zero
    var arrivingScene: WeatherScene?
    var arrivingHourly: [WeatherHourlyForecast]?
    private(set) var refreshCount = 0
    private(set) var refreshFinished = false

    init(scene: WeatherScene?, hourly: [WeatherHourlyForecast]?) {
        self.scene = scene
        self.hourly = hourly
    }

    func refresh() async {
        refreshCount += 1
        try? await Task.sleep(for: refreshDelay)
        scene = arrivingScene
        hourly = arrivingHourly
        isPending = false
        refreshFinished = true
    }

    /// 2026-11-15（UTC）0–23 点的逐小时预报：14 点前 `morning`、14 点起 `afternoon`。
    static func day(morning: WeatherConditionCode, afternoon: WeatherConditionCode) -> [WeatherHourlyForecast] {
        let start = F.utc.startOfDay(for: F.day1)
        return (0..<24).map { hour in
            let condition = hour < 14 ? morning : afternoon
            let wet = WeatherCategory(condition: condition) == .lightRain
            return WeatherHourlyForecast(
                date: start.addingTimeInterval(TimeInterval(hour) * 3_600), condition: condition,
                isDaylight: (7..<17).contains(hour), temperature: 15, apparentTemperature: 14,
                precipitationChance: wet ? 0.7 : 0.05, precipitationAmount: wet ? 1.2 : 0
            )
        }
    }

    /// 上午小雨、下午阴（当天情境为雨天）。
    static let rainThenCloudy = day(morning: .rain, afternoon: .cloudy)
}

@MainActor
extension Harness {
    /// 同 `makeModel(weather:)`，另给当天天气的来源与等天气的上限。
    func makeModel(weather fixture: WeatherFixture, waitTimeout: Duration = .seconds(3)) -> DailyRecommendationsModel {
        DailyRecommendationsModel(
            sources: DailyRecommendationsModel.Sources(
                collect: {
                    self.collectCount += 1
                    return self.signals
                },
                repository: { self.mock },
                isConfirmedNotSubscribed: { self.notSubscribed },
                libraryItem: { self.substitutes[$0.libraryId ?? ""] ?? self.library[$0.preferredKey] },
                libraryFailure: { nil },
                playability: { self.playability(of: $0) },
                recommendationScene: { fixture.scene },
                recommendationHourly: { fixture.hourly },
                isWeatherPending: { fixture.isPending },
                refreshWeather: { await fixture.refresh() }
            ),
            store: store,
            weatherWaitTimeout: waitTimeout,
            now: { self.now },
            currentCalendar: { self.calendar }
        )
    }
}

@MainActor
extension DailyRecommendationsModelTests {
    /// 有逐小时预报：情境用当天的（8–20 点，上午小雨、下午阴 → 雨天），不用生成时的当前情境（阴天）；当天天气写进缓存，
    /// 页顶说明为“<当天说明> · 多了些适合雨天的歌”，与条目的“适合雨天”一致。
    @Test func dayForecastDrivesSceneAndHeadline() async throws {
        let harness = Harness()
        let model = harness.makeModel(weather: WeatherFixture(scene: .overcast, hourly: WeatherFixture.rainThenCloudy))
        await model.load()
        let outlook = try #require(DailyWeatherOutlook.make(hourly: WeatherFixture.rainThenCloudy, day: F.day1, calendar: F.utc))
        #expect(outlook.scene == .rainy)
        #expect(model.generatedWeather?.scene == .rainy)
        let mix = try #require(harness.cache?.current)
        #expect(mix.weather == outlook.mixWeather)
        #expect(model.entries.contains { $0.reason.hasPrefix("适合雨天") })
        #expect(model.weatherHeadline == "\(outlook.summary) · 多了些适合雨天的歌")
        #expect(model.weatherHeadline == mix.weatherHeadline)
    }

    /// 没有逐小时预报，或当天 8–20 点可用的不足 3 小时：退回生成时的当前情境，不写当天天气，页顶不显示说明。
    @Test func withoutDayForecastFallsBackToCurrentSceneWithoutHeadline() async throws {
        let sparse = Array(WeatherFixture.rainThenCloudy.prefix(10))
        for hourly in [nil, sparse] as [[WeatherHourlyForecast]?] {
            let harness = Harness()
            let model = harness.makeModel(weather: WeatherFixture(scene: .overcast, hourly: hourly))
            await model.load()
            #expect(!model.entries.isEmpty)
            #expect(model.generatedWeather?.scene == .overcast)
            #expect(harness.cache?.current?.weather == nil)
            #expect(model.weatherHeadline == nil)
        }
    }

    /// 关掉“推荐参考天气”（当前情境为 nil）：有逐小时预报也不用，条目、缓存与请求数同 1.3，没有说明。
    @Test func weatherOffIgnoresDayForecast() async throws {
        let plainHarness = Harness()
        let offHarness = Harness()
        let plain = plainHarness.makeModel()
        let off = offHarness.makeModel(weather: WeatherFixture(scene: nil, hourly: WeatherFixture.rainThenCloudy))
        await plain.load()
        await off.load()
        #expect(!off.entries.isEmpty)
        #expect(off.entries == plain.entries)
        #expect(offHarness.cache?.current == plainHarness.cache?.current)
        #expect(offHarness.mock.requestCount == plainHarness.mock.requestCount)
        #expect(off.generatedWeather == nil)
        #expect(off.weatherHeadline == nil)
    }

    /// 已设位置、天气还没取到：生成前先取天气并等它，取到后按当天预报生成；已有天气时不取、不等。
    @Test func firstGenerationWaitsForPendingWeather() async throws {
        let harness = Harness()
        let fixture = WeatherFixture(scene: nil, hourly: nil)
        fixture.isPending = true
        fixture.refreshDelay = .milliseconds(200)
        fixture.arrivingScene = .overcast
        fixture.arrivingHourly = WeatherFixture.rainThenCloudy
        let model = harness.makeModel(weather: fixture)
        await model.load()
        #expect(fixture.refreshCount == 1)
        #expect(fixture.refreshFinished)
        #expect(model.generatedWeather?.scene == .rainy)
        #expect(harness.cache?.current?.weather != nil)
        #expect(model.weatherHeadline != nil)

        let ready = WeatherFixture(scene: .overcast, hourly: WeatherFixture.rainThenCloudy)
        let readyHarness = Harness()
        let readyModel = readyHarness.makeModel(weather: ready)
        await readyModel.load()
        #expect(ready.refreshCount == 0)
        #expect(readyModel.weatherHeadline != nil)
    }

    /// 等天气超时（取天气比上限慢）：不再等，按没有天气生成（同 1.3、没有说明），取天气在后台照常进行。
    @Test func weatherWaitTimesOut() async throws {
        let harness = Harness()
        let fixture = WeatherFixture(scene: nil, hourly: nil)
        fixture.isPending = true
        fixture.refreshDelay = .seconds(10)
        fixture.arrivingScene = .overcast
        fixture.arrivingHourly = WeatherFixture.rainThenCloudy
        let model = harness.makeModel(weather: fixture, waitTimeout: .milliseconds(100))
        await model.load()
        #expect(fixture.refreshCount == 1)
        #expect(!fixture.refreshFinished)
        #expect(!model.entries.isEmpty)
        #expect(model.generatedWeather == nil)
        #expect(harness.cache?.current?.weather == nil)
        #expect(model.weatherHeadline == nil)
    }

    /// 每天一次：当天已生成的推荐不因天气变化重新生成，页顶说明不变（同一实例再进入、冷启动的新实例都一样）。
    @Test func sameDayKeepsHeadlineWhenWeatherChanges() async throws {
        let harness = Harness()
        let fixture = WeatherFixture(scene: .overcast, hourly: WeatherFixture.rainThenCloudy)
        let model = harness.makeModel(weather: fixture)
        await model.load()
        let headline = try #require(model.weatherHeadline)
        let mix = try #require(harness.cache?.current)

        fixture.scene = .sunny
        fixture.hourly = WeatherFixture.day(morning: .clear, afternoon: .clear)
        harness.now = F.day1.addingTimeInterval(6 * 3_600)
        await model.load()
        #expect(model.weatherHeadline == headline)

        let restored = harness.makeModel(weather: fixture)
        await restored.load()
        #expect(restored.weatherHeadline == headline)
        #expect(restored.entries.map(\.id) == model.entries.map(\.id))
        #expect(harness.collectCount == 1)
        #expect(harness.cache?.current == mix)
    }

    /// App 里“天气还没取到”的判断：开着“推荐参考天气”、已设位置、idle / loading 才等；已有天气、取不到、没有位置、关掉都不等。
    @Test func awaitsWeatherOnlyWhenLocatedAndNotYetFetched() {
        let located = WeatherSettings(location: .currentLocation)
        let snapshot = MockWeatherProvider().makeSnapshot(locationKey: "test", at: F.day1)
        #expect(DailyRecommendationsModel.isAwaitingWeather(state: .idle, settings: located))
        #expect(DailyRecommendationsModel.isAwaitingWeather(state: .loading, settings: located))
        #expect(!DailyRecommendationsModel.isAwaitingWeather(state: .available(snapshot), settings: located))
        #expect(!DailyRecommendationsModel.isAwaitingWeather(state: .unavailable(.noLocation), settings: located))
        #expect(!DailyRecommendationsModel.isAwaitingWeather(state: .idle, settings: WeatherSettings()))
        let off = WeatherSettings(location: .currentLocation, recommendationUsesWeather: false)
        #expect(!DailyRecommendationsModel.isAwaitingWeather(state: .idle, settings: off))
    }

    /// 截图钩子的模拟天气：上午小雨、下午阴，逐小时从今天 0 点起 → 晚上也能归纳出“小雨转阴”（雨天）；此刻的天气跟下午的。
    @Test func mockAfternoonCategoryMakesRainThenCloudyDay() throws {
        let evening = F.day1.addingTimeInterval(14 * 3_600)
        let mock = MockWeatherProvider(now: { evening }, calendar: F.utc)
        mock.overrides.category = .lightRain
        mock.overrides.afternoonCategory = .cloudy
        mock.overrides.hourlyFromStartOfDay = true
        let snapshot = mock.makeSnapshot(locationKey: "test", at: evening)
        let outlook = try #require(DailyWeatherOutlook.make(hourly: snapshot.hourly, day: evening, calendar: F.utc))
        #expect(outlook.scene == .rainy)
        #expect(outlook.firstHalf == .lightRain)
        #expect(outlook.secondHalf == .cloudy)
        #expect(snapshot.current.category == .cloudy)
        #expect(snapshot.hourly.last.map { $0.date > evening.addingTimeInterval(22 * 3_600) } == true)
    }
}

@MainActor
struct DailyRecommendationsModelTests {
    // MARK: 缓存与跨天

    @Test func sameDayUsesCacheWithoutRepositoryRequests() async throws {
        let harness = Harness()
        let model = harness.makeModel()
        await model.load()
        let first = model.entries
        #expect(!first.isEmpty)
        #expect(first.contains { !$0.item.isInLibrary })
        #expect(first.allSatisfy { $0.isResolved })
        #expect(harness.cache?.current?.day == "2026-11-15")
        // 缓存文件（`JSONFileStore` 里的 `dailyRecommendations.json`）不随 iCloud 或电脑备份。
        let cacheFile = harness.store.directory.appending(path: "dailyRecommendations.json", directoryHint: .notDirectory)
        #expect(try cacheFile.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let requests = harness.mock.requestCount
        #expect(requests > 0)

        // 同一实例再进入：不发任何仓库请求，也不重新收集信号。
        await model.load()
        #expect(harness.mock.requestCount == requests)
        #expect(harness.collectCount == 1)
        #expect(model.entries == first)

        // 冷启动（新实例）从缓存恢复：不重新生成（曲库“断网”也不影响），只用一次 resolveTracks 换回曲库歌曲。
        harness.mock.catalogMode = .failing(.network)
        let restored = harness.makeModel()
        await restored.load()
        #expect(harness.collectCount == 1)
        #expect(harness.mock.requestCount == requests + 1)
        #expect(restored.entries.map(\.id) == first.map(\.id))
        #expect(restored.entries.allSatisfy { $0.isResolved })
        #expect(restored.note == model.note)
    }

    @Test func newDayRegeneratesAndExcludesYesterday() async throws {
        let harness = Harness()
        let model = harness.makeModel()
        await model.load()
        let yesterday = try #require(harness.cache?.current)
        let requests = harness.mock.requestCount

        harness.now = F.day2
        #expect(model.currentDayKey == "2026-11-16")
        await model.load()
        #expect(harness.collectCount == 2)
        #expect(harness.mock.requestCount > requests)
        let cache = try #require(harness.cache)
        let today = try #require(cache.current)
        #expect(today.day == "2026-11-16")
        #expect(cache.previous == yesterday)
        #expect(!today.items.isEmpty)
        // previousDay 用的是昨天的条目：今天一首都不重复。
        let yesterdayIDs = Set(yesterday.items.map(\.id))
        #expect(today.items.allSatisfy { !yesterdayIDs.contains($0.id) })
        guard case let .loaded(_, day, _) = model.phase else {
            Issue.record("应为 loaded：\(model.phase)")
            return
        }
        #expect(day == "2026-11-16")
    }

    @Test func offlineFallsBackToLibraryAndRetriesOnNextLoad() async throws {
        let harness = Harness()
        harness.mock.catalogMode = .failing(.network)
        let model = harness.makeModel()
        await model.load()
        #expect(model.note == .libraryOnlyOffline)
        #expect(!model.entries.isEmpty)
        #expect(model.entries.allSatisfy { $0.item.isInLibrary })
        #expect(harness.cache?.current?.note == .libraryOnlyOffline)

        // 同一天恢复联网：下次 load 重新生成，加入曲库歌曲；离线那份被替换（不移为 previous）。
        harness.mock.catalogMode = .normal
        await model.load()
        #expect(harness.collectCount == 2)
        #expect(!model.entries.isEmpty)
        #expect(model.note == nil)
        #expect(model.entries.contains { !$0.item.isInLibrary })
        let cache = try #require(harness.cache)
        #expect(cache.current?.note == nil)
        #expect(cache.previous == nil)
    }

    @Test func notSubscribedUsesLibraryOnlyWithoutRequests() async {
        let harness = Harness()
        harness.notSubscribed = true
        let model = harness.makeModel()
        await model.load()
        #expect(model.note == .libraryOnlyNotSubscribed)
        #expect(!model.entries.isEmpty)
        #expect(model.entries.allSatisfy { $0.item.isInLibrary })
        #expect(harness.mock.requestCount == 0)
    }

    // MARK: 只推荐能直接播放的歌

    @Test func unplayableAndLockedCandidatesAreFilteredBeforeComposing() async throws {
        // 先按默认生成一次，记下推荐了哪些歌；另起一份缓存，把其中的资料库歌标为不可播放、曲库歌标为需要订阅后再生成。
        let baseline = Harness()
        let baselineModel = baseline.makeModel()
        await baselineModel.load()
        let picked = baselineModel.entries
        let library = Set(picked.filter { $0.item.track.libraryId != nil }.map(\.track.id))
        let catalog = Set(picked.filter { $0.item.track.libraryId == nil }.map(\.track.id))
        #expect(!library.isEmpty)
        #expect(!catalog.isEmpty)

        let harness = Harness()
        harness.unplayable = library
        harness.locked = catalog
        let model = harness.makeModel()
        await model.load()
        let mix = try #require(harness.cache?.current)
        // 被过滤的没交给 composer（缓存里也没有），换上了别的歌；缓存里的每一首都显示、都能直接播放。
        #expect(!model.entries.isEmpty)
        #expect(model.entries.count <= DailyRecommendationsModel.targetCount)
        #expect(mix.items.map(\.id) == model.entries.map(\.id))
        #expect(model.entries.allSatisfy { !library.contains($0.track.id) && !catalog.contains($0.track.id) })
        #expect(model.entries.allSatisfy { harness.playability(of: $0.track) == .playable })
    }

    @Test func libraryEntryKeepsTheSameLibraryItemInsteadOfAMatchedSong() async throws {
        let harness = Harness()
        let model = harness.makeModel()
        await model.load()
        let first = model.entries
        let target = try #require(first.first { $0.item.track.libraryId != nil })
        let libraryId = try #require(target.item.track.libraryId)
        let other = try #require(first.first { $0.item.track.libraryId == nil }).track

        // 冷启动时资料库查找给了另一首歌（如按 catalogId 匹配到的曲库歌）：不拿来显示，只按 libraryId 解析回同一首。
        harness.substitutes[libraryId] = other
        let restored = harness.makeModel()
        await restored.load()
        #expect(restored.entries.map(\.id) == first.map(\.id))
        let entry = try #require(restored.entries.first { $0.id == target.id })
        #expect(entry.track.id == target.track.id)
        #expect(entry.track.ref.libraryId == libraryId)
        #expect(restored.entries.allSatisfy { entry in
            entry.item.track.libraryId.map { entry.track.ref.libraryId == $0 } ?? true
        })
        #expect(!DailyRecommendationsModel.isSameTrack(other, as: target.item))
        #expect(DailyRecommendationsModel.resolveRef(for: target.item) == TrackRef(libraryId: libraryId))
    }

    @Test func coldStartHidesUnplayableEntriesAndRegeneratesOnceWhenTooFew() async throws {
        let harness = Harness()
        let model = harness.makeModel()
        await model.load()
        #expect(model.entries.count(where: { $0.item.isInLibrary }) < DailyRecommendationsModel.minimumShownCount)

        // 冷启动时已确认未订阅：曲库歌都“需要订阅”，不显示（没有不可播放的占位）；剩下的太少，当天重新生成一次（只用资料库）。
        harness.notSubscribed = true
        let restored = harness.makeModel()
        await restored.load()
        #expect(harness.collectCount == 2)
        #expect(restored.note == .libraryOnlyNotSubscribed)
        #expect(restored.entries.count >= DailyRecommendationsModel.minimumShownCount)
        #expect(restored.entries.allSatisfy { $0.item.isInLibrary && $0.isResolved })
        #expect(harness.cache?.current?.note == .libraryOnlyNotSubscribed)

        // 同一进程再进入：不再重新生成。
        await restored.load()
        #expect(harness.collectCount == 2)
    }

    @Test func librarySnapshotFindsTheSameLibraryEntryByLibraryID() {
        // 上传后被 iTunes Match 匹配的歌，带着另一首曲库歌的 catalogId。
        let uploaded = TrackItem(
            id: "i.1", ref: TrackRef(libraryId: "i.1", catalogId: "c.9")!, title: "银河", artistName: "silence one",
            albumTitle: "A", source: .library
        )
        let other = TrackItem(
            id: "i.2", ref: TrackRef(libraryId: "i.2", catalogId: "c.4")!, title: "Other", artistName: "B",
            albumTitle: "B", source: .library
        )
        let snapshot = LibrarySnapshot(items: [uploaded, other], loadedAt: F.day1, isTruncated: false)
        // 记下的 ref 里 catalogId 过期了：整个 ref 对不上，按 libraryId 仍取到同一首。
        let stale = TrackRef(libraryId: "i.1", catalogId: "c.4")!
        #expect(snapshot.item(for: stale) == nil)
        #expect(snapshot.libraryItem(for: stale)?.id == "i.1")
        // libraryId 不同、catalogId 相同，或只有 catalogId：不换成那一首。
        #expect(snapshot.libraryItem(for: TrackRef(libraryId: "i.3", catalogId: "c.9")!) == nil)
        #expect(snapshot.libraryItem(for: TrackRef(catalogId: "c.9")!) == nil)
    }

    @Test func coldStartWithoutSignalsUsesCharts() async {
        let harness = Harness(signals: PreferenceSignals())
        let model = harness.makeModel()
        await model.load()
        #expect(model.note == .coldStart)
        #expect(model.entries.contains { $0.item.source == .chart })
        #expect(model.entries.allSatisfy { !$0.item.isInLibrary && $0.isResolved })
    }

    @Test func corruptCacheIsQuarantinedAndRegenerated() async throws {
        let harness = Harness()
        try FileManager.default.createDirectory(at: harness.directory, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: harness.directory.appending(path: "dailyRecommendations.json"))
        let model = harness.makeModel()
        await model.load()
        #expect(!model.entries.isEmpty)
        #expect(harness.cache?.current?.day == "2026-11-15")
        let files = try FileManager.default.contentsOfDirectory(atPath: harness.directory.path(percentEncoded: false))
        #expect(files.contains { $0.hasPrefix("dailyRecommendations.corrupt-") })
    }

    // MARK: 日键

    @Test func dayKeyIsGregorianInCurrentTimeZoneEvenWithBuddhistCalendar() {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = TimeZone(identifier: "Asia/Bangkok")!
        // 2026-11-15 20:00 UTC = 曼谷 2026-11-16 03:00。
        let date = Date(timeIntervalSince1970: 1_794_772_800)
        #expect(DailyMixDay.key(for: date, calendar: buddhist) == "2569-11-16")
        #expect(DailyRecommendationsModel.dayKey(for: date, currentCalendar: buddhist) == "2026-11-16")
        #expect(DailyRecommendationsModel.dayKey(for: date, currentCalendar: F.utc) == "2026-11-15")

        let harness = Harness()
        harness.calendar = buddhist
        harness.now = date
        #expect(harness.makeModel().currentDayKey == "2026-11-16")
    }

    // MARK: 查询执行

    @Test func queryKindsMapToSources() async throws {
        let mock = MockMusicRepository(latency: .zero)
        // 相似艺人：按执行器同样的步骤找一位“前两位相似艺人里有歌”的种子，算出预期的各组。
        var seedName: String?
        var expectedSimilar: [DailyMixFetchedGroup] = []
        for name in mock.data.catalogArtists.map(\.name) where seedName == nil {
            let found = try await mock.searchCatalog(term: name, offset: 0, limit: DailyMixQueryRunner.seedSearchLimit)
            guard let artist = CatalogSongFetch.bestArtist(in: found.artists, named: name, nameOf: { $0.name }) else { continue }
            let similar = try await mock.similarArtists(artist)
            var groups: [DailyMixFetchedGroup] = []
            for other in similar.prefix(2) {
                let tracks = try await mock.catalogTopSongs(forArtistNamed: other.name, limit: 3)
                groups.append(DailyMixFetchedGroup(
                    source: .similarArtist(artistName: other.name, seedArtistName: name), tracks: tracks
                ))
            }
            if groups.contains(where: { !$0.tracks.isEmpty }) {
                seedName = name
                expectedSimilar = groups
            }
        }
        let seed = try #require(seedName)
        let known = try #require(mock.data.discoverySongs.first)
        let expectedRecognized = try await mock.catalogTopSongs(forArtistNamed: known.artistName, limit: 4).map(\.ref)
        let shelves = try await mock.personalRecommendations()
        let firstItem = try #require(shelves.flatMap(\.items).first { item in
            if case .station = item { false } else { true }
        })
        let firstSongs = try await mock.songs(in: firstItem, limit: DailyMixQueryRunner.recommendationItemLimit)

        let result = await DailyMixQueryRunner(repository: mock).run([
            DailyMixQuery(kind: .similarArtists(seedArtistName: seed, artistCount: 2), limit: 3),
            DailyMixQuery(kind: .appleMusicRecommendations, limit: 12),
            DailyMixQuery(kind: .charts, limit: 5),
            DailyMixQuery(kind: .artistTopSongs(artistName: known.artistName), limit: 2),
            DailyMixQuery(kind: .recognizedArtist(artistName: known.artistName), limit: 4),
            DailyMixQuery(kind: .searchTerm(term: known.title), limit: 4),
        ])
        #expect(result.succeededCount == 6)
        #expect(result.networkFailureCount == 0)
        #expect(result.otherFailureCount == 0)

        func candidates(_ source: DailyMixSource) -> [DailyMixCandidate] {
            result.candidates.filter { $0.source == source }
        }
        // 相似艺人：种子 → 相似艺人 → 各自的热门歌，每位一组，rank 从 0 起。
        for group in expectedSimilar {
            #expect(candidates(group.source).map(\.track.ref) == group.tracks.map(\.ref))
            #expect(candidates(group.source).map(\.rank) == Array(group.tracks.indices))
        }
        // Apple Music 推荐：专辑 / 歌单依次展开（每项最多 5 首），取够 limit，rank 连续。
        let recommended = candidates(.appleMusicRecommendation)
        #expect(recommended.count == 12)
        #expect(recommended.map(\.rank) == Array(0 ..< 12))
        #expect(recommended.prefix(firstSongs.count).map(\.track.ref) == firstSongs.map(\.ref))
        // 排行榜、偏好艺人 / 识曲艺人（catalogTopSongs）、搜索词（catalogSongs）。
        #expect(candidates(.chart).map(\.track.ref) == mock.data.chartSongs.prefix(5).map(\.ref))
        #expect(candidates(.artistTopSongs(artistName: known.artistName)).count == 2)
        #expect(candidates(.recognizedArtist(artistName: known.artistName)).map(\.track.ref) == expectedRecognized)
        #expect(candidates(.searchTerm(term: known.title)).map(\.track.ref).contains(known.ref))
        // 每个候选都留着 TrackItem（显示、播放直接用）。
        #expect(result.candidates.allSatisfy { result.tracks[$0.track.ref.preferredKey] != nil })
    }

    @Test func slowQueryTimesOutAsNetworkFailure() async {
        let mock = MockMusicRepository(latency: .seconds(30))
        let runner = DailyMixQueryRunner(repository: mock, timeout: .milliseconds(50))
        let result = await runner.run([DailyMixQuery(kind: .charts, limit: 5)])
        #expect(result.networkFailureCount == 1)
        #expect(result.succeededCount == 0)
        #expect(result.candidates.isEmpty)

        #expect(DailyMixQueryRunner.isNetworkFailure(MusicDataError.network))
        #expect(DailyMixQueryRunner.isNetworkFailure(URLError(.notConnectedToInternet)))
        #expect(!DailyMixQueryRunner.isNetworkFailure(MusicDataError.notFound))
    }
}

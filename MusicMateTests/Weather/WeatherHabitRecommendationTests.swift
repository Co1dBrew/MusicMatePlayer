import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

// FR-WX-11：“雨天常听”等情境卡接入“根据你的收听”（当前情境一致时排最前）。
// FR-WX-02：用户自己的天气习惯（FR-WX-10）接入每日推荐、猜你喜欢与情境连续播放（记录不少于 30 条时以习惯为主）。

/// 假数据参考时间之后 12 天上午 9 点（UTC），与 `LocalRecommendationsModelTests` 一致。
@MainActor private let habitNow = MockMusicData.referenceDate.addingTimeInterval(12 * 86_400 + 9 * 3_600)

/// `count` 条某情境下播完的收听记录，轮流落在 `tracks` 上，时间在 `habitNow` 之前（每条间隔 1 小时）。
@MainActor
private func sceneEvents(_ count: Int, on tracks: [RuleTrack], scene: WeatherScene = .rainy) -> [ListeningEvent] {
    let now = habitNow
    return (0 ..< count).map { index in
        ListeningEvent(
            track: tracks[index % tracks.count].ref,
            startAt: now.addingTimeInterval(-Double(index + 1) * 3_600),
            observedSeconds: 240,
            endReason: .completed,
            weather: ListeningWeather(scene: scene, isDaylight: true, temperatureBand: .cold)
        )
    }
}

private func withoutWeather(_ events: [ListeningEvent]) -> [ListeningEvent] {
    events.map { ListeningEvent(track: $0.track, startAt: $0.startAt, observedSeconds: $0.observedSeconds, endReason: $0.endReason) }
}

private func isSceneCard(_ card: LocalRecommendationDisplayCard) -> Bool {
    if case .weatherScene = card.id { true } else { false }
}

// MARK: - “根据你的收听”的情境卡

@MainActor
private final class SceneBox {
    var scene: WeatherScene?
    init(_ scene: WeatherScene?) { self.scene = scene }
}

/// 临时目录里的真实收听日志（已开启）+ Mock 资料库；当前情境由 `box` 给（App 里为 `WeatherStore.recommendationScene`）。
@MainActor
private struct SceneLocalHarness {
    let repository = MockMusicRepository(latency: .zero)
    let recorder: ListeningRecorder
    let box: SceneBox
    let model: LocalRecommendationsModel

    init(scene: WeatherScene?) {
        let root = URL.temporaryDirectory
            .appending(path: "WeatherHabitRecommendationTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = JSONFileStore(directory: root.appending(path: "Store", directoryHint: .isDirectory))
        let logStore = ListeningLogStore(directory: root.appending(path: "ListeningLog", directoryHint: .isDirectory))
        let recorder = ListeningRecorder(logStore: logStore, store: store, log: AppLog())
        recorder.setEnabled(true)
        let box = SceneBox(scene)
        let now = habitNow
        self.recorder = recorder
        self.box = box
        model = LocalRecommendationsModel(
            provider: LibrarySnapshotProvider(),
            recorder: recorder,
            invite: ListeningLogInvite(recorder: recorder, store: store, log: AppLog()),
            recommendationScene: { box.scene },
            now: { now }
        )
    }

    /// 调试面板的示例记录（去掉天气，四类规则卡片照常）+ `rainyPlays` 条雨天播完的记录（资料库前 3 首）。
    func writeEvents(rainyPlays: Int) async throws {
        let library = try await repository.librarySongs(LibraryQuery(limit: ListeningLogSampleGenerator.librarySampleSize)).items
        let samples = ListeningLogSampleGenerator.events(library: library, now: habitNow, seed: ListeningLogSampleGenerator.defaultSeed)
        try await recorder.appendSampleEvents(withoutWeather(samples) + sceneEvents(rainyPlays, on: library.prefix(3).map(\.ruleTrack)))
    }

    func cards() async -> [LocalRecommendationDisplayCard] {
        await model.loadIfNeeded(from: repository)
        if case let .cards(cards) = model.status { return cards }
        return []
    }
}

// MARK: - 每日推荐、猜你喜欢与情境连续播放的习惯

/// Mock 资料库前 120 首；收听记录落在 `habitArtist` 的歌上（选一位对照表里不偏向雨天的艺人，习惯够 30 条时这位的亲和度应当升高）。
@MainActor
private struct HabitLibrary {
    let songs: [TrackItem]
    let habitArtist: String
    var tracks: [RuleTrack] { songs.map(\.ruleTrack) }
    var habitTracks: [RuleTrack] { songs.filter { $0.artistName == habitArtist }.map(\.ruleTrack) }

    init() {
        songs = Array(MockMusicRepository(latency: .zero).data.librarySongs.prefix(120))
        let pick = songs.first { WeatherMapping.tableAffinity(scene: .rainy, genreNames: $0.ruleTrack.genreNames) <= 0 } ?? songs[0]
        habitArtist = pick.artistName
    }

    /// 收听日志开启时收集到的信号：资料库 + `rainyRecords` 条雨天记录。
    func signals(rainyRecords: Int) -> PreferenceSignals {
        PreferenceSignals(library: tracks, listeningEvents: sceneEvents(rainyRecords, on: habitTracks))
    }
}

/// 每日推荐：已确认未订阅（只用资料库、不发曲库请求），推荐参考天气为 `weather`。
@MainActor
private func makeDailyModel(signals: PreferenceSignals, songs: [TrackItem], weather: WeatherScene?) -> DailyRecommendationsModel {
    let byKey = Dictionary(songs.map { ($0.ref.preferredKey, $0) }, uniquingKeysWith: { first, _ in first })
    let mock = MockMusicRepository(latency: .zero)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let utc = calendar
    let now = habitNow
    let directory = URL.temporaryDirectory.appending(path: "WeatherHabitDaily-\(UUID().uuidString)", directoryHint: .isDirectory)
    return DailyRecommendationsModel(
        sources: DailyRecommendationsModel.Sources(
            collect: { signals },
            repository: { mock },
            isConfirmedNotSubscribed: { true },
            libraryItem: { byKey[$0.preferredKey] },
            libraryFailure: { nil },
            recommendationScene: { weather }
        ),
        store: JSONFileStore(directory: directory),
        now: { now },
        currentCalendar: { utc }
    )
}

/// 猜你喜欢（`scene` 为 nil）或情境连续播放：已确认未订阅（只用资料库），推荐参考天气为 `weather`。
@MainActor
private func makeGuessProvider(
    signals: PreferenceSignals, songs: [TrackItem], scene: WeatherScene? = nil, weather: WeatherScene? = nil
) -> GuessYouLikeStreamProvider {
    let byKey = Dictionary(songs.map { ($0.ref.preferredKey, $0) }, uniquingKeysWith: { first, _ in first })
    let now = habitNow
    return GuessYouLikeStreamProvider(
        sources: GuessYouLikeStreamProvider.Sources(
            collect: { signals },
            isConfirmedNotSubscribed: { true },
            libraryItem: { byKey[$0.preferredKey] },
            playability: { $0.isPlayable ? .playable : .unavailable },
            runQueries: { _ in .empty },
            recommendationScene: { weather }
        ),
        scene: scene,
        seed: 7,
        now: { now }
    )
}

/// 交出第一首（建好会话）后进了会话的资料库候选。
@MainActor
private func candidates(of provider: GuessYouLikeStreamProvider) async -> [String: PersonalStreamCandidate] {
    _ = await provider.nextTrack()
    return provider.preparedCandidates
}

@MainActor
struct WeatherHabitRecommendationTests {
    // MARK: 情境卡（FR-WX-11）

    /// 当前情境与卡片一致：“雨天常听”排在所有卡片最前，理由与统计行写雨天听过几次。
    @Test func currentSceneCardComesFirst() async throws {
        let harness = SceneLocalHarness(scene: .rainy)
        try await harness.writeEvents(rainyPlays: 12)
        let cards = await harness.cards()
        let first = try #require(cards.first)
        #expect(cards.count > 1)
        #expect(first.id == .weatherScene(.rainy))
        #expect(first.title == "雨天常听")
        #expect(first.reason.contains("12 次"))
        #expect(LocalRecommendationsText.statsLine(first.stats).contains("12 次"))
        #expect(!first.items.isEmpty)
    }

    /// 关掉“推荐参考天气”（当前情境为 nil）或当前是别的天气：情境卡照常显示（来自自己的收听记录），只是不前置；
    /// 之后当前情境变成雨天，下次 `loadIfNeeded` 重算顺序，雨天卡排到最前，卡片集合不变。
    @Test func sceneCardStaysButIsNotPromotedWithoutMatchingWeather() async throws {
        let harness = SceneLocalHarness(scene: nil)
        try await harness.writeEvents(rainyPlays: 12)
        let off = await harness.cards()
        #expect(off.count > 1)
        #expect(off.contains { $0.id == .weatherScene(.rainy) })
        #expect(off.first?.id != .weatherScene(.rainy))

        harness.box.scene = .sunny
        let sunny = await harness.cards()
        #expect(sunny.map(\.id) == off.map(\.id))

        harness.box.scene = .rainy
        let rainy = await harness.cards()
        #expect(rainy.first?.id == .weatherScene(.rainy))
        #expect(Set(rainy.map(\.id)) == Set(off.map(\.id)))
    }

    /// 某情境下不到 10 次：不出这个情境的卡片（不编造），其余卡片照常。
    @Test func fewerThanTenScenePlaysShowNoSceneCard() async throws {
        let harness = SceneLocalHarness(scene: .rainy)
        try await harness.writeEvents(rainyPlays: 9)
        let cards = await harness.cards()
        #expect(!cards.isEmpty)
        #expect(!cards.contains(where: isSceneCard))
    }

    // MARK: 习惯（FR-WX-02）

    /// 每日推荐：某情境的记录不少于 30 条时，交给 composer 的推荐参考天气带上这个情境的习惯（用画像同一份收听记录与资料库），
    /// 习惯里常听的艺人亲和度高于只按对照表。
    @Test func dailyMixWeatherCarriesHabitWithThirtyRecords() async throws {
        let library = HabitLibrary()
        let signals = library.signals(rainyRecords: 30)
        let model = makeDailyModel(signals: signals, songs: library.songs, weather: .rainy)
        await model.load()
        let weather = try #require(model.generatedWeather)
        let expected = WeatherHabitBuilder.habit(for: .rainy, events: signals.listeningEvents, library: signals.library)
        #expect(weather == RecommendationWeather(scene: .rainy, habit: expected))
        let habit = try #require(weather.habit)
        #expect(habit.scene == .rainy)
        #expect(habit.totalRecords == 30)
        let track = try #require(library.habitTracks.first)
        #expect(weather.affinity(of: track) > RecommendationWeather(scene: .rainy).affinity(of: track))
    }

    /// 猜你喜欢：会话开始时的情境 + 习惯；资料库候选按带习惯的亲和度调分（±20%）。
    @Test func guessYouLikeWeatherCarriesHabitAndScoresWithIt() async throws {
        let library = HabitLibrary()
        let signals = library.signals(rainyRecords: 30)
        let expected = try #require(WeatherHabitBuilder.habit(for: .rainy, events: signals.listeningEvents, library: signals.library))
        let before = await candidates(of: makeGuessProvider(signals: signals, songs: library.songs))
        let rainy = makeGuessProvider(signals: signals, songs: library.songs, weather: .rainy)
        let after = await candidates(of: rainy)
        #expect(rainy.weather == RecommendationWeather(scene: .rainy, habit: expected))
        #expect(rainy.weather?.habit?.totalRecords == 30)
        #expect(rainy.sceneWeather == nil)
        let weather = try #require(rainy.weather)
        #expect(!before.isEmpty)
        #expect(Set(after.keys) == Set(before.keys))
        for (key, original) in before {
            let adjusted = try #require(after[key])
            #expect(abs(adjusted.baseScore - weather.adjustedScore(original.baseScore, for: original.track)) < 1e-9)
        }
    }

    /// 情境连续播放同样带上这个情境的习惯，仍用它自己的 ±40%（`sceneStream`），不读推荐参考天气、不改理由。
    @Test func sceneStreamUsesHabitWithItsOwnFortyPercentCap() async throws {
        let library = HabitLibrary()
        let signals = library.signals(rainyRecords: 30)
        let expected = WeatherHabitBuilder.habit(for: .rainy, events: signals.listeningEvents, library: signals.library)
        let before = await candidates(of: makeGuessProvider(signals: signals, songs: library.songs))
        let stream = makeGuessProvider(signals: signals, songs: library.songs, scene: .rainy, weather: .sunny)
        let after = await candidates(of: stream)
        #expect(stream.weather == nil)
        let sceneWeather = try #require(stream.sceneWeather)
        #expect(sceneWeather == RecommendationWeather(scene: .rainy, habit: expected, config: .sceneStream))
        #expect(sceneWeather.habit?.totalRecords == 30)
        #expect(!before.isEmpty)
        for (key, original) in before {
            let adjusted = try #require(after[key])
            #expect(abs(adjusted.baseScore - sceneWeather.adjustedScore(original.baseScore, for: original.track)) < 1e-9)
            #expect(adjusted.reason == original.reason)
        }
    }

    /// 不到 30 条：习惯照传（记录数 < 30），但不影响结果——分数与亲和度与只按对照表相同。
    @Test func fewerThanThirtyRecordsLeaveScoresToTheTable() async throws {
        let library = HabitLibrary()
        let signals = library.signals(rainyRecords: 29)
        let tableOnly = RecommendationWeather(scene: .rainy)
        let before = await candidates(of: makeGuessProvider(signals: signals, songs: library.songs))
        let rainy = makeGuessProvider(signals: signals, songs: library.songs, weather: .rainy)
        let after = await candidates(of: rainy)
        #expect(rainy.weather?.habit?.totalRecords == 29)
        #expect(!before.isEmpty)
        for (key, original) in before {
            let adjusted = try #require(after[key])
            #expect(abs(adjusted.baseScore - tableOnly.adjustedScore(original.baseScore, for: original.track)) < 1e-9)
        }
        let model = makeDailyModel(signals: signals, songs: library.songs, weather: .rainy)
        await model.load()
        let daily = try #require(model.generatedWeather)
        #expect(daily.habit?.totalRecords == 29)
        #expect(library.tracks.allSatisfy { daily.affinity(of: $0) == tableOnly.affinity(of: $0) })
    }

    /// 关掉“推荐参考天气”：即使收听记录带着天气、够 30 条，也没有天气、没有习惯，结果与记录不带天气时完全相同（即 1.3）。
    @Test func recommendationWeatherOffPassesNoWeatherOrHabit() async {
        let library = HabitLibrary()
        let signals = library.signals(rainyRecords: 40)
        let plainSignals = PreferenceSignals(library: signals.library, listeningEvents: withoutWeather(signals.listeningEvents))

        let offModel = makeDailyModel(signals: signals, songs: library.songs, weather: nil)
        let plainModel = makeDailyModel(signals: plainSignals, songs: library.songs, weather: nil)
        await offModel.load()
        await plainModel.load()
        #expect(offModel.generatedWeather == nil)
        #expect(offModel.phase == plainModel.phase)

        let off = makeGuessProvider(signals: signals, songs: library.songs, weather: nil)
        let offCandidates = await candidates(of: off)
        let plainCandidates = await candidates(of: makeGuessProvider(signals: plainSignals, songs: library.songs))
        #expect(off.weather == nil)
        #expect(off.sceneWeather == nil)
        #expect(!offCandidates.isEmpty)
        #expect(offCandidates == plainCandidates)
    }

    /// 收听日志关闭时收集到的信号没有收听记录（画像也不用）：只有情境、没有习惯；别的情境的记录不算这个情境的习惯。
    @Test func habitNeedsListeningEventsOfThatScene() async {
        let library = HabitLibrary()
        let noLog = await DailyMixPreparation.weather(for: .rainy, signals: PreferenceSignals(library: library.tracks))
        #expect(noLog == RecommendationWeather(scene: .rainy))
        let sunny = await DailyMixPreparation.weather(for: .sunny, signals: library.signals(rainyRecords: 30))
        #expect(sunny.habit == nil)
        #expect(sunny.config == .recommendation)
    }
}

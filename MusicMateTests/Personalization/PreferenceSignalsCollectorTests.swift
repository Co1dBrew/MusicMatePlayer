import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

// MARK: - 测试辅助

private func temporaryDirectory(_ suite: String) -> URL {
    URL.temporaryDirectory.appending(path: "\(suite)/\(UUID().uuidString)", directoryHint: .isDirectory)
}

private func song(_ id: String) -> TrackItem {
    TrackItem(id: id, ref: TrackRef(catalogId: id)!, title: "歌曲 \(id)", artistName: "艺人", duration: 180, source: .catalog)
}

/// 可控的信号来源：记下读了哪些来源。
@MainActor
private final class StubSources {
    var listeningEnabled = false
    var signalsEnabled = false
    private(set) var listeningRequests: [Date] = []
    private(set) var searchReads = 0
    private(set) var recognitionReads = 0

    let library = [LibrarySnapshot.ruleTrack(from: song("l1"))]
    let event = ListeningEvent(
        track: TrackRef(catalogId: "c1")!,
        startAt: Date(timeIntervalSinceReferenceDate: 800_000_000),
        observedSeconds: 200,
        endReason: .completed
    )
    let search = SearchHistoryEntry(query: "周杰伦", date: Date(timeIntervalSinceReferenceDate: 800_000_000))
    let recognition = RecognitionHistoryEntry(title: "晴天", artistName: "周杰伦", date: Date(timeIntervalSinceReferenceDate: 800_000_000))

    var sources: PreferenceSignalsCollector.Sources {
        PreferenceSignalsCollector.Sources(
            library: { self.library },
            isListeningLogEnabled: { self.listeningEnabled },
            listeningEvents: { since in
                self.listeningRequests.append(since)
                return [self.event]
            },
            localPlaylists: { ([], nil) },
            areRecommendationSignalsEnabled: { self.signalsEnabled },
            searches: {
                self.searchReads += 1
                return [self.search]
            },
            recognitions: {
                self.recognitionReads += 1
                return [self.recognition]
            },
            changeToken: { 0 }
        )
    }
}

// MARK: - 设置

@MainActor
struct PersonalizationSettingsTests {
    @Test func offByDefaultAndWritesOnlyItsOwnPreference() {
        let fileStore = JSONFileStore(directory: temporaryDirectory("PersonalizationSettingsTests"))
        var preferences = AppPreferences.default
        preferences.listeningLogEnabled = true
        try? fileStore.save(preferences, forKey: .preferences)

        let settings = PersonalizationSettings(store: fileStore, log: AppLog())
        #expect(!settings.recommendationSignalsEnabled)
        settings.setRecommendationSignalsEnabled(true)
        settings.setRecommendationSignalsEnabled(true)
        #expect(settings.recommendationSignalsEnabled)
        #expect(settings.changeToken == 1)
        let saved = fileStore.load(AppPreferences.self, forKey: .preferences)
        #expect(saved?.recommendationSignalsEnabled == true)
        #expect(saved?.listeningLogEnabled == true)
        #expect(PersonalizationSettings(store: fileStore, log: AppLog()).recommendationSignalsEnabled)

        // 收听日志的开关写偏好时也不覆盖这一项。
        ListeningRecorder(logStore: nil, store: fileStore, log: AppLog()).setEnabled(false)
        let afterRecorder = fileStore.load(AppPreferences.self, forKey: .preferences)
        #expect(afterRecorder?.recommendationSignalsEnabled == true)
        #expect(afterRecorder?.listeningLogEnabled == false)
    }

    @Test func turningOffStopsRecordingButKeepsRecords() {
        let fileStore = JSONFileStore(directory: temporaryDirectory("PersonalizationSettingsTests"))
        let settings = PersonalizationSettings(store: fileStore, log: AppLog())
        let history = SearchHistoryStore(store: fileStore, log: AppLog(), isEnabled: { settings.recommendationSignalsEnabled })
        history.record(query: "a")
        #expect(history.entries.isEmpty)

        settings.setRecommendationSignalsEnabled(true)
        history.record(query: "a")
        settings.setRecommendationSignalsEnabled(false)
        history.record(query: "b")
        #expect(history.entries.map(\.query) == ["a"])
        #expect(settings.changeToken == 2)
    }
}

// MARK: - 信号汇总

@MainActor
struct PreferenceSignalsCollectorTests {
    @Test func respectsListeningLogAndSignalsSwitches() async {
        let stub = StubSources()
        let now = Date(timeIntervalSinceReferenceDate: 800_100_000)
        let collector = PreferenceSignalsCollector(sources: stub.sources, now: { now })

        // 两个开关都关：收听、搜索、识曲一概不读；资料库照常。
        var signals = await collector.collect()
        #expect(signals.listeningEvents.isEmpty)
        #expect(signals.searches.isEmpty)
        #expect(signals.recognitions.isEmpty)
        #expect(signals.library == stub.library)
        #expect(stub.listeningRequests.isEmpty)
        #expect(stub.searchReads == 0)
        #expect(stub.recognitionReads == 0)

        // 只开收听日志：取最近 365 天。
        stub.listeningEnabled = true
        signals = await collector.collect()
        #expect(signals.listeningEvents == [stub.event])
        #expect(stub.listeningRequests == [now.addingTimeInterval(-365 * 24 * 60 * 60)])
        #expect(signals.searches.isEmpty)
        #expect(stub.searchReads == 0)

        // 只开“记录搜索与识曲记录”。
        stub.listeningEnabled = false
        stub.signalsEnabled = true
        signals = await collector.collect()
        #expect(signals.listeningEvents.isEmpty)
        #expect(stub.listeningRequests.count == 1)
        #expect(signals.searches == [stub.search])
        #expect(signals.recognitions == [stub.recognition])
    }

    @Test func savedTracksGiveFavoriteAndPlaylistSignalsSeparately() {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func entry(_ id: String, isrc: String? = nil, addedAt: Date) -> LocalPlaylist.Entry {
            LocalPlaylist.Entry(
                id: UUID(), trackID: id, ref: TrackRef(catalogId: id, isrc: isrc)!,
                title: "歌曲 \(id)", artistName: "艺人", addedAt: addedAt
            )
        }
        let favoritesID = UUID()
        let running = LocalPlaylist(id: UUID(), name: "跑步", createdAt: start, entries: [
            entry("1", addedAt: start + 300), entry("2", addedAt: start + 100),
        ])
        let commute = LocalPlaylist(id: UUID(), name: "通勤", createdAt: start, entries: [
            entry("2", addedAt: start + 200), entry("3", isrc: "USAB12600001", addedAt: start + 20), entry("6", addedAt: start + 5),
        ])
        let favorites = LocalPlaylist(id: favoritesID, name: "我的收藏", createdAt: start, entries: [
            entry("4", isrc: "USAB12600001", addedAt: start + 50), entry("5", addedAt: start + 10), entry("1", addedAt: start + 400),
        ])

        let signals = PreferenceSignalsCollector.savedTracks(from: [running, commute, favorites], favoritesPlaylistID: favoritesID)
        // 收藏在前，再是其余歌单。1 既收藏又在跑步里、3 与收藏里的 4 是同一首（ISRC 相同）：收藏、歌单各一条；
        // 2 在两个非收藏歌单里只算一条 false，取最近的加入时间。
        #expect(signals.map(\.track.catalogId) == ["4", "5", "1", "1", "2", "3", "6"])
        #expect(signals.map(\.isFavorite) == [true, true, true, false, false, false, false])
        #expect(signals.map(\.addedAt) == [start + 50, start + 10, start + 400, start + 300, start + 200, start + 20, start + 5])
        #expect(signals.first?.title == "歌曲 4")

        // 没有收藏目标：全是歌单条目。
        let unflagged = PreferenceSignalsCollector.savedTracks(from: [favorites], favoritesPlaylistID: nil)
        #expect(unflagged.map(\.isFavorite) == [false, false, false])
    }

    @Test func appWiringReadsServicesAndMergesChangeTokens() async throws {
        let root = temporaryDirectory("PreferenceSignalsCollectorTests")
        let fileStore = JSONFileStore(directory: root.appending(path: "Store", directoryHint: .isDirectory))
        let log = AppLog()
        let settings = PersonalizationSettings(store: fileStore, log: log)
        let searches = SearchHistoryStore(store: fileStore, log: log, isEnabled: { settings.recommendationSignalsEnabled })
        let recognitions = RecognitionHistoryStore(store: fileStore, log: log, isEnabled: { settings.recommendationSignalsEnabled })
        let playlists = LocalPlaylistStore(store: fileStore, log: log)
        let listening = ListeningRecorder(
            logStore: ListeningLogStore(directory: root.appending(path: "ListeningLog", directoryHint: .isDirectory)),
            store: fileStore,
            log: log
        )
        let collector = PreferenceSignalsCollector(
            listening: listening,
            personalization: settings,
            searchHistory: searches,
            recognitionHistory: recognitions,
            localPlaylists: playlists,
            library: { [] }
        )

        // 每个来源变化都让合并的 changeToken 变大。
        var token = collector.changeToken
        try playlists.toggleFavorite(song("1"))
        #expect(collector.changeToken > token)
        token = collector.changeToken
        let commute = try playlists.createPlaylist(name: "通勤")
        try playlists.add([song("1"), song("2")], to: commute.id)
        #expect(collector.changeToken > token)
        token = collector.changeToken
        settings.setRecommendationSignalsEnabled(true)
        #expect(collector.changeToken > token)
        token = collector.changeToken
        searches.record(query: "周杰伦")
        #expect(collector.changeToken > token)
        token = collector.changeToken
        recognitions.record(RecognitionHistoryEntry(title: "晴天", artistName: "周杰伦", date: .now))
        #expect(collector.changeToken > token)
        token = collector.changeToken
        listening.setEnabled(true)
        #expect(collector.changeToken > token)

        #if DEBUG_PANEL
        try await listening.appendSampleEvents([
            ListeningEvent(track: song("1").ref, startAt: .now.addingTimeInterval(-3600), observedSeconds: 180, endReason: .completed),
        ])
        #endif
        let signals = await collector.collect()
        // 1 既收藏又在通勤里：收藏、歌单各一条。
        #expect(signals.savedTracks.map(\.track.catalogId) == ["1", "1", "2"])
        #expect(signals.savedTracks.map(\.isFavorite) == [true, false, false])
        #expect(signals.searches.map(\.query) == ["周杰伦"])
        #expect(signals.recognitions.map(\.title) == ["晴天"])
        #if DEBUG_PANEL
        #expect(signals.listeningEvents.count == 1)
        #endif

        // 两个开关都关：记录保留，但不再交出。
        settings.setRecommendationSignalsEnabled(false)
        listening.setEnabled(false)
        let off = await collector.collect()
        #expect(off.searches.isEmpty)
        #expect(off.recognitions.isEmpty)
        #expect(off.listeningEvents.isEmpty)
        #expect(off.savedTracks.count == 3)
        #expect(searches.count == 1)
        #expect(recognitions.count == 1)
    }
}

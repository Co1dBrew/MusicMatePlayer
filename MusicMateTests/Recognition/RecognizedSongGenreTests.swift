import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 识曲结果的流派（ShazamKit `SHMediaItem.genres`）→ `RecognizedSong.genreNames` → 识曲记录 `RecognitionHistoryEntry.genreNames`。
@MainActor
struct RecognizedSongGenreTests {
    @Test func genresFlowIntoTrackAndHistoryEntry() {
        let song = RecognizedSong(title: "夜航", artistName: "示例乐队", catalogID: "c1", genreNames: ["流行", "Rock"])
        #expect(song.genreNames == ["流行", "Rock"])
        #expect(song.track?.genreNames == ["流行", "Rock"])

        let entry = RecognitionHistoryEntry(recognized: song, date: Date(timeIntervalSince1970: 0))
        #expect(entry.genreNames == ["流行", "Rock"])
        #expect(entry.track?.catalogId == "c1")
    }

    @Test func missingGenresStayEmpty() {
        let song = RecognizedSong(title: "夜航", artistName: "示例乐队")
        #expect(song.genreNames.isEmpty)
        #expect(RecognitionHistoryEntry(recognized: song, date: .now).genreNames.isEmpty)
    }

    @Test func historyStoreKeepsGenres() throws {
        let directory = URL.temporaryDirectory
            .appending(path: "RecognizedSongGenreTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        let history = RecognitionHistoryStore(store: JSONFileStore(directory: directory), log: AppLog(), isEnabled: { true })

        history.record(RecognizedSong(title: "夜航", artistName: "示例乐队", isrc: "USRC17607839", genreNames: ["爵士"]))

        let entry = try #require(history.entries.first)
        #expect(entry.genreNames == ["爵士"])
        #expect(entry.track?.isrc == "USRC17607839")
    }

    #if DEBUG_PANEL
    @Test func mockRecognizerTakesGenresFromMockTrack() async throws {
        let mock = MockMusicRepository(latency: .zero)
        let tracks = try await mock.librarySongs(LibraryQuery(limit: 50)).items
        let track = try #require(tracks.first { !$0.genreNames.isEmpty })
        let recognizer = MockMusicRecognizer(delay: .zero) { RecognizedSong(track: track) }

        let song = try #require(try await recognizer.recognize())

        #expect(song.genreNames == track.genreNames)
        #expect(RecognitionHistoryEntry(recognized: song, date: .now).genreNames == track.genreNames)
    }
    #endif
}

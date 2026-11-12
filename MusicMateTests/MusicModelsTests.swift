import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

struct MusicModelsTests {
    /// 各类内容支持的排序（PRD：歌曲四种；专辑、歌单无播放次数；艺人只有名称与加入时间）。
    @Test func sortSupportMatrix() {
        #expect(LibrarySort.supported(for: .songs) == [.title, .dateAdded, .lastPlayed, .playCount])
        #expect(LibrarySort.supported(for: .albums) == [.title, .dateAdded, .lastPlayed])
        #expect(LibrarySort.supported(for: .playlists) == [.title, .dateAdded, .lastPlayed])
        #expect(LibrarySort.supported(for: .artists) == [.title, .dateAdded])
        for kind in LibraryContentKind.allCases {
            for sort in LibrarySort.allCases {
                #expect(sort.isSupported(for: kind) == LibrarySort.supported(for: kind).contains(sort))
            }
        }
        #expect(LibraryContentKind.allCases.filter(\.supportsGenreFilter) == [.songs, .albums, .artists])
    }

    @Test(arguments: LibraryContentKind.allCases, LibrarySort.allCases)
    func unsupportedSortFallsBackToTitle(kind: LibraryContentKind, sort: LibrarySort) {
        let expected = sort.isSupported(for: kind) ? sort : .title
        #expect(LibraryQuery(sort: sort).effectiveSort(for: kind) == expected)
    }

    @Test func queryDefaultsNormalizationAndClamping() {
        let defaults = LibraryQuery()
        #expect(defaults.sort == .title)
        #expect(defaults.ascending)
        #expect(defaults.offset == 0)
        #expect(defaults.limit == LibraryQuery.defaultLimit)
        #expect(defaults.normalizedFilterText == nil)
        #expect(defaults.normalizedGenre == nil)

        let query = LibraryQuery(sort: .playCount, ascending: false, filterText: "  夜航 \n", genre: "   ", offset: -5, limit: 0)
        #expect(query.normalizedFilterText == "夜航")
        #expect(query.normalizedGenre == nil)
        #expect(query.clampedOffset == 0)
        #expect(query.clampedLimit == 1)

        let next = query.page(at: 200)
        #expect(next.offset == 200)
        #expect(next.sort == .playCount && !next.ascending)
        #expect(next.filterText == query.filterText && next.genre == query.genre && next.limit == query.limit)
    }

    @Test func pageAndSearchResultsHelpers() {
        #expect(Page(items: [1, 2], nextOffset: 2).hasMore)
        #expect(!Page(items: [1], nextOffset: nil).hasMore)
        #expect(Page<Int>.empty.items.isEmpty)
        #expect(!Page<Int>.empty.hasMore)
        #expect(SearchResults.empty.isEmpty)
        #expect(SearchResults().songsNextOffset == nil)
    }

    @Test func errorDescriptionsAndLogCodes() {
        let errors: [MusicDataError] = [.notAuthorized, .network, .notFound, .unavailable, .cancelled, .unknown("api.500.x")]
        for error in errors {
            #expect(!(error.errorDescription ?? "").isEmpty)
            #expect(!error.logCode.isEmpty)
        }
        #expect(MusicDataError.cancelled.recoverySuggestion == nil)
        #expect(MusicDataError.network.recoverySuggestion != nil)
        #expect(MusicDataError.network.logCode == "network")
        #expect(MusicDataError.unknown("token.3").logCode == "unknown(token.3)")
        #expect(MusicDataError.unknown("token.3").errorDescription?.contains("token.3") == true)
    }
}

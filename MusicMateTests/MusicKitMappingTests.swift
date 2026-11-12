import Foundation
import MusicKit
import MusicMateCore
import Testing
@testable import MusicMate

/// MusicKit → 领域模型的映射，以及错误归类。Song 用 Apple Music API 的 JSON 解码得到
///（JSON 解码出的 Song 不带播放次数与各类日期，这几项只能在真机上验证）。
struct MusicKitMappingTests {
    private func decodeSong(_ json: String) throws -> Song {
        try JSONDecoder().decode(Song.self, from: Data(json.utf8))
    }

    @Test func catalogSongMapsToTrackItem() throws {
        let song = try decodeSong(#"""
        {"id":"1440857781","type":"songs","attributes":{"name":"Test Song","artistName":"Test Artist","albumName":"Test Album","durationInMillis":201000,"genreNames":["Pop","Music"],"isrc":"usab12600001","releaseDate":"2019-03-01","playParams":{"id":"1440857781","kind":"song"}}}
        """#)
        let item = try #require(TrackItem(song: song, source: .catalog))
        #expect(item.id == "1440857781")
        #expect(item.ref.catalogId == "1440857781")
        #expect(item.ref.libraryId == nil)
        #expect(item.ref.isrc == "USAB12600001")
        #expect(item.title == "Test Song")
        #expect(item.artistName == "Test Artist")
        #expect(item.albumTitle == "Test Album")
        #expect(item.duration == 201)
        #expect(item.genreNames == ["Pop", "Music"])
        #expect(item.playCount == nil)
        #expect(item.lastPlayedDate == nil)
        #expect(item.libraryAddedDate == nil)
        #expect(item.isPlayable)
        #expect(item.source == .catalog)
        #expect(item.artwork == nil)
    }

    @Test func artworkMapsToMusicKitSource() throws {
        let song = try decodeSong(#"""
        {"id":"1440857783","type":"songs","attributes":{"name":"Art","artistName":"A","genreNames":["Pop"],"artwork":{"width":3000,"height":3000,"url":"https://is1-ssl.mzstatic.com/image/thumb/x/{w}x{h}bb.jpg"}}}
        """#)
        let item = try #require(TrackItem(song: song, source: .catalog))
        guard case .musicKit(let artwork)? = item.artwork else {
            Issue.record("应映射为 MusicKit 封面")
            return
        }
        #expect(artwork.maximumWidth == 3000)
    }

    @Test func librarySongMapsToTrackItem() throws {
        let song = try decodeSong(#"""
        {"id":"i.AbC123","type":"library-songs","attributes":{"name":"Lib","artistName":"A","genreNames":["Pop"],"durationInMillis":180500,"isrc":"US-AB1-26-00001","playParams":{"id":"i.AbC123","kind":"song","isLibrary":true}}}
        """#)
        let item = try #require(TrackItem(song: song, source: .library))
        #expect(item.id == "i.AbC123")
        #expect(item.ref.libraryId == "i.AbC123")
        #expect(item.ref.catalogId == nil)
        #expect(item.ref.isrc == "USAB12600001")
        #expect(item.source == .library)
        #expect(item.isPlayable)
        #expect(item.albumTitle == nil)
        #expect(item.duration == 180.5)
    }

    @Test func songWithoutPlayParametersIsNotPlayable() throws {
        let song = try decodeSong(#"""
        {"id":"1440857782","type":"songs","attributes":{"name":"No Play","artistName":"A","genreNames":[]}}
        """#)
        let item = try #require(TrackItem(song: song, source: .catalog))
        #expect(!item.isPlayable)
        #expect(item.ref.isrc == nil)
        #expect(item.duration == nil)
        #expect(item.genreNames.isEmpty)
    }

    @Test func invalidISRCIsTreatedAsMissing() throws {
        let song = try decodeSong(#"""
        {"id":"1440857784","type":"songs","attributes":{"name":"Bad","artistName":"A","genreNames":[],"isrc":"not-an-isrc"}}
        """#)
        let item = try #require(TrackItem(song: song, source: .catalog))
        #expect(item.ref.catalogId == "1440857784")
        #expect(item.ref.isrc == nil)
    }

    @Test func mapErrorClassifiesErrors() {
        let cases: [(any Error, MusicDataError)] = [
            (CancellationError(), .cancelled),
            (URLError(.cancelled), .cancelled),
            (URLError(.notConnectedToInternet), .network),
            (URLError(.timedOut), .network),
            (MusicDataError.notFound, .notFound),
            (MusicTokenRequestError.permissionDenied, .notAuthorized),
            (MusicTokenRequestError.userNotSignedIn, .notAuthorized),
            (MusicTokenRequestError.developerTokenRequestFailed, .unavailable),
            (MusicSubscription.Error.permissionDenied, .notAuthorized),
            (MusicLibrary.Error.permissionDenied, .notAuthorized),
            (NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost), .network),
            (NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled), .cancelled),
            (NSError(domain: "Other", code: 7, userInfo: [NSLocalizedDescriptionKey: "歌名"]), .unknown("Other#7")),
        ]
        for (error, expected) in cases {
            #expect(MusicKitRepository.mapError(error) == expected, "\(type(of: error))")
        }
    }
}

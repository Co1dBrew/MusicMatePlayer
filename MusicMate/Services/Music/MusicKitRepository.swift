import Foundation
import MusicKit
import MusicMateCore

/// 播放引擎用：把领域模型换回 MusicKit 的 `Song`（`ApplicationMusicPlayer` 的队列需要 MusicKit 对象）。
@MainActor
protocol MusicKitItemResolving: AnyObject {
    /// 按输入顺序返回能解析到的 `Song`，解析不到的条目跳过。
    /// 输入为空返回空数组；输入非空却一首都解析不到时抛 `MusicDataError.notFound`。
    func songs(for items: [TrackItem]) async throws -> [Song]
    /// 把电台换回 MusicKit 的 `Station`（播放电台用）。找不到时抛 `MusicDataError.notFound`。
    func station(for item: StationItem) async throws -> Station
}

/// `MusicRepository` 的 MusicKit 实现。
///
/// - 请求在后台执行（见 `MusicKitFetch`），MusicKit 对象在后台转换为领域模型，主线程只做缓存与日志；
/// - 未授权时所有方法直接抛 `.notAuthorized`，不发请求；
/// - 取到的歌曲按 `TrackItem.id` 缓存对应的 `Song`（有上限，满了淘汰最早的四分之一），
///   供 `songs(for:)` 与 `resolveTracks(_:)` 优先命中。
@MainActor
final class MusicKitRepository: MusicRepository, MusicKitItemResolving {
    /// 曲库搜索每页上限（Apple Music API 限制）。
    static let catalogSearchMaxLimit = 25
    static let librarySearchMaxLimit = 100
    static let recentlyPlayedMaxLimit = 30
    static let songCacheCapacity = 3000
    static let stationCacheCapacity = 200

    private let log: AppLog
    private var songCache: [String: SongEntry] = [:]
    /// 缓存键的插入顺序，用于淘汰。
    private var cacheOrder: [String] = []
    /// 取推荐、艺人 / 歌曲电台时拿到的 `Station`（电台 ID → 对象），播放时优先用它：
    /// 个人电台等未必能按 ID 向曲库取回（待真机验证）。满了整个清空。
    private var stationCache: [String: Station] = [:]

    init(log: AppLog) {
        self.log = log
    }

    // MARK: - MusicRepository

    func searchCatalog(term: String, offset: Int, limit: Int) async throws -> SearchResults {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return .empty }
        try precheck("searchCatalog")
        let offset = max(0, offset)
        let limit = min(max(1, limit), Self.catalogSearchMaxLimit)
        let fetched = try await perform("searchCatalog") {
            try await MusicKitFetch.catalogSearch(term: term, offset: offset, limit: limit)
        }
        cache(fetched.entries)
        return fetched.value
    }

    func searchLibrary(term: String, limit: Int) async throws -> SearchResults {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return .empty }
        try precheck("searchLibrary")
        let limit = min(max(1, limit), Self.librarySearchMaxLimit)
        let fetched = try await perform("searchLibrary") {
            try await MusicKitFetch.librarySearch(term: term, limit: limit)
        }
        cache(fetched.entries)
        return fetched.value
    }

    func librarySongs(_ query: LibraryQuery) async throws -> Page<TrackItem> {
        try precheck("librarySongs")
        let fetched = try await perform("librarySongs") {
            try await MusicKitFetch.librarySongs(query)
        }
        cache(fetched.entries)
        return fetched.value
    }

    func libraryAlbums(_ query: LibraryQuery) async throws -> Page<AlbumItem> {
        try precheck("libraryAlbums")
        return try await perform("libraryAlbums") {
            try await MusicKitFetch.libraryAlbums(query)
        }
    }

    func libraryArtists(_ query: LibraryQuery) async throws -> Page<ArtistItem> {
        try precheck("libraryArtists")
        return try await perform("libraryArtists") {
            try await MusicKitFetch.libraryArtists(query)
        }
    }

    func libraryPlaylists(_ query: LibraryQuery) async throws -> Page<PlaylistItem> {
        try precheck("libraryPlaylists")
        return try await perform("libraryPlaylists") {
            try await MusicKitFetch.libraryPlaylists(query)
        }
    }

    func albumTracks(_ album: AlbumItem) async throws -> [TrackItem] {
        try precheck("albumTracks")
        let id = album.id
        let source = album.source
        let fetched = try await perform("albumTracks") {
            try await MusicKitFetch.albumTracks(id: id, source: source)
        }
        cache(fetched.entries)
        return fetched.value
    }

    func playlistTracks(_ playlist: PlaylistItem) async throws -> [TrackItem] {
        try precheck("playlistTracks")
        let id = playlist.id
        let source = playlist.source
        let fetched = try await perform("playlistTracks") {
            try await MusicKitFetch.playlistTracks(id: id, source: source)
        }
        cache(fetched.entries)
        return fetched.value
    }

    func artistDetail(_ artist: ArtistItem) async throws -> ArtistDetail {
        try precheck("artistDetail")
        let id = artist.id
        let source = artist.source
        let fetched = try await perform("artistDetail") {
            try await MusicKitFetch.artistDetail(id: id, source: source)
        }
        cache(fetched.entries)
        return fetched.value
    }

    func recentlyPlayed(limit: Int) async throws -> [TrackItem] {
        try precheck("recentlyPlayed")
        let limit = min(max(1, limit), Self.recentlyPlayedMaxLimit)
        let fetched = try await perform("recentlyPlayed") {
            try await MusicKitFetch.recentlyPlayed(limit: limit)
        }
        cache(fetched.entries)
        return fetched.value
    }

    func resolveTracks(_ refs: [TrackRef]) async throws -> [TrackItem?] {
        guard !refs.isEmpty else { return [] }
        try precheck("resolveTracks")
        var results = [TrackItem?](repeating: nil, count: refs.count)
        var pending: [Int] = []
        for (index, ref) in refs.enumerated() {
            if let entry = cachedEntry(for: ref) {
                results[index] = entry.item
            } else {
                pending.append(index)
            }
        }
        guard !pending.isEmpty else { return results }

        let keys = pending.map { ResolveKey(ref: refs[$0]) }
        let resolved = try await perform("resolveTracks") {
            try await MusicKitFetch.resolve(keys)
        }
        for (position, index) in pending.enumerated() {
            guard let entry = resolved[position] else { continue }
            results[index] = entry.item
            cache(entry, forKey: entry.item.id)
        }
        let missing = results.count(where: { $0 == nil })
        if missing > 0 {
            log.info(.music, "resolveTracks: \(missing)/\(refs.count) unresolved")
        }
        return results
    }

    // MARK: 推荐与电台

    func personalRecommendations() async throws -> [RecommendationShelf] {
        try precheck("personalRecommendations")
        let fetched = try await perform("personalRecommendations") {
            try await MusicKitFetch.personalRecommendations()
        }
        cache(fetched.stations)
        log.info(.music, "personalRecommendations: \(fetched.value.count) shelves")
        return fetched.value
    }

    func similarArtists(_ artist: ArtistItem) async throws -> [ArtistItem] {
        try precheck("similarArtists")
        let id = artist.id
        let source = artist.source
        return try await perform("similarArtists") {
            try await MusicKitFetch.similarArtists(id: id, source: source)
        }
    }

    func artistStation(_ artist: ArtistItem) async throws -> StationItem? {
        try precheck("artistStation")
        let id = artist.id
        let source = artist.source
        let station = try await perform("artistStation") {
            try await MusicKitFetch.artistStation(id: id, source: source)
        }
        return station.map(remember)
    }

    func trackStation(_ track: TrackItem) async throws -> StationItem? {
        try precheck("trackStation")
        let id = track.id
        let ref = track.ref
        let source = track.source
        let station = try await perform("trackStation") {
            try await MusicKitFetch.trackStation(id: id, ref: ref, source: source)
        }
        return station.map(remember)
    }

    // MARK: 曲库取歌（每日推荐用）

    func catalogTopSongs(forArtistNamed name: String, limit: Int) async throws -> [TrackItem] {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return [] }
        try precheck("catalogTopSongs")
        let limit = CatalogSongFetch.clampedLimit(limit)
        let fetched = try await perform("catalogTopSongs") {
            try await MusicKitFetch.catalogTopSongs(artistNamed: name, limit: limit)
        }
        cache(fetched.entries)
        return fetched.value
    }

    func catalogChartSongs(limit: Int) async throws -> [TrackItem] {
        try precheck("catalogChartSongs")
        let limit = CatalogSongFetch.clampedLimit(limit)
        let fetched = try await perform("catalogChartSongs") {
            try await MusicKitFetch.catalogChartSongs(limit: limit)
        }
        cache(fetched.entries)
        return fetched.value
    }

    func catalogSongs(matching term: String, limit: Int) async throws -> [TrackItem] {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        try precheck("catalogSongs")
        let limit = CatalogSongFetch.clampedLimit(limit)
        let fetched = try await perform("catalogSongs") {
            try await MusicKitFetch.catalogSongs(matching: term, limit: limit)
        }
        cache(fetched.entries)
        return fetched.value
    }

    func songs(in item: RecommendedItem, limit: Int) async throws -> [TrackItem] {
        let limit = CatalogSongFetch.clampedLimit(limit)
        let fetched: Fetched<[TrackItem]>
        switch item {
        case .album(let album):
            let id = album.id
            let source = album.source
            try precheck("songsInRecommendation")
            fetched = try await perform("songsInRecommendation") {
                try await MusicKitFetch.albumTracks(id: id, source: source, limit: limit)
            }
        case .playlist(let playlist):
            let id = playlist.id
            let source = playlist.source
            try precheck("songsInRecommendation")
            fetched = try await perform("songsInRecommendation") {
                try await MusicKitFetch.playlistTracks(id: id, source: source, limit: limit)
            }
        case .station:
            return []
        }
        cache(fetched.entries)
        return fetched.value.uniquedByID()
    }

    // MARK: 曲目 → 专辑 / 艺人（正在播放页点歌名、艺人名）

    func album(containing track: TrackItem) async throws -> AlbumItem? {
        guard !track.isPlaybackPlaceholder else { return nil }
        try precheck("albumOfTrack")
        let cached = songCache[track.id]?.song
        let id = track.id, ref = track.ref, source = track.source
        let albumTitle = track.albumTitle, artistName = track.artistName
        let album = try await perform("albumOfTrack") {
            try await MusicKitFetch.album(
                containing: cached, id: id, ref: ref, source: source, albumTitle: albumTitle, artistName: artistName
            )
        }
        if album == nil { log.info(.music, "albumOfTrack: not found") }
        return album
    }

    func artists(of track: TrackItem) async throws -> [ArtistItem] {
        guard !track.isPlaybackPlaceholder else { return [] }
        try precheck("artistsOfTrack")
        let cached = songCache[track.id]?.song
        let id = track.id, ref = track.ref, source = track.source, artistName = track.artistName
        let artists = try await perform("artistsOfTrack") {
            try await MusicKitFetch.artists(of: cached, id: id, ref: ref, source: source, artistName: artistName)
        }
        if artists.isEmpty { log.info(.music, "artistsOfTrack: not found") }
        return artists
    }

    // MARK: - MusicKitItemResolving

    func station(for item: StationItem) async throws -> Station {
        try precheck("station")
        if let cached = stationCache[item.id] { return cached }
        let id = item.id
        let station = try await perform("station") {
            try await MusicKitFetch.catalogStation(id: id)
        }
        cache([station])
        return station
    }

    func songs(for items: [TrackItem]) async throws -> [Song] {
        guard !items.isEmpty else { return [] }
        try precheck("songs")
        var songs = [Song?](repeating: nil, count: items.count)
        var pending: [Int] = []
        for (index, item) in items.enumerated() {
            if let entry = songCache[item.id] {
                songs[index] = entry.song
            } else {
                pending.append(index)
            }
        }
        if !pending.isEmpty {
            let keys = pending.map { ResolveKey(ref: items[$0].ref) }
            let resolved = try await perform("songs") {
                try await MusicKitFetch.resolve(keys)
            }
            for (position, index) in pending.enumerated() {
                guard let entry = resolved[position] else { continue }
                songs[index] = entry.song
                // 以调用方条目的 ID 缓存，保证缓存键与条目 ID 一致。
                cache(SongEntry(item: items[index], song: entry.song), forKey: items[index].id)
            }
        }
        let found = songs.compactMap(\.self)
        guard !found.isEmpty else {
            log.error(.music, "songs failed: notFound (\(items.count) requested)")
            throw MusicDataError.notFound
        }
        if found.count < items.count {
            log.info(.music, "songs: \(items.count - found.count)/\(items.count) unresolved")
        }
        return found
    }

    // MARK: - 资料库写入用

    /// 资料库写入（`LiveLibraryWriteClient`）用：按引用解析 MusicKit `Song`，结果与输入一一对应，解析不到为 nil。
    /// 解析顺序同 `resolveTracks`（libraryId → catalogId → isrc）；只抛 `MusicDataError`。
    func resolveSongs(_ refs: [TrackRef]) async throws -> [Song?] {
        guard !refs.isEmpty else { return [] }
        try precheck("resolveSongs")
        let keys = refs.map { ResolveKey(ref: $0) }
        let resolved = try await perform("resolveSongs") {
            try await MusicKitFetch.resolve(keys)
        }
        return resolved.map { $0?.song }
    }

    // MARK: - 错误映射

    /// 把 MusicKit / 系统错误归类为 `MusicDataError`。
    nonisolated static func mapError(_ error: any Error) -> MusicDataError {
        if let error = error as? MusicDataError { return error }
        if error is CancellationError { return .cancelled }
        if let error = error as? URLError {
            return error.code == .cancelled ? .cancelled : .network
        }
        if let error = error as? MusicTokenRequestError {
            switch error {
            case .permissionDenied, .userTokenRevoked, .userNotSignedIn, .privacyAcknowledgementRequired:
                return .notAuthorized
            case .developerTokenRequestFailed, .userTokenRequestFailed:
                return .unavailable
            case .unknown:
                return .unknown("token.\(error.rawValue)")
            @unknown default:
                return .unknown("token.\(error.rawValue)")
            }
        }
        if let error = error as? MusicDataRequest.Error {
            switch error.status {
            case 401, 403: return .notAuthorized
            case 404: return .notFound
            case 408: return .network
            case 429, 500...599: return .unavailable
            default: return .unknown("api.\(error.status).\(error.code)")
            }
        }
        if let error = error as? MusicLibrary.Error {
            return error == .permissionDenied ? .notAuthorized : .unknown("library.\(error.rawValue)")
        }
        if let error = error as? MusicSubscription.Error {
            switch error {
            case .permissionDenied, .privacyAcknowledgementRequired: return .notAuthorized
            default: return .unknown("subscription.\(error.rawValue)")
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return nsError.code == NSURLErrorCancelled ? .cancelled : .network
        }
        return .unknown("\(nsError.domain)#\(nsError.code)")
    }

    // MARK: - 内部

    /// 请求前检查：未取消、已授权。失败时记日志并抛 `MusicDataError`。
    private func precheck(_ operation: String) throws {
        do {
            try Task.checkCancellation()
            guard MusicAuthorization.currentStatus == .authorized else {
                throw MusicDataError.notAuthorized
            }
        } catch {
            throw report(error, operation: operation)
        }
    }

    /// 执行后台请求并统一转换错误；请求返回时调用方已取消则抛 `.cancelled`，不交付结果。
    private func perform<T: Sendable>(
        _ operation: String,
        _ body: @Sendable () async throws -> T
    ) async throws -> T {
        do {
            let value = try await body()
            try Task.checkCancellation()
            return value
        } catch {
            throw report(error, operation: operation)
        }
    }

    /// 记录错误码（不含内容）并返回归类后的错误。
    private func report(_ error: any Error, operation: String) -> MusicDataError {
        let mapped = Self.mapError(error)
        if mapped == .cancelled {
            log.debug(.music, "\(operation) cancelled")
        } else {
            log.error(.music, "\(operation) failed: \(mapped.logCode)")
        }
        return mapped
    }

    private func cachedEntry(for ref: TrackRef) -> SongEntry? {
        if let id = ref.libraryId, let entry = songCache[id] { return entry }
        if let id = ref.catalogId, let entry = songCache[id] { return entry }
        return nil
    }

    private func cache(_ entries: [SongEntry]) {
        for entry in entries {
            cache(entry, forKey: entry.item.id)
        }
    }

    private func cache(_ stations: [Station]) {
        for station in stations {
            if stationCache.count >= Self.stationCacheCapacity, stationCache[station.id.rawValue] == nil {
                stationCache.removeAll()
            }
            stationCache[station.id.rawValue] = station
        }
    }

    /// 缓存电台并转换为领域模型。
    private func remember(_ station: Station) -> StationItem {
        cache([station])
        return StationItem(station: station)
    }

    private func cache(_ entry: SongEntry, forKey key: String) {
        if songCache.updateValue(entry, forKey: key) == nil {
            cacheOrder.append(key)
        }
        guard songCache.count > Self.songCacheCapacity else { return }
        let evictCount = min(cacheOrder.count, max(1, Self.songCacheCapacity / 4))
        for evicted in cacheOrder.prefix(evictCount) {
            songCache[evicted] = nil
        }
        cacheOrder.removeFirst(evictCount)
    }
}

// MARK: - MusicKit → 领域模型

nonisolated extension TrackItem {
    /// 由 MusicKit `Song` 生成。资料库歌曲的 ref 为 libraryId + isrc，曲库歌曲为 catalogId + isrc
    /// （isrc 经 `TrackRef` 规范化，不合法视为缺失）；可空字段原样保留。ID 与 ISRC 都无效时返回 nil。
    init?(song: Song, source: ItemSource) {
        let rawID = song.id.rawValue
        let ref: TrackRef? = switch source {
        case .library: TrackRef(libraryId: rawID, isrc: song.isrc)
        case .catalog: TrackRef(catalogId: rawID, isrc: song.isrc)
        }
        guard let ref else { return nil }
        self.init(
            id: rawID,
            ref: ref,
            title: song.title,
            artistName: song.artistName,
            albumTitle: song.albumTitle,
            duration: song.duration,
            artwork: song.artwork.map(ArtworkSource.musicKit),
            genreNames: song.genreNames,
            playCount: song.playCount,
            lastPlayedDate: song.lastPlayedDate,
            libraryAddedDate: song.libraryAddedDate,
            releaseDate: song.releaseDate,
            isPlayable: song.playParameters != nil,
            source: source
        )
    }
}

nonisolated extension AlbumItem {
    init(album: Album, source: ItemSource) {
        self.init(
            id: album.id.rawValue,
            title: album.title,
            artistName: album.artistName,
            artwork: album.artwork.map(ArtworkSource.musicKit),
            source: source,
            trackCount: album.trackCount,
            genreNames: album.genreNames,
            releaseDate: album.releaseDate,
            libraryAddedDate: album.libraryAddedDate,
            lastPlayedDate: album.lastPlayedDate,
            isPlayable: album.playParameters != nil
        )
    }
}

nonisolated extension ArtistItem {
    init(artist: Artist, source: ItemSource) {
        self.init(
            id: artist.id.rawValue,
            name: artist.name,
            artwork: artist.artwork.map(ArtworkSource.musicKit),
            source: source,
            genreNames: artist.genreNames ?? [],
            libraryAddedDate: artist.libraryAddedDate
        )
    }
}

nonisolated extension PlaylistItem {
    init(playlist: Playlist, source: ItemSource) {
        self.init(
            id: playlist.id.rawValue,
            name: playlist.name,
            curatorName: playlist.curatorName,
            shortDescription: playlist.shortDescription,
            artwork: playlist.artwork.map(ArtworkSource.musicKit),
            source: source,
            lastPlayedDate: playlist.lastPlayedDate,
            libraryAddedDate: playlist.libraryAddedDate,
            lastModifiedDate: playlist.lastModifiedDate,
            isPlayable: playlist.playParameters != nil
        )
    }
}

nonisolated extension StationItem {
    init(station: Station) {
        self.init(
            id: station.id.rawValue,
            name: station.name,
            artwork: station.artwork.map(ArtworkSource.musicKit),
            isLive: station.isLive,
            providerName: station.stationProviderName,
            isPlayable: station.playParameters != nil
        )
    }
}

nonisolated extension RecommendationShelf {
    /// 由 MusicKit 推荐生成（条目都按曲库来源；未知的条目类型跳过）。没有经过 `displayable(_:)` 整理。
    init(recommendation: MusicPersonalRecommendation) {
        let items: [RecommendedItem] = recommendation.items.compactMap { item in
            switch item {
            case .album(let album): .album(AlbumItem(album: album, source: .catalog))
            case .playlist(let playlist): .playlist(PlaylistItem(playlist: playlist, source: .catalog))
            case .station(let station): .station(StationItem(station: station))
            @unknown default: nil
            }
        }
        self.init(
            id: recommendation.id.rawValue,
            title: recommendation.title,
            reason: recommendation.reason,
            nextRefreshDate: recommendation.nextRefreshDate,
            items: items
        )
    }
}

// MARK: - 后台请求

/// 取到的歌曲与它的 MusicKit 对象，写入缓存用。
private nonisolated struct SongEntry: Sendable {
    let item: TrackItem
    let song: Song
}

/// 后台请求的结果：领域值，加上顺带取到的歌曲、电台（写入缓存）。
private nonisolated struct Fetched<Value: Sendable>: Sendable {
    var value: Value
    var entries: [SongEntry] = []
    var stations: [Station] = []
}

/// 一个待解析条目的候选 ID（isrc 已规范化）。
private nonisolated struct ResolveKey: Sendable {
    let libraryId: String?
    let catalogId: String?
    let isrc: String?

    init(ref: TrackRef) {
        libraryId = ref.libraryId
        catalogId = ref.catalogId
        isrc = ref.isrc
    }
}

/// 实际的 MusicKit 请求。入口都是 `@concurrent`：在后台创建请求、等待、把结果转换为 Sendable 的领域值
/// 和 `Song` 再交回主线程（MusicKit 的请求 / 响应类型多数不是 Sendable，不跨隔离域传递）。
private nonisolated enum MusicKitFetch {
    /// 跟随 `nextBatch` 取关联集合（专辑曲目、歌单曲目、艺人专辑）的上限。
    static let maxCollectionItems = 5000
    static let artistTopSongLimit = 20
    static let artistAlbumLimit = 200
    static let libraryIDChunkSize = 200
    static let catalogIDChunkSize = 100
    static let isrcChunkSize = 25

    // MARK: 搜索

    @concurrent
    static func catalogSearch(term: String, offset: Int, limit: Int, songsOnly: Bool = false) async throws -> Fetched<SearchResults> {
        let types: [any MusicCatalogSearchable.Type] = offset > 0 || songsOnly
            ? [Song.self]
            : [Song.self, Album.self, Artist.self, Playlist.self]
        var request = MusicCatalogSearchRequest(term: term, types: types)
        request.limit = limit
        request.offset = offset
        let response = try await request.response()
        let songs = entries(from: response.songs, source: .catalog)
        let hasMoreSongs = response.songs.hasNextBatch && !response.songs.isEmpty
        let results = SearchResults(
            songs: songs.map(\.item),
            albums: response.albums.map { AlbumItem(album: $0, source: .catalog) },
            artists: response.artists.map { ArtistItem(artist: $0, source: .catalog) },
            playlists: response.playlists.map { PlaylistItem(playlist: $0, source: .catalog) },
            songsNextOffset: hasMoreSongs ? offset + response.songs.count : nil
        )
        return Fetched(value: results, entries: songs)
    }

    @concurrent
    static func librarySearch(term: String, limit: Int) async throws -> Fetched<SearchResults> {
        var request = MusicLibrarySearchRequest(term: term, types: [Song.self, Album.self, Artist.self, Playlist.self])
        request.limit = limit
        let response = try await request.response()
        let songs = entries(from: response.songs, source: .library)
        let results = SearchResults(
            songs: songs.map(\.item),
            albums: response.albums.map { AlbumItem(album: $0, source: .library) },
            artists: response.artists.map { ArtistItem(artist: $0, source: .library) },
            playlists: response.playlists.map { PlaylistItem(playlist: $0, source: .library) },
            songsNextOffset: nil
        )
        return Fetched(value: results, entries: songs)
    }

    // MARK: 资料库分页

    @concurrent
    static func librarySongs(_ query: LibraryQuery) async throws -> Fetched<Page<TrackItem>> {
        var request = MusicLibraryRequest<Song>()
        request.offset = query.clampedOffset
        request.limit = query.clampedLimit
        if let text = query.normalizedFilterText {
            request.filter(text: text)
        }
        if let name = query.normalizedGenre {
            guard let genre = try await libraryGenre(named: name) else { return Fetched(value: .empty) }
            request.filter(matching: \.genres, contains: genre)
        }
        switch query.effectiveSort(for: .songs) {
        case .title: request.sort(by: \.title, ascending: query.ascending)
        case .dateAdded: request.sort(by: \.libraryAddedDate, ascending: query.ascending)
        case .lastPlayed: request.sort(by: \.lastPlayedDate, ascending: query.ascending)
        case .playCount: request.sort(by: \.playCount, ascending: query.ascending)
        }
        let response = try await request.response()
        let songs = entries(from: response.items, source: .library)
        let page = Page(items: songs.map(\.item), nextOffset: nextOffset(for: query, received: response.items.count))
        return Fetched(value: page, entries: songs)
    }

    @concurrent
    static func libraryAlbums(_ query: LibraryQuery) async throws -> Page<AlbumItem> {
        var request = MusicLibraryRequest<Album>()
        request.offset = query.clampedOffset
        request.limit = query.clampedLimit
        if let text = query.normalizedFilterText {
            request.filter(text: text)
        }
        if let name = query.normalizedGenre {
            guard let genre = try await libraryGenre(named: name) else { return .empty }
            request.filter(matching: \.genres, contains: genre)
        }
        switch query.effectiveSort(for: .albums) {
        case .title, .playCount: request.sort(by: \.title, ascending: query.ascending)
        case .dateAdded: request.sort(by: \.libraryAddedDate, ascending: query.ascending)
        case .lastPlayed: request.sort(by: \.lastPlayedDate, ascending: query.ascending)
        }
        let response = try await request.response()
        return Page(
            items: response.items.map { AlbumItem(album: $0, source: .library) },
            nextOffset: nextOffset(for: query, received: response.items.count)
        )
    }

    @concurrent
    static func libraryArtists(_ query: LibraryQuery) async throws -> Page<ArtistItem> {
        var request = MusicLibraryRequest<Artist>()
        request.offset = query.clampedOffset
        request.limit = query.clampedLimit
        if let text = query.normalizedFilterText {
            request.filter(text: text)
        }
        if let name = query.normalizedGenre {
            guard let genre = try await libraryGenre(named: name) else { return .empty }
            request.filter(matching: \.genres, contains: genre)
        }
        switch query.effectiveSort(for: .artists) {
        case .dateAdded: request.sort(by: \.libraryAddedDate, ascending: query.ascending)
        case .title, .lastPlayed, .playCount: request.sort(by: \.name, ascending: query.ascending)
        }
        let response = try await request.response()
        return Page(
            items: response.items.map { ArtistItem(artist: $0, source: .library) },
            nextOffset: nextOffset(for: query, received: response.items.count)
        )
    }

    @concurrent
    static func libraryPlaylists(_ query: LibraryQuery) async throws -> Page<PlaylistItem> {
        var request = MusicLibraryRequest<Playlist>()
        request.offset = query.clampedOffset
        request.limit = query.clampedLimit
        if let text = query.normalizedFilterText {
            request.filter(text: text)
        }
        // 歌单没有流派，忽略 query.genre。
        switch query.effectiveSort(for: .playlists) {
        case .title, .playCount: request.sort(by: \.name, ascending: query.ascending)
        case .dateAdded: request.sort(by: \.libraryAddedDate, ascending: query.ascending)
        case .lastPlayed: request.sort(by: \.lastPlayedDate, ascending: query.ascending)
        }
        let response = try await request.response()
        return Page(
            items: response.items.map { PlaylistItem(playlist: $0, source: .library) },
            nextOffset: nextOffset(for: query, received: response.items.count)
        )
    }

    // MARK: 详情

    @concurrent
    static func albumTracks(id: String, source: ItemSource, limit: Int = MusicKitFetch.maxCollectionItems) async throws -> Fetched<[TrackItem]> {
        let itemID = MusicItemID(id)
        let album: Album?
        switch source {
        case .catalog:
            let request = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: itemID)
            album = try await request.response().items.first
        case .library:
            var request = MusicLibraryRequest<Album>()
            request.filter(matching: \.id, equalTo: itemID)
            request.limit = 1
            album = try await request.response().items.first
        }
        guard let album else { throw MusicDataError.notFound }
        let detailed = try await album.with([.tracks], preferredSource: propertySource(for: source))
        let tracks = try await collect(detailed.tracks, limit: limit)
        let songs = entries(from: tracks.compactMap(song(of:)), source: source)
        return Fetched(value: songs.map(\.item), entries: songs)
    }

    @concurrent
    static func playlistTracks(id: String, source: ItemSource, limit: Int = MusicKitFetch.maxCollectionItems) async throws -> Fetched<[TrackItem]> {
        let itemID = MusicItemID(id)
        let playlist: Playlist?
        switch source {
        case .catalog:
            let request = MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: itemID)
            playlist = try await request.response().items.first
        case .library:
            var request = MusicLibraryRequest<Playlist>()
            request.filter(matching: \.id, equalTo: itemID)
            request.limit = 1
            playlist = try await request.response().items.first
        }
        guard let playlist else { throw MusicDataError.notFound }
        let detailed = try await playlist.with([.tracks], preferredSource: propertySource(for: source))
        let tracks = try await collect(detailed.tracks, limit: limit)
        let songs = entries(from: tracks.compactMap(song(of:)), source: source)
        return Fetched(value: songs.map(\.item), entries: songs)
    }

    @concurrent
    static func artistDetail(id: String, source: ItemSource) async throws -> Fetched<ArtistDetail> {
        let itemID = MusicItemID(id)
        switch source {
        case .catalog:
            let request = MusicCatalogResourceRequest<Artist>(matching: \.id, equalTo: itemID)
            guard let artist = try await request.response().items.first else { throw MusicDataError.notFound }
            let detailed = try await artist.with([.topSongs, .albums])
            let topSongs = try await collect(detailed.topSongs, limit: artistTopSongLimit)
            let albums = try await collect(detailed.albums, limit: artistAlbumLimit)
            let songs = entries(from: topSongs, source: .catalog)
            let detail = ArtistDetail(
                topSongs: songs.map(\.item),
                albums: albums.map { AlbumItem(album: $0, source: .catalog) }
            )
            return Fetched(value: detail, entries: songs)
        case .library:
            var artistRequest = MusicLibraryRequest<Artist>()
            artistRequest.filter(matching: \.id, equalTo: itemID)
            artistRequest.limit = 1
            guard let artist = try await artistRequest.response().items.first else { throw MusicDataError.notFound }
            // 资料库艺人没有 topSongs：取该艺人播放次数最多的歌曲代替。
            var songsRequest = MusicLibraryRequest<Song>()
            songsRequest.filter(matching: \.artists, contains: artist)
            songsRequest.sort(by: \.playCount, ascending: false)
            songsRequest.limit = artistTopSongLimit
            var albumsRequest = MusicLibraryRequest<Album>()
            albumsRequest.filter(matching: \.artists, contains: artist)
            albumsRequest.sort(by: \.releaseDate, ascending: false)
            albumsRequest.limit = artistAlbumLimit
            let songs = entries(from: try await songsRequest.response().items, source: .library)
            let albums = try await albumsRequest.response().items
            let detail = ArtistDetail(
                topSongs: songs.map(\.item),
                albums: albums.map { AlbumItem(album: $0, source: .library) }
            )
            return Fetched(value: detail, entries: songs)
        }
    }

    @concurrent
    static func recentlyPlayed(limit: Int) async throws -> Fetched<[TrackItem]> {
        var request = MusicRecentlyPlayedRequest<Song>()
        request.limit = limit
        let response = try await request.response()
        // 最近播放可能混有资料库歌曲（ID 以 "i." 开头）与曲库歌曲。
        let songs: [SongEntry] = response.items.compactMap { song in
            let source: ItemSource = song.id.rawValue.hasPrefix("i.") ? .library : .catalog
            return TrackItem(song: song, source: source).map { SongEntry(item: $0, song: song) }
        }
        return Fetched(value: songs.map(\.item), entries: songs)
    }

    // MARK: 推荐与电台

    static let similarArtistLimit = 30

    /// 只取第一批货架（不跟随 nextBatch）；每个货架的条目也只取响应里带的那些。
    @concurrent
    static func personalRecommendations() async throws -> Fetched<[RecommendationShelf]> {
        let response = try await MusicPersonalRecommendationsRequest().response()
        let recommendations = Array(response.recommendations)
        let shelves = recommendations.map(RecommendationShelf.init(recommendation:))
        let stations = recommendations.flatMap { recommendation in
            recommendation.items.compactMap { item -> Station? in
                if case .station(let station) = item { return station }
                return nil
            }
        }
        return Fetched(value: RecommendationShelf.displayable(shelves), stations: stations)
    }

    @concurrent
    static func similarArtists(id: String, source: ItemSource) async throws -> [ArtistItem] {
        guard let artist = try await artist(id: id, source: source, loading: .similarArtists) else { return [] }
        let similar = try await collect(artist.similarArtists, limit: similarArtistLimit)
        return similar.map { ArtistItem(artist: $0, source: .catalog) }
    }

    @concurrent
    static func artistStation(id: String, source: ItemSource) async throws -> Station? {
        try await artist(id: id, source: source, loading: .station)?.station
    }

    @concurrent
    static func trackStation(id: String, ref: TrackRef, source: ItemSource) async throws -> Station? {
        guard let song = try await catalogSong(id: id, ref: ref, source: source) else { return nil }
        return try await song.with([.station]).station
    }

    /// 按 ID 向曲库取电台（没有 StationsRequest，用资源请求）。
    @concurrent
    static func catalogStation(id: String) async throws -> Station {
        let request = MusicCatalogResourceRequest<Station>(matching: \.id, equalTo: MusicItemID(id))
        guard let station = try await request.response().items.first else { throw MusicDataError.notFound }
        return station
    }

    // MARK: 曲库取歌（每日推荐用）

    /// 按名字搜艺人时取的候选数。
    static let artistSearchCandidateLimit = 10
    /// 曲库取歌每页条数（曲库搜索上限 25；排行榜也按 25 一页，跟随 nextBatch 取到 limit）。
    static let catalogPageSize = 25

    /// 曲库搜索艺人（MusicKit 没有按名字取艺人的请求），按 `CatalogSongFetch.bestArtist` 挑一个，再取 topSongs。
    @concurrent
    static func catalogTopSongs(artistNamed name: String, limit: Int) async throws -> Fetched<[TrackItem]> {
        var request = MusicCatalogSearchRequest(term: name, types: [Artist.self])
        request.limit = artistSearchCandidateLimit
        let candidates = Array(try await request.response().artists)
        guard let artist = CatalogSongFetch.bestArtist(in: candidates, named: name, nameOf: { $0.name }) else {
            return Fetched(value: [])
        }
        let detailed = try await artist.with([.topSongs])
        let songs = uniquedEntries(entries(from: try await collect(detailed.topSongs, limit: limit), source: .catalog))
        return Fetched(value: songs.map(\.item), entries: songs)
    }

    /// 最常播放的歌曲排行榜（所在地区）；响应里有多个歌曲榜时取 `.mostPlayed` 的那个。
    @concurrent
    static func catalogChartSongs(limit: Int) async throws -> Fetched<[TrackItem]> {
        var request = MusicCatalogChartsRequest(kinds: [.mostPlayed], types: [Song.self])
        request.limit = min(limit, catalogPageSize)
        let charts = try await request.response().songCharts
        let chart = charts.first { $0.kind == .mostPlayed } ?? charts.first
        let songs = uniquedEntries(entries(from: try await collect(chart?.items, limit: limit), source: .catalog))
        return Fetched(value: songs.map(\.item), entries: songs)
    }

    /// 只搜歌曲（复用 `catalogSearch`），按 25 首一页往后翻，直到够 `limit` 或没有下一页。
    @concurrent
    static func catalogSongs(matching term: String, limit: Int) async throws -> Fetched<[TrackItem]> {
        var collected: [SongEntry] = []
        var offset: Int? = 0
        while let current = offset, collected.count < limit {
            try Task.checkCancellation()
            let page = try await catalogSearch(
                term: term, offset: current, limit: min(catalogPageSize, limit - collected.count), songsOnly: true
            )
            collected += page.entries
            offset = page.value.songsNextOffset
        }
        let songs = Array(uniquedEntries(collected).prefix(limit))
        return Fetched(value: songs.map(\.item), entries: songs)
    }

    /// 按 `TrackItem.id` 去重，保留先出现的。
    static func uniquedEntries(_ entries: [SongEntry]) -> [SongEntry] {
        var seen = Set<String>()
        return entries.filter { seen.insert($0.item.id).inserted }
    }

    /// 取艺人并加载一项曲库关系（相似艺人、电台）。曲库艺人按 ID 取，不存在抛 `.notFound`。
    /// 资料库艺人先按 ID 取资料库对象（不存在抛 `.notFound`），再用 `with(_:preferredSource: .catalog)` 向曲库要这项关系；
    /// 没有对应的曲库艺人时（MusicKit 报 404）返回 nil。资料库艺人能否这样取到关系未经真机验证（M0 C2）。
    static func artist(id: String, source: ItemSource, loading property: PartialMusicAsyncProperty<Artist>) async throws -> Artist? {
        let itemID = MusicItemID(id)
        switch source {
        case .catalog:
            let request = MusicCatalogResourceRequest<Artist>(matching: \.id, equalTo: itemID)
            guard let artist = try await request.response().items.first else { throw MusicDataError.notFound }
            return try await artist.with([property])
        case .library:
            var request = MusicLibraryRequest<Artist>()
            request.filter(matching: \.id, equalTo: itemID)
            request.limit = 1
            guard let artist = try await request.response().items.first else { throw MusicDataError.notFound }
            do {
                return try await artist.with([property], preferredSource: .catalog)
            } catch let error where MusicKitRepository.mapError(error) == .notFound {
                return nil
            }
        }
    }

    /// 歌曲的曲库版本。曲库歌曲按 ID 取，不存在抛 `.notFound`；资料库歌曲依次按 ref 的曲库 ID、ISRC 找，
    /// 都找不到返回 nil（资料库歌曲的 ref 通常只有 libraryId + isrc；上传后没匹配到曲库的歌没有曲库版本）。
    static func catalogSong(id: String, ref: TrackRef, source: ItemSource) async throws -> Song? {
        if source == .catalog {
            let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(ref.catalogId ?? id))
            guard let song = try await request.response().items.first else { throw MusicDataError.notFound }
            return song
        }
        if let catalogID = ref.catalogId {
            let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(catalogID))
            if let song = try await request.response().items.first { return song }
        }
        if let isrc = ref.isrc {
            let request = MusicCatalogResourceRequest<Song>(matching: \.isrc, memberOf: [Optional(isrc)])
            if let song = try await request.response().items.first { return song }
        }
        return nil
    }

    // MARK: 曲目 → 专辑 / 艺人

    /// 按名字搜专辑 / 艺人时取的候选数。
    static let detailSearchCandidateLimit = 10
    /// 一首歌最多换几位艺人（每位可能要搜一次曲库）。
    static let maxCreditedArtists = 6

    /// 曲目所在的专辑：先取歌曲的 `albums` 关系（资料库歌曲 `preferredSource: .library` 得到资料库专辑，曲库歌曲得到曲库专辑），
    /// 取不到（找不到这首歌、关系为空、关系请求失败）再按“专辑名 + 艺人名”搜曲库专辑（`CatalogSongFetch.bestAlbum`）。
    /// 资料库歌曲的专辑关系与资料库专辑 ID 能否直接用于 `albumTracks` 待真机确认。
    @concurrent
    static func album(
        containing cached: Song?, id: String, ref: TrackRef, source: ItemSource, albumTitle: String?, artistName: String
    ) async throws -> AlbumItem? {
        do {
            if let song = try await song(cached: cached, id: id, ref: ref, source: source) {
                let detailed = try await song.with([.albums], preferredSource: propertySource(for: source))
                if let album = detailed.albums?.first { return AlbumItem(album: album, source: source) }
            }
        } catch where !isCancellation(error) {
            // 关系取不到：按名字兜底。
        }
        let title = (albumTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        var request = MusicCatalogSearchRequest(term: "\(title) \(artistName)", types: [Album.self])
        request.limit = detailSearchCandidateLimit
        let candidates = Array(try await request.response().albums)
        return CatalogSongFetch.bestAlbum(
            in: candidates, titled: title, artistNamed: artistName, titleOf: { $0.title }, artistOf: { $0.artistName }
        ).map { AlbumItem(album: $0, source: .catalog) }
    }

    /// 曲目的艺人，优先曲库艺人（从搜索进入的艺人页同样是曲库艺人：热门歌、专辑来自曲库；资料库艺人只有资料库里的歌和专辑）：
    /// 1. 能拿到曲库版本的歌（曲库歌曲按 ID；资料库歌曲按 ref 的曲库 ID、ISRC，同 `catalogSong`）→ 它的 `artists` 关系；
    /// 2. 资料库歌曲没有曲库版本 → 资料库 `artists` 关系，逐位按名字换成曲库里同名的艺人，换不到保留资料库艺人；
    /// 3. 关系都取不到 → 按署名找曲库同名艺人（整串同名优先，否则按 `CatalogSongFetch.artistCredits` 拆开逐位找）。
    @concurrent
    static func artists(of cached: Song?, id: String, ref: TrackRef, source: ItemSource, artistName: String) async throws -> [ArtistItem] {
        do {
            var catalog = source == .catalog ? cached : nil
            if catalog == nil { catalog = try await catalogSong(id: id, ref: ref, source: source) }
            if let song = catalog {
                let artists = Array(try await song.with([.artists]).artists ?? [])
                if !artists.isEmpty { return uniquedArtists(artists.map { ArtistItem(artist: $0, source: .catalog) }) }
            }
        } catch where !isCancellation(error) {
            // 曲库版本取不到：往下试资料库关系 / 按名字。
        }
        if source == .library {
            do {
                if let song = try await song(cached: cached, id: id, ref: ref, source: .library) {
                    let artists = Array(try await song.with([.artists], preferredSource: .library).artists ?? [])
                    if !artists.isEmpty {
                        var result: [ArtistItem] = []
                        for artist in artists.prefix(maxCreditedArtists) {
                            let swapped = try await sameNamedCatalogArtist(artist.name)
                            result.append(swapped.map { ArtistItem(artist: $0, source: .catalog) } ?? ArtistItem(artist: artist, source: .library))
                        }
                        return uniquedArtists(result)
                    }
                }
            } catch where !isCancellation(error) {
                // 资料库关系取不到：按名字兜底。
            }
        }
        let credit = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !credit.isEmpty else { return [] }
        if let whole = try await sameNamedCatalogArtist(credit) { return [ArtistItem(artist: whole, source: .catalog)] }
        let parts = CatalogSongFetch.artistCredits(credit)
        guard parts.count > 1 else { return [] }
        var result: [ArtistItem] = []
        for part in parts.prefix(maxCreditedArtists) {
            if let artist = try await sameNamedCatalogArtist(part) { result.append(ArtistItem(artist: artist, source: .catalog)) }
        }
        return uniquedArtists(result)
    }

    /// 歌曲本身（取关系用）：有缓存用缓存；资料库歌曲按 libraryId 取资料库对象，曲库歌曲按曲库 ID 取；取不到为 nil。
    static func song(cached: Song?, id: String, ref: TrackRef, source: ItemSource) async throws -> Song? {
        if let cached { return cached }
        switch source {
        case .library:
            guard let libraryID = ref.libraryId else { return nil }
            var request = MusicLibraryRequest<Song>()
            request.filter(matching: \.id, equalTo: MusicItemID(libraryID))
            request.limit = 1
            return try await request.response().items.first
        case .catalog:
            let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(ref.catalogId ?? id))
            return try await request.response().items.first
        }
    }

    /// 曲库里与 `name` 同名的艺人（`CatalogSongFetch.sameNamedArtist`）；名字为空或没有同名的为 nil。
    static func sameNamedCatalogArtist(_ name: String) async throws -> Artist? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        var request = MusicCatalogSearchRequest(term: name, types: [Artist.self])
        request.limit = detailSearchCandidateLimit
        let candidates = Array(try await request.response().artists)
        return CatalogSongFetch.sameNamedArtist(in: candidates, named: name, nameOf: { $0.name })
    }

    static func uniquedArtists(_ artists: [ArtistItem]) -> [ArtistItem] {
        var seen = Set<String>()
        return artists.filter { seen.insert($0.id).inserted }
    }

    static func isCancellation(_ error: any Error) -> Bool {
        MusicKitRepository.mapError(error) == .cancelled
    }

    // MARK: 按引用解析

    /// 依次按 libraryId → catalogId → isrc 解析；结果与 `keys` 一一对应。
    @concurrent
    static func resolve(_ keys: [ResolveKey]) async throws -> [SongEntry?] {
        var results = [SongEntry?](repeating: nil, count: keys.count)

        // 1. 资料库 ID
        let libraryIDs = uniqued(keys.compactMap(\.libraryId))
        if !libraryIDs.isEmpty {
            var found: [String: Song] = [:]
            for chunk in libraryIDs.chunked(into: libraryIDChunkSize) {
                try Task.checkCancellation()
                var request = MusicLibraryRequest<Song>()
                request.filter(matching: \.id, memberOf: chunk.map { MusicItemID($0) })
                request.limit = chunk.count
                for song in try await request.response().items {
                    found[song.id.rawValue] = song
                }
            }
            for (index, key) in keys.enumerated() {
                guard let id = key.libraryId, let song = found[id],
                      let item = TrackItem(song: song, source: .library) else { continue }
                results[index] = SongEntry(item: item, song: song)
            }
        }

        // 2. 曲库 ID
        let catalogIDs = uniqued(keys.indices.filter { results[$0] == nil }.compactMap { keys[$0].catalogId })
        if !catalogIDs.isEmpty {
            var found: [String: Song] = [:]
            for chunk in catalogIDs.chunked(into: catalogIDChunkSize) {
                try Task.checkCancellation()
                let request = MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: chunk.map { MusicItemID($0) })
                for song in try await request.response().items {
                    found[song.id.rawValue] = song
                }
            }
            for (index, key) in keys.enumerated() where results[index] == nil {
                guard let id = key.catalogId, let song = found[id],
                      let item = TrackItem(song: song, source: .catalog) else { continue }
                results[index] = SongEntry(item: item, song: song)
            }
        }

        // 3. ISRC（同一录音可能对应多首曲库歌曲：优先可播放的，其次第一首）
        let isrcs = uniqued(keys.indices.filter { results[$0] == nil }.compactMap { keys[$0].isrc })
        if !isrcs.isEmpty {
            var found: [String: Song] = [:]
            for chunk in isrcs.chunked(into: isrcChunkSize) {
                try Task.checkCancellation()
                let request = MusicCatalogResourceRequest<Song>(matching: \.isrc, memberOf: chunk.map { Optional($0) })
                for song in try await request.response().items {
                    guard let isrc = TrackRef(isrc: song.isrc)?.isrc else { continue }
                    if let existing = found[isrc], existing.playParameters != nil || song.playParameters == nil {
                        continue
                    }
                    found[isrc] = song
                }
            }
            for (index, key) in keys.enumerated() where results[index] == nil {
                guard let isrc = key.isrc, let song = found[isrc],
                      let item = TrackItem(song: song, source: .catalog) else { continue }
                results[index] = SongEntry(item: item, song: song)
            }
        }
        return results
    }

    // MARK: 工具

    /// 按名称找资料库里的流派；找不到返回 nil。
    static func libraryGenre(named name: String) async throws -> Genre? {
        var request = MusicLibraryRequest<Genre>()
        request.filter(matching: \.name, equalTo: name)
        request.limit = 1
        return try await request.response().items.first
    }

    /// 跟随 `nextBatch` 取完集合（最多 `limit` 条）。
    static func collect<Item: MusicItem & Decodable>(
        _ collection: MusicItemCollection<Item>?,
        limit: Int
    ) async throws -> [Item] {
        var items: [Item] = []
        var batch = collection
        while let current = batch {
            items.append(contentsOf: current)
            guard current.hasNextBatch, items.count < limit else { break }
            try Task.checkCancellation()
            batch = try await current.nextBatch()
        }
        return Array(items.prefix(limit))
    }

    static func entries(from songs: some Sequence<Song>, source: ItemSource) -> [SongEntry] {
        songs.compactMap { song in
            TrackItem(song: song, source: source).map { SongEntry(item: $0, song: song) }
        }
    }

    static func song(of track: Track) -> Song? {
        if case .song(let song) = track { return song }
        return nil
    }

    static func propertySource(for source: ItemSource) -> MusicPropertySource {
        switch source {
        case .catalog: .catalog
        case .library: .library
        }
    }

    /// 返回的条数不足一页即为最后一页。
    static func nextOffset(for query: LibraryQuery, received: Int) -> Int? {
        received < query.clampedLimit ? nil : query.clampedOffset + received
    }

    static func uniqued(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}

private nonisolated extension Array {
    func chunked(into size: Int) -> [ArraySlice<Element>] {
        stride(from: 0, to: count, by: size).map { self[$0 ..< Swift.min($0 + size, count)] }
    }
}

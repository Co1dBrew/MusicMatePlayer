import Foundation
import MusicKit
import MusicMateCore

// 音乐数据层的领域模型：Mock 与 UI 都只用这些类型。
// 除 `ArtworkSource.musicKit(Artwork)` 外不引用 MusicKit 类型；MusicKit → 领域模型的转换在 MusicKitRepository.swift。
// 可空字段（播放次数、日期等）拿不到就保持 nil，不得填 0。

/// 条目来源：Apple Music 曲库，或用户资料库。
nonisolated enum ItemSource: String, Hashable, Sendable, Codable {
    case catalog
    case library
}

/// 封面来源。
nonisolated enum ArtworkSource: Hashable, Sendable {
    /// MusicKit 封面，界面用 `ArtworkImage` 渲染。
    case musicKit(Artwork)
    /// 远程图片地址。
    case url(URL)
    /// 代码生成的渐变占位图（Mock 与预览用，不用真实封面）；`seed` 决定配色。
    case placeholder(seed: String)
}

/// 一首歌曲。
nonisolated struct TrackItem: Identifiable, Hashable, Sendable {
    /// UI 稳定 ID：MusicKit `MusicItemID.rawValue`（资料库条目为资料库 ID，曲库条目为曲库 ID）。
    let id: String
    /// 持久化与跨来源比对用的引用：资料库歌曲为 libraryId + isrc，曲库歌曲为 catalogId + isrc。
    var ref: TrackRef
    var title: String
    var artistName: String
    var albumTitle: String?
    /// 时长（秒）。
    var duration: TimeInterval?
    var artwork: ArtworkSource?
    var genreNames: [String]
    /// 播放次数；拿不到时为 nil（不是 0）。
    var playCount: Int?
    var lastPlayedDate: Date?
    var libraryAddedDate: Date?
    var releaseDate: Date?
    /// 是否可播放（MusicKit 有 playParameters）。
    var isPlayable: Bool
    var source: ItemSource

    init(
        id: String,
        ref: TrackRef,
        title: String,
        artistName: String,
        albumTitle: String? = nil,
        duration: TimeInterval? = nil,
        artwork: ArtworkSource? = nil,
        genreNames: [String] = [],
        playCount: Int? = nil,
        lastPlayedDate: Date? = nil,
        libraryAddedDate: Date? = nil,
        releaseDate: Date? = nil,
        isPlayable: Bool = true,
        source: ItemSource
    ) {
        self.id = id
        self.ref = ref
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.duration = duration
        self.artwork = artwork
        self.genreNames = genreNames
        self.playCount = playCount
        self.lastPlayedDate = lastPlayedDate
        self.libraryAddedDate = libraryAddedDate
        self.releaseDate = releaseDate
        self.isPlayable = isPlayable
        self.source = source
    }
}

/// 一张专辑。副标题为 `artistName`。
nonisolated struct AlbumItem: Identifiable, Hashable, Sendable {
    let id: String
    var title: String
    var artistName: String
    var artwork: ArtworkSource?
    var source: ItemSource
    /// 曲目数（MusicKit 总会给出）。
    var trackCount: Int
    var genreNames: [String]
    var releaseDate: Date?
    var libraryAddedDate: Date?
    var lastPlayedDate: Date?
    var isPlayable: Bool

    init(
        id: String,
        title: String,
        artistName: String,
        artwork: ArtworkSource? = nil,
        source: ItemSource,
        trackCount: Int,
        genreNames: [String] = [],
        releaseDate: Date? = nil,
        libraryAddedDate: Date? = nil,
        lastPlayedDate: Date? = nil,
        isPlayable: Bool = true
    ) {
        self.id = id
        self.title = title
        self.artistName = artistName
        self.artwork = artwork
        self.source = source
        self.trackCount = trackCount
        self.genreNames = genreNames
        self.releaseDate = releaseDate
        self.libraryAddedDate = libraryAddedDate
        self.lastPlayedDate = lastPlayedDate
        self.isPlayable = isPlayable
    }
}

/// 一位艺人。
nonisolated struct ArtistItem: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var artwork: ArtworkSource?
    var source: ItemSource
    var genreNames: [String]
    var libraryAddedDate: Date?

    init(
        id: String,
        name: String,
        artwork: ArtworkSource? = nil,
        source: ItemSource,
        genreNames: [String] = [],
        libraryAddedDate: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.artwork = artwork
        self.source = source
        self.genreNames = genreNames
        self.libraryAddedDate = libraryAddedDate
    }
}

/// 一个歌单。副标题为 `curatorName`（用户自建歌单通常为 nil）或 `shortDescription`。
/// MusicKit 不提供歌单曲目数，需要时用 `MusicRepository.playlistTracks(_:)`。
nonisolated struct PlaylistItem: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var curatorName: String?
    var shortDescription: String?
    var artwork: ArtworkSource?
    var source: ItemSource
    var lastPlayedDate: Date?
    var libraryAddedDate: Date?
    var lastModifiedDate: Date?
    var isPlayable: Bool

    init(
        id: String,
        name: String,
        curatorName: String? = nil,
        shortDescription: String? = nil,
        artwork: ArtworkSource? = nil,
        source: ItemSource,
        lastPlayedDate: Date? = nil,
        libraryAddedDate: Date? = nil,
        lastModifiedDate: Date? = nil,
        isPlayable: Bool = true
    ) {
        self.id = id
        self.name = name
        self.curatorName = curatorName
        self.shortDescription = shortDescription
        self.artwork = artwork
        self.source = source
        self.lastPlayedDate = lastPlayedDate
        self.libraryAddedDate = libraryAddedDate
        self.lastModifiedDate = lastModifiedDate
        self.isPlayable = isPlayable
    }
}

/// 分页结果。`nextOffset` 为 nil 表示没有下一页。
nonisolated struct Page<Item: Sendable>: Sendable {
    var items: [Item]
    var nextOffset: Int?

    init(items: [Item], nextOffset: Int?) {
        self.items = items
        self.nextOffset = nextOffset
    }

    var hasMore: Bool { nextOffset != nil }

    static var empty: Page<Item> { Page(items: [], nextOffset: nil) }
}

nonisolated extension Page: Equatable where Item: Equatable {}
nonisolated extension Page: Hashable where Item: Hashable {}

/// 搜索结果。只有歌曲分页：`songsNextOffset` 为下一页歌曲的偏移，nil 表示没有更多（资料库搜索始终为 nil）。
/// 曲库搜索翻页（offset > 0）时只返回歌曲，其余三类为空。
nonisolated struct SearchResults: Hashable, Sendable {
    var songs: [TrackItem]
    var albums: [AlbumItem]
    var artists: [ArtistItem]
    var playlists: [PlaylistItem]
    var songsNextOffset: Int?

    init(
        songs: [TrackItem] = [],
        albums: [AlbumItem] = [],
        artists: [ArtistItem] = [],
        playlists: [PlaylistItem] = [],
        songsNextOffset: Int? = nil
    ) {
        self.songs = songs
        self.albums = albums
        self.artists = artists
        self.playlists = playlists
        self.songsNextOffset = songsNextOffset
    }

    static let empty = SearchResults()

    var isEmpty: Bool {
        songs.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty
    }
}

/// 资料库内容类型。
nonisolated enum LibraryContentKind: String, CaseIterable, Hashable, Sendable, Codable {
    case songs
    case albums
    case artists
    case playlists

    /// 是否支持按流派筛选（歌单不支持，传了流派会被忽略）。
    var supportsGenreFilter: Bool { self != .playlists }
}

/// 资料库排序键。升降序由 `LibraryQuery.ascending` 决定；
/// 约定 playCount、lastPlayed 为 nil 的条目不论升降序都排在最后（Mock 保证；`MusicKitRepository`
/// 交给 `MusicLibraryRequest` 排序，nil 的位置待真机确认）。
nonisolated enum LibrarySort: String, CaseIterable, Hashable, Sendable, Codable {
    /// 标题（艺人、歌单为名称）。
    case title
    /// 加入资料库时间。
    case dateAdded
    /// 上次播放时间。
    case lastPlayed
    /// 播放次数。
    case playCount

    /// 某类内容支持的排序（与 MusicLibraryRequest 可用的排序键一致）。
    static func supported(for kind: LibraryContentKind) -> [LibrarySort] {
        switch kind {
        case .songs: [.title, .dateAdded, .lastPlayed, .playCount]
        case .albums, .playlists: [.title, .dateAdded, .lastPlayed]
        case .artists: [.title, .dateAdded]
        }
    }

    func isSupported(for kind: LibraryContentKind) -> Bool {
        Self.supported(for: kind).contains(self)
    }
}

/// 资料库分页查询：排序、筛选与分页。
nonisolated struct LibraryQuery: Hashable, Sendable {
    var sort: LibrarySort
    var ascending: Bool
    /// 文本筛选（标题、艺人、专辑名等，不区分大小写）；首尾空白去掉后为空视为不筛选。
    var filterText: String?
    /// 流派名筛选；歌单忽略。
    var genre: String?
    var offset: Int
    var limit: Int

    static let defaultLimit = 100

    init(
        sort: LibrarySort = .title,
        ascending: Bool = true,
        filterText: String? = nil,
        genre: String? = nil,
        offset: Int = 0,
        limit: Int = LibraryQuery.defaultLimit
    ) {
        self.sort = sort
        self.ascending = ascending
        self.filterText = filterText
        self.genre = genre
        self.offset = offset
        self.limit = limit
    }

    /// 实际使用的排序：该类内容不支持所选排序时退回 `.title`。
    func effectiveSort(for kind: LibraryContentKind) -> LibrarySort {
        sort.isSupported(for: kind) ? sort : .title
    }

    /// 去掉首尾空白后的筛选文本；为空时为 nil。
    var normalizedFilterText: String? { Self.normalized(filterText) }

    /// 去掉首尾空白后的流派名；为空时为 nil。
    var normalizedGenre: String? { Self.normalized(genre) }

    /// 合法化后的偏移（≥ 0）。
    var clampedOffset: Int { max(0, offset) }

    /// 合法化后的每页数量（≥ 1）。
    var clampedLimit: Int { max(1, limit) }

    /// 同样条件的另一页。
    func page(at offset: Int) -> LibraryQuery {
        var copy = self
        copy.offset = offset
        return copy
    }

    private static func normalized(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// 艺人详情。
nonisolated struct ArtistDetail: Hashable, Sendable {
    /// 热门歌曲；资料库艺人按播放次数降序（未知的排最后）。
    var topSongs: [TrackItem]
    var albums: [AlbumItem]

    init(topSongs: [TrackItem] = [], albums: [AlbumItem] = []) {
        self.topSongs = topSongs
        self.albums = albums
    }
}

/// 音乐数据层抛出的错误（`MusicRepository` 的方法只抛这一种）。
nonisolated enum MusicDataError: Error, Hashable, Sendable, LocalizedError {
    /// 未授权访问 Apple Music，或授权已被撤回。
    case notAuthorized
    /// 网络不可用或请求超时。
    case network
    /// 请求的内容不存在。
    case notFound
    /// 服务暂时不可用（限流、服务端错误、取不到令牌等）。
    case unavailable
    /// 请求被取消（Task 取消）。界面通常不需要提示。
    case cancelled
    /// 其他错误；关联值是错误码（如 `NSCocoaErrorDomain#4`），不含内容信息。
    case unknown(String)

    var errorDescription: String? {
        switch self {
        case .notAuthorized: String(localized: "没有访问 Apple Music 的权限")
        case .network: String(localized: "网络连接出现问题")
        case .notFound: String(localized: "找不到该内容")
        case .unavailable: String(localized: "Apple Music 服务暂时不可用")
        case .cancelled: String(localized: "请求已取消")
        case .unknown(let code): String(localized: "发生未知错误（\(code)）")
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .notAuthorized: String(localized: "请在“设置”中允许本 App 访问 Apple Music 与媒体资料库。")
        case .network: String(localized: "请检查网络连接后重试。")
        case .notFound: String(localized: "该内容可能已被移除或在当前地区不可用。")
        case .unavailable: String(localized: "请稍后重试。")
        case .cancelled: nil
        case .unknown: String(localized: "请稍后重试；如果问题持续，可在诊断页导出日志反馈。")
        }
    }

    /// 写日志用的错误码，不含任何内容信息。
    var logCode: String {
        switch self {
        case .notAuthorized: "notAuthorized"
        case .network: "network"
        case .notFound: "notFound"
        case .unavailable: "unavailable"
        case .cancelled: "cancelled"
        case .unknown(let code): "unknown(\(code))"
        }
    }
}

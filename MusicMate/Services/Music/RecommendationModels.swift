import Foundation

// 推荐与电台的领域模型（1.2，PRD FR-REC-02）。与 MusicModels.swift 相同：除 `ArtworkSource.musicKit` 外不引用 MusicKit 类型，
// MusicKit → 领域模型的转换在 MusicKitRepository.swift。

/// 一个电台。电台都来自 Apple Music 曲库（播放需要订阅），没有固定曲目：开播后由 Apple Music 连续推送歌曲。
nonisolated struct StationItem: Identifiable, Hashable, Sendable {
    /// 曲库电台 ID（MusicKit `Station.id.rawValue`），播放时按它取回 MusicKit 的 `Station`。
    let id: String
    var name: String
    var artwork: ArtworkSource?
    /// 直播电台：没有固定时长，通常不能切歌。
    var isLive: Bool
    /// 电台提供方；拿不到为 nil。
    var providerName: String?
    /// 是否可播放（MusicKit 有 playParameters）。
    var isPlayable: Bool

    init(
        id: String,
        name: String,
        artwork: ArtworkSource? = nil,
        isLive: Bool = false,
        providerName: String? = nil,
        isPlayable: Bool = true
    ) {
        self.id = id
        self.name = name
        self.artwork = artwork
        self.isLive = isLive
        self.providerName = providerName
        self.isPlayable = isPlayable
    }
}

/// 推荐货架里的一项：专辑、歌单或电台（都来自曲库）。
nonisolated enum RecommendedItem: Identifiable, Hashable, Sendable {
    case album(AlbumItem)
    case playlist(PlaylistItem)
    case station(StationItem)

    /// 带类型前缀（不同类型的条目 ID 可能相同），货架内唯一。
    var id: String {
        switch self {
        case .album(let album): "album:\(album.id)"
        case .playlist(let playlist): "playlist:\(playlist.id)"
        case .station(let station): "station:\(station.id)"
        }
    }
}

/// 一个推荐货架（MusicKit `MusicPersonalRecommendation`），按 Apple Music 给出的顺序展示。
nonisolated struct RecommendationShelf: Identifiable, Hashable, Sendable {
    let id: String
    /// 货架标题；Apple Music 没给时为 nil（界面自行兜底）。
    var title: String?
    /// 推荐理由；可为 nil。
    var reason: String?
    /// Apple Music 建议的下次刷新时间；可为 nil。
    var nextRefreshDate: Date?
    /// 非空（见 `displayable(_:)`），条目 `id` 互不相同。
    var items: [RecommendedItem]

    init(id: String, title: String? = nil, reason: String? = nil, nextRefreshDate: Date? = nil, items: [RecommendedItem]) {
        self.id = id
        self.title = title
        self.reason = reason
        self.nextRefreshDate = nextRefreshDate
        self.items = items
    }

    /// 整理成可展示的货架（两种仓库实现都经它）：货架内按 `RecommendedItem.id` 去重（保留先出现的），
    /// 丢掉没有条目的货架，货架 ID 重复时保留先出现的非空货架；顺序不变。
    static func displayable(_ shelves: [RecommendationShelf]) -> [RecommendationShelf] {
        var seenShelves = Set<String>()
        return shelves.compactMap { shelf in
            var seenItems = Set<String>()
            var shelf = shelf
            shelf.items = shelf.items.filter { seenItems.insert($0.id).inserted }
            guard !shelf.items.isEmpty, seenShelves.insert(shelf.id).inserted else { return nil }
            return shelf
        }
    }
}

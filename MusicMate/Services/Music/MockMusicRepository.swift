#if DEBUG_PANEL
import Foundation
import MusicMateCore

// 调试用的假数据源（模拟器没有 Apple Music 账户时用）：按种子确定性生成的资料库与曲库，
// 名字均为虚构，封面全部是 `.placeholder`。整个文件只在 DEBUG_PANEL（Debug / Beta）下编译，Release 不含任何 Mock 代码。

// MARK: - 随机数

/// SplitMix64 伪随机数：同一种子总得到同一序列。
/// 取值只用下面的辅助方法，不依赖标准库 `random(in:using:)` 的实现细节，保证跨版本确定。
nonisolated struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// 闭区间内的整数。
    mutating func int(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound) + 1
        return range.lowerBound + Int(next() % span)
    }

    /// [0, 1) 内的小数。
    mutating func unit() -> Double {
        Double(next() >> 11) * 0x1.0p-53
    }

    /// 以概率 `probability` 返回 true。
    mutating func chance(_ probability: Double) -> Bool {
        unit() < probability
    }

    mutating func pick<T>(_ items: [T]) -> T {
        items[int(in: 0 ... items.count - 1)]
    }

    /// Fisher–Yates 洗牌。
    mutating func shuffled<T>(_ items: [T]) -> [T] {
        var result = items
        guard result.count > 1 else { return result }
        for index in stride(from: result.count - 1, to: 0, by: -1) {
            result.swapAt(index, int(in: 0 ... index))
        }
        return result
    }
}

// MARK: - 假数据

/// 假数据本体（生成后不变）。
///
/// - 资料库：25 位艺人、40 张专辑（每张 7 或 8 首，共 300 首）、8 个歌单；
///   约 15% 歌曲 playCount 为 nil、约 25% lastPlayedDate 为 nil、约 20% 没有 ISRC；
///   含重复曲目样例（两组"同一录音"、一组"可能重复"，见 `applyDuplicateSamples`）；
/// - 曲库：资料库 300 首的曲库版本（有 ISRC 的共用同一 ISRC）+ 15 位曲库独有艺人的 100 首，共 400 首；
///   曲库条目没有播放次数、加入 / 播放日期；
/// - 另有曲库里不在资料库的 60 首（`discoverySongs`，曲库取歌用；不计入 `catalogSongs`，见 `makeDiscoverySongs`）。
nonisolated struct MockMusicData: Sendable {
    /// 生成数据用的固定"当前时间"（2026-11-01 00:00 UTC），不读系统时钟，保证确定。
    static let referenceDate = Date(timeIntervalSince1970: 1_793_491_200)

    let librarySongs: [TrackItem]
    let libraryAlbums: [AlbumItem]
    let libraryArtists: [ArtistItem]
    let libraryPlaylists: [PlaylistItem]
    let catalogSongs: [TrackItem]
    let catalogAlbums: [AlbumItem]
    let catalogArtists: [ArtistItem]
    let catalogPlaylists: [PlaylistItem]
    /// 曲库里不在资料库的歌（每日推荐的曲库取歌用，60 首），见 `makeDiscoverySongs`。
    let discoverySongs: [TrackItem]

    /// 专辑 ID（资料库与曲库）→ 曲目 ID，按曲序。
    let albumTrackIDs: [String: [String]]
    /// 歌单 ID → 曲目 ID，按歌单顺序。
    let playlistTrackIDs: [String: [String]]
    /// 艺人 ID → 专辑 ID。
    let artistAlbumIDs: [String: [String]]

    private let songsByID: [String: TrackItem]
    private let albumsByID: [String: AlbumItem]
    private let catalogSongsByISRC: [String: TrackItem]

    func song(id: String) -> TrackItem? { songsByID[id] }
    func album(id: String) -> AlbumItem? { albumsByID[id] }
    func catalogSong(isrc: String) -> TrackItem? { catalogSongsByISRC[isrc] }

    init(seed: UInt64) {
        var rng = SplitMix64(seed: seed)
        let now = Self.referenceDate
        let day: TimeInterval = 86_400
        let allMusic = MockNames.allMusicGenre

        var librarySongs: [TrackItem] = []
        var libraryAlbums: [AlbumItem] = []
        var libraryArtists: [ArtistItem] = []
        var libraryPlaylists: [PlaylistItem] = []
        var catalogSongs: [TrackItem] = []
        var catalogAlbums: [AlbumItem] = []
        var catalogArtists: [ArtistItem] = []
        var catalogPlaylists: [PlaylistItem] = []
        var albumTrackIDs: [String: [String]] = [:]
        var playlistTrackIDs: [String: [String]] = [:]
        var artistAlbumIDs: [String: [String]] = [:]
        var usedAlbumTitles = Set<String>()

        // 资料库艺人，及其曲库版本。
        var artistGenres: [String] = []
        for (index, name) in MockNames.libraryArtists.enumerated() {
            let genre = rng.pick(MockNames.genres)
            artistGenres.append(genre)
            let artwork = ArtworkSource.placeholder(seed: "mock-artist-\(index + 1)")
            libraryArtists.append(ArtistItem(
                id: "r.mock-artist-\(Self.pad(index + 1, 2))",
                name: name,
                artwork: artwork,
                source: .library,
                genreNames: [genre]
            ))
            catalogArtists.append(ArtistItem(
                id: String(1_500_000_000 + index + 1),
                name: name,
                artwork: artwork,
                source: .catalog,
                genreNames: [genre]
            ))
        }

        // 资料库专辑与歌曲，及其曲库版本。
        var songNumber = 0
        for albumIndex in 0 ..< 40 {
            let artistIndex = albumIndex % libraryArtists.count
            let artist = libraryArtists[artistIndex]
            let genre = artistGenres[artistIndex]
            let libraryAlbumID = "l.mock-album-\(Self.pad(albumIndex + 1, 2))"
            let catalogAlbumID = String(1_600_000_000 + albumIndex + 1)
            let artwork = ArtworkSource.placeholder(seed: "mock-album-\(albumIndex + 1)")
            let albumTitle = Self.unique(MockNames.albumTitle(&rng), in: &usedAlbumTitles)
            let releaseDate = now - day * Double(rng.int(in: 60 ... 5_000))
            let addedDate = now - day * Double(rng.int(in: 20 ... 1_100)) - Double(rng.int(in: 0 ... 86_399))
            // 每 10 张里有 1 张从没播放过。
            let neverPlayed = albumIndex % 10 == 9
            let trackCount = 7 + albumIndex % 2

            var libraryTrackIDs: [String] = []
            var catalogTrackIDs: [String] = []
            var albumLastPlayed: Date?
            for _ in 0 ..< trackCount {
                songNumber += 1
                let libraryID = "i.mock-song-\(Self.pad(songNumber, 4))"
                let catalogID = String(1_700_000_000 + songNumber)
                let title = MockNames.songTitle(&rng)
                let duration = TimeInterval(rng.int(in: 140 ... 330))
                let year = rng.int(in: 12 ... 26)
                let isrc: String? = rng.chance(0.2) ? nil : "CNMMT\(year)\(Self.pad(songNumber, 5))"
                let playCount: Int? = if rng.chance(0.15) {
                    nil
                } else if neverPlayed || rng.chance(0.1) {
                    0
                } else {
                    rng.int(in: 1 ... 250)
                }
                let songAdded = addedDate + Double(rng.int(in: 0 ... 600))
                let lastPlayed: Date? = if neverPlayed || playCount == 0 || rng.chance(0.09) {
                    nil
                } else {
                    now - Double(rng.int(in: 600 ... Int(now.timeIntervalSince(songAdded)) - 60))
                }
                let isPlayable = !rng.chance(0.03)
                if let lastPlayed, albumLastPlayed.map({ lastPlayed > $0 }) ?? true {
                    albumLastPlayed = lastPlayed
                }

                if let ref = TrackRef(libraryId: libraryID, isrc: isrc) {
                    librarySongs.append(TrackItem(
                        id: libraryID,
                        ref: ref,
                        title: title,
                        artistName: artist.name,
                        albumTitle: albumTitle,
                        duration: duration,
                        artwork: artwork,
                        genreNames: [genre, allMusic],
                        playCount: playCount,
                        lastPlayedDate: lastPlayed,
                        libraryAddedDate: songAdded,
                        releaseDate: releaseDate,
                        isPlayable: isPlayable,
                        source: .library
                    ))
                    libraryTrackIDs.append(libraryID)
                }
                let catalogISRC = isrc ?? "CNMMC\(year)\(Self.pad(songNumber, 5))"
                if let ref = TrackRef(catalogId: catalogID, isrc: catalogISRC) {
                    catalogSongs.append(TrackItem(
                        id: catalogID,
                        ref: ref,
                        title: title,
                        artistName: artist.name,
                        albumTitle: albumTitle,
                        duration: duration,
                        artwork: artwork,
                        genreNames: [genre, allMusic],
                        releaseDate: releaseDate,
                        source: .catalog
                    ))
                    catalogTrackIDs.append(catalogID)
                }
            }

            libraryAlbums.append(AlbumItem(
                id: libraryAlbumID,
                title: albumTitle,
                artistName: artist.name,
                artwork: artwork,
                source: .library,
                trackCount: libraryTrackIDs.count,
                genreNames: [genre, allMusic],
                releaseDate: releaseDate,
                libraryAddedDate: addedDate,
                lastPlayedDate: albumLastPlayed
            ))
            catalogAlbums.append(AlbumItem(
                id: catalogAlbumID,
                title: albumTitle,
                artistName: artist.name,
                artwork: artwork,
                source: .catalog,
                trackCount: catalogTrackIDs.count,
                genreNames: [genre, allMusic],
                releaseDate: releaseDate
            ))
            albumTrackIDs[libraryAlbumID] = libraryTrackIDs
            albumTrackIDs[catalogAlbumID] = catalogTrackIDs
            artistAlbumIDs[artist.id, default: []].append(libraryAlbumID)
            artistAlbumIDs[catalogArtists[artistIndex].id, default: []].append(catalogAlbumID)
            if libraryArtists[artistIndex].libraryAddedDate.map({ addedDate < $0 }) ?? true {
                libraryArtists[artistIndex].libraryAddedDate = addedDate
            }
        }

        // 曲库独有的艺人，每人一张专辑（10 张 7 首 + 5 张 6 首，共 100 首）。
        var catalogNumber = 0
        for (index, name) in MockNames.catalogArtists.enumerated() {
            let genre = rng.pick(MockNames.genres)
            let artistID = String(1_500_000_100 + index + 1)
            let albumID = String(1_600_000_100 + index + 1)
            let artwork = ArtworkSource.placeholder(seed: "mock-catalog-album-\(index + 1)")
            catalogArtists.append(ArtistItem(
                id: artistID,
                name: name,
                artwork: .placeholder(seed: "mock-catalog-artist-\(index + 1)"),
                source: .catalog,
                genreNames: [genre]
            ))
            let albumTitle = Self.unique(MockNames.albumTitle(&rng), in: &usedAlbumTitles)
            let releaseDate = now - day * Double(rng.int(in: 10 ... 3_000))
            var trackIDs: [String] = []
            for _ in 0 ..< (index < 10 ? 7 : 6) {
                catalogNumber += 1
                let songID = String(1_700_001_000 + catalogNumber)
                let isrc = "CNMMN\(rng.int(in: 12 ... 26))\(Self.pad(catalogNumber, 5))"
                let title = MockNames.songTitle(&rng)
                let duration = TimeInterval(rng.int(in: 140 ... 330))
                guard let ref = TrackRef(catalogId: songID, isrc: isrc) else { continue }
                catalogSongs.append(TrackItem(
                    id: songID,
                    ref: ref,
                    title: title,
                    artistName: name,
                    albumTitle: albumTitle,
                    duration: duration,
                    artwork: artwork,
                    genreNames: [genre, allMusic],
                    releaseDate: releaseDate,
                    source: .catalog
                ))
                trackIDs.append(songID)
            }
            catalogAlbums.append(AlbumItem(
                id: albumID,
                title: albumTitle,
                artistName: name,
                artwork: artwork,
                source: .catalog,
                trackCount: trackIDs.count,
                genreNames: [genre, allMusic],
                releaseDate: releaseDate
            ))
            albumTrackIDs[albumID] = trackIDs
            artistAlbumIDs[artistID] = [albumID]
        }

        // 资料库歌单（每 4 个里有 1 个没播放过）。
        let librarySongIDs = librarySongs.map(\.id)
        for (index, name) in MockNames.libraryPlaylists.enumerated() {
            let id = "p.mock-playlist-\(index + 1)"
            let count = rng.int(in: 12 ... 40)
            playlistTrackIDs[id] = Array(rng.shuffled(librarySongIDs).prefix(count))
            let added = now - day * Double(rng.int(in: 30 ... 700))
            let modified = added + day * Double(rng.int(in: 0 ... 25))
            let lastPlayed: Date? = index % 4 == 3
                ? nil
                : now - Double(rng.int(in: 3_600 ... Int(now.timeIntervalSince(added))))
            libraryPlaylists.append(PlaylistItem(
                id: id,
                name: name,
                shortDescription: MockNames.libraryPlaylistDescriptions[index],
                artwork: .placeholder(seed: id),
                source: .library,
                lastPlayedDate: lastPlayed,
                libraryAddedDate: added,
                lastModifiedDate: modified
            ))
        }

        // 曲库歌单（虚构的编辑）。
        let catalogSongIDs = catalogSongs.map(\.id)
        for (index, name) in MockNames.catalogPlaylists.enumerated() {
            let id = "pl.mock-\(Self.pad(index + 1, 4))"
            let count = rng.int(in: 15 ... 30)
            playlistTrackIDs[id] = Array(rng.shuffled(catalogSongIDs).prefix(count))
            catalogPlaylists.append(PlaylistItem(
                id: id,
                name: name,
                curatorName: MockNames.catalogCurator,
                artwork: .placeholder(seed: id),
                source: .catalog,
                lastModifiedDate: now - day * Double(rng.int(in: 1 ... 30))
            ))
        }

        Self.applyDuplicateSamples(to: &librarySongs, albums: &libraryAlbums, albumTrackIDs: albumTrackIDs)

        self.librarySongs = librarySongs
        self.libraryAlbums = libraryAlbums
        self.libraryArtists = libraryArtists
        self.libraryPlaylists = libraryPlaylists
        self.catalogSongs = catalogSongs
        self.catalogAlbums = catalogAlbums
        self.catalogArtists = catalogArtists
        self.catalogPlaylists = catalogPlaylists
        self.albumTrackIDs = albumTrackIDs
        self.playlistTrackIDs = playlistTrackIDs
        self.artistAlbumIDs = artistAlbumIDs
        let discoverySongs = Self.makeDiscoverySongs(libraryArtists: libraryArtists, catalogArtists: catalogArtists)
        self.discoverySongs = discoverySongs
        self.songsByID = Dictionary(
            (librarySongs + catalogSongs + discoverySongs).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.albumsByID = Dictionary((libraryAlbums + catalogAlbums).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var byISRC: [String: TrackItem] = [:]
        for song in catalogSongs + discoverySongs {
            guard let isrc = song.ref.isrc, byISRC[isrc] == nil else { continue }
            byISRC[isrc] = song
        }
        self.catalogSongsByISRC = byISRC
    }

    /// 重复曲目样例（PRD FR-LIB-04；重复歌曲页与 `-MMDemoScreen duplicates` 用）。只改写已有的资料库条目，不消耗随机数，
    /// 条目数与其余数据不变（曲库条目不动）。按 `DuplicateDetector` 的实际规则构造：标准化只折叠大小写、全半角与标点
    /// （不去掉 "Remastered" 等字样），元数据候选的时长容差 2 秒。
    /// - 第 1 位艺人的第二张专辑（第 26 张）改名"精选集"，前两首换成第一张专辑（第 1 张）里前两首带 ISRC 的歌
    ///   （标题、时长、ISRC 相同；加入时间、播放次数等保持各自的值）→ 两组"同一录音"（原专辑 + 精选集）。
    /// - 第 3 位艺人第一张专辑（第 3 张）的第 1 首改名"<原标题> - Remastered"并去掉 ISRC；第二张专辑（第 28 张）的第 1 首
    ///   改成它的无 ISRC 副本"<原标题> (Remastered)"、时长多 2 秒 → 一组"可能重复"。
    private static func applyDuplicateSamples(
        to songs: inout [TrackItem],
        albums: inout [AlbumItem],
        albumTrackIDs: [String: [String]]
    ) {
        let positions = Dictionary(songs.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        func trackPositions(album number: Int) -> [Int] {
            (albumTrackIDs["l.mock-album-\(pad(number, 2))"] ?? []).compactMap { positions[$0] }
        }

        if let compilation = albums.firstIndex(where: { $0.id == "l.mock-album-26" }) {
            let title = "精选集"
            albums[compilation].title = title
            let targets = trackPositions(album: 26)
            for target in targets {
                songs[target].albumTitle = title
            }
            let sources = trackPositions(album: 1).filter { songs[$0].ref.isrc != nil }
            for (source, target) in zip(sources.prefix(2), targets) {
                guard let ref = TrackRef(libraryId: songs[target].id, isrc: songs[source].ref.isrc) else { continue }
                songs[target].ref = ref
                songs[target].title = songs[source].title
                songs[target].duration = songs[source].duration
            }
        }

        if let source = trackPositions(album: 3).first, let target = trackPositions(album: 28).first,
           let sourceRef = TrackRef(libraryId: songs[source].id), let targetRef = TrackRef(libraryId: songs[target].id) {
            let base = songs[source].title
            songs[source].ref = sourceRef
            songs[source].title = base + " - Remastered"
            songs[target].ref = targetRef
            songs[target].title = base + " (Remastered)"
            songs[target].duration = songs[source].duration.map { $0 + 2 }
        }
    }

    private static func pad(_ number: Int, _ width: Int) -> String {
        let digits = String(number)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }

    /// 标题重复时加 "Vol. n"。
    private static func unique(_ title: String, in used: inout Set<String>) -> String {
        var candidate = title
        var number = 2
        while used.contains(candidate) {
            candidate = "\(title) Vol. \(number)"
            number += 1
        }
        used.insert(candidate)
        return candidate
    }
}

/// 虚构的名字素材（中英混合）。
private nonisolated enum MockNames {
    static let genres = ["流行", "摇滚", "民谣", "电子", "爵士", "R&B", "嘻哈", "独立", "古典", "原声带"]
    /// Apple Music 每首歌都带的总流派。
    static let allMusicGenre = "音乐"

    static let libraryArtists = [
        "林间信号", "The Paper Lanterns", "苏晚晴", "Neon Harbor", "陈默与夜车",
        "Velvet Static", "Mira Solano", "白鹭计划", "Cobalt Hours", "许知秋",
        "晴天制造所", "Juniper & Ash", "江小渔", "Satellite Bloom", "雾岛电台",
        "Harbor Lights Collective", "周未眠", "The Quiet Engines", "蓝调猫咪", "Amélie Novak",
        "山海回声", "Amber Circuit", "顾南星", "Echo Atlas", "纸飞机合唱团",
    ]

    static let catalogArtists = [
        "星河旅人", "Polar Drift", "叶知微", "Midnight Cartographers", "南方以南",
        "Silver Thread", "程一诺", "Coastal Radio", "风铃实验室", "Ivy Lane",
        "宋清和", "The Lantern Keepers", "夏日回信", "Static Garden", "Zoë Lindqvist",
    ]

    static let libraryPlaylists = [
        "通勤路上", "Late Night Drive", "周末咖啡馆", "Focus Mode",
        "雨天循环", "Workout 燃脂", "老歌回忆", "Chill 夜晚",
    ]

    static let libraryPlaylistDescriptions: [String?] = [nil, "开车时听", nil, "专注工作", nil, nil, "那些年", nil]

    static let catalogPlaylists = [
        "华语新歌速递", "Indie Discoveries", "深夜电台", "Acoustic Mornings", "城市漫游", "Electronic Pulse",
    ]

    static let catalogCurator = "示例编辑部"

    static let zhSongHeads = [
        "夏夜", "海边", "城市", "雨后", "午夜", "星光", "旧街", "微风", "晚安", "远方",
        "月台", "纸船", "黄昏", "清晨", "风筝", "灯塔", "银河", "山谷", "落日", "初雪",
    ]
    static let zhSongTails = [
        "来信", "漫步", "列车", "之歌", "物语", "回声", "日记", "小调", "慢板", "序曲",
        "的你", "未眠", "旅行", "故事", "心事",
    ]
    static let enSongHeads = [
        "Golden", "Midnight", "Paper", "Silver", "Electric", "Quiet", "Velvet", "Summer",
        "Neon", "Fading", "Northern", "Crystal", "Wild", "Lonely", "Distant",
    ]
    static let enSongTails = [
        "Hour", "Lights", "Planes", "Rain", "Avenue", "Echoes", "Hearts", "Coast",
        "Dreams", "Signals", "Tides", "Letters", "Skyline", "Garden", "Waves",
    ]
    static let versionSuffixes = [" (Live)", " (Acoustic)", " (Remix)", "（钢琴版）"]

    static let zhAlbumTitles = [
        "夜航", "白日梦", "四季", "未完成", "迷途", "第一人称", "低空飞行", "日落大道",
        "慢慢来", "海与城", "晴雨表", "长夜", "光年", "无人区", "回到起点",
    ]
    static let enAlbumTitles = [
        "Blue Hour", "Static Bloom", "After the Rain", "Night Swim", "Small Hours",
        "Open Roads", "Glass Houses", "Low Tide", "Paper Skies", "Slow Motion",
        "Second Light", "Wildflowers", "Home Again", "Northbound", "Afterglow",
    ]

    static func songTitle(_ rng: inout SplitMix64) -> String {
        var title = rng.chance(0.55)
            ? rng.pick(zhSongHeads) + rng.pick(zhSongTails)
            : rng.pick(enSongHeads) + " " + rng.pick(enSongTails)
        if rng.chance(0.08) {
            title += rng.pick(versionSuffixes)
        }
        return title
    }

    static func albumTitle(_ rng: inout SplitMix64) -> String {
        rng.chance(0.5) ? rng.pick(zhAlbumTitles) : rng.pick(enAlbumTitles)
    }
}

// MARK: - 查询

/// 筛选、排序、分页（纯函数）。
private nonisolated enum MockQuery {
    nonisolated struct SortKey {
        let id: String
        let title: String
        var dateAdded: Date?
        var lastPlayed: Date?
        var playCount: Int?
    }

    static let textOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// 任一字段包含 `text`（不区分大小写与变音符号）。
    static func matches(_ text: String, in fields: String?...) -> Bool {
        fields.contains { field in
            field?.range(of: text, options: textOptions) != nil
        }
    }

    static func hasGenre(_ genreNames: [String], _ genre: String) -> Bool {
        genreNames.contains { $0.compare(genre, options: textOptions) == .orderedSame }
    }

    /// 排序：playCount / 日期为 nil 的条目不论升降序都排最后；并列时按标题、再按 ID 升序，保证结果确定。
    static func sorted<Item>(
        _ items: [Item],
        by sort: LibrarySort,
        ascending: Bool,
        key: (Item) -> SortKey
    ) -> [Item] {
        items
            .map { (key: key($0), item: $0) }
            .sorted { precedes($0.key, $1.key, sort: sort, ascending: ascending) }
            .map(\.item)
    }

    static func page<Item: Sendable>(_ items: [Item], offset: Int, limit: Int) -> Page<Item> {
        guard offset < items.count else { return .empty }
        let end = min(offset + limit, items.count)
        return Page(items: Array(items[offset ..< end]), nextOffset: end < items.count ? end : nil)
    }

    private static func precedes(_ a: SortKey, _ b: SortKey, sort: LibrarySort, ascending: Bool) -> Bool {
        let order: ComparisonResult = switch sort {
        case .title: directed(compareText(a.title, b.title), ascending: ascending)
        case .dateAdded: compareNilLast(a.dateAdded, b.dateAdded, ascending: ascending)
        case .lastPlayed: compareNilLast(a.lastPlayed, b.lastPlayed, ascending: ascending)
        case .playCount: compareNilLast(a.playCount, b.playCount, ascending: ascending)
        }
        if order != .orderedSame { return order == .orderedAscending }
        let titleOrder = compareText(a.title, b.title)
        if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
        return a.id < b.id
    }

    private static func compareText(_ a: String, _ b: String) -> ComparisonResult {
        a.compare(b, options: [.caseInsensitive, .diacriticInsensitive, .numeric])
    }

    private static func directed(_ order: ComparisonResult, ascending: Bool) -> ComparisonResult {
        guard !ascending else { return order }
        switch order {
        case .orderedAscending: return .orderedDescending
        case .orderedDescending: return .orderedAscending
        case .orderedSame: return .orderedSame
        }
    }

    /// nil 永远排在后面；都有值时按升降序比较。
    private static func compareNilLast<Value: Comparable>(_ a: Value?, _ b: Value?, ascending: Bool) -> ComparisonResult {
        switch (a, b) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case let (a?, b?):
            if a == b { return .orderedSame }
            return (a < b) == ascending ? .orderedAscending : .orderedDescending
        }
    }
}

private nonisolated extension TrackItem {
    var mockSortKey: MockQuery.SortKey {
        MockQuery.SortKey(id: id, title: title, dateAdded: libraryAddedDate, lastPlayed: lastPlayedDate, playCount: playCount)
    }
}

private nonisolated extension AlbumItem {
    var mockSortKey: MockQuery.SortKey {
        MockQuery.SortKey(id: id, title: title, dateAdded: libraryAddedDate, lastPlayed: lastPlayedDate)
    }
}

private nonisolated extension ArtistItem {
    var mockSortKey: MockQuery.SortKey {
        MockQuery.SortKey(id: id, title: name, dateAdded: libraryAddedDate)
    }
}

private nonisolated extension PlaylistItem {
    var mockSortKey: MockQuery.SortKey {
        MockQuery.SortKey(id: id, title: name, dateAdded: libraryAddedDate, lastPlayed: lastPlayedDate)
    }
}

// MARK: - 仓库

/// 调试用的 `MusicRepository`：数据来自 `MockMusicData`。
/// 支持分页、排序（nil 排最后）、文本 / 流派筛选、不区分大小写的搜索、可配置延迟、错误注入与 Task 取消。
@MainActor
final class MockMusicRepository: MusicRepository {
    nonisolated static let defaultSeed: UInt64 = 20_261_101
    nonisolated static let defaultLatency: Duration = .milliseconds(250)
    /// 资料库艺人详情里热门歌曲的条数。
    nonisolated static let artistTopSongCount = 10

    let data: MockMusicData
    /// 每个请求的模拟延迟（可被取消打断）。
    var latency: Duration
    /// 已开始的请求数（空搜索词、空引用列表等直接返回的调用不计）。
    private(set) var requestCount = 0
    private var pendingFailure: MusicDataError?

    init(seed: UInt64 = MockMusicRepository.defaultSeed, latency: Duration = MockMusicRepository.defaultLatency) {
        self.data = MockMusicData(seed: seed)
        self.latency = latency
    }

    /// 让下一个请求抛出 `error`，之后恢复正常。
    func failNextRequest(with error: MusicDataError = .network) {
        pendingFailure = error
    }

    /// 推荐与电台四个方法（`personalRecommendations`、`similarArtists`、`artistStation`、`trackStation`）的模拟结果。
    nonisolated enum RecommendationsMode: Hashable, Sendable {
        /// 确定的假数据（见 `MockMusicData.recommendationShelves` 等）。
        case normal
        /// 什么都没有：空货架、空的相似艺人、电台为 nil（测空态）。
        case empty
        /// 每次都抛出该错误，直到改回 `.normal`（测错误态；只失败一次用 `failNextRequest(with:)`）。
        case failing(MusicDataError)
    }

    /// 推荐与电台的模拟结果，默认 `.normal`。照常计延迟与 `failNextRequest(with:)`。
    var recommendationsMode: RecommendationsMode = .normal

    /// 相似艺人的条数。
    nonisolated static let similarArtistCount = 8

    // MARK: 搜索

    func searchCatalog(term: String, offset: Int, limit: Int) async throws -> SearchResults {
        guard let term = Self.searchTerm(term) else { return .empty }
        try await beginRequest()
        let offset = max(0, offset)
        let limit = min(max(1, limit), MusicKitRepository.catalogSearchMaxLimit)
        let songs = data.catalogSongs.filter { MockQuery.matches(term, in: $0.title, $0.artistName, $0.albumTitle) }
        let songPage = MockQuery.page(songs, offset: offset, limit: limit)
        guard offset == 0 else {
            return SearchResults(songs: songPage.items, songsNextOffset: songPage.nextOffset)
        }
        return SearchResults(
            songs: songPage.items,
            albums: Array(data.catalogAlbums.filter { MockQuery.matches(term, in: $0.title, $0.artistName) }.prefix(limit)),
            artists: Array(data.catalogArtists.filter { MockQuery.matches(term, in: $0.name) }.prefix(limit)),
            playlists: Array(data.catalogPlaylists.filter { MockQuery.matches(term, in: $0.name, $0.curatorName) }.prefix(limit)),
            songsNextOffset: songPage.nextOffset
        )
    }

    func searchLibrary(term: String, limit: Int) async throws -> SearchResults {
        guard let term = Self.searchTerm(term) else { return .empty }
        try await beginRequest()
        let limit = min(max(1, limit), MusicKitRepository.librarySearchMaxLimit)
        return SearchResults(
            songs: Array(data.librarySongs.filter { MockQuery.matches(term, in: $0.title, $0.artistName, $0.albumTitle) }.prefix(limit)),
            albums: Array(data.libraryAlbums.filter { MockQuery.matches(term, in: $0.title, $0.artistName) }.prefix(limit)),
            artists: Array(data.libraryArtists.filter { MockQuery.matches(term, in: $0.name) }.prefix(limit)),
            playlists: Array(data.libraryPlaylists.filter { MockQuery.matches(term, in: $0.name) }.prefix(limit)),
            songsNextOffset: nil
        )
    }

    // MARK: 资料库分页

    func librarySongs(_ query: LibraryQuery) async throws -> Page<TrackItem> {
        try await beginRequest()
        var items = data.librarySongs
        if let text = query.normalizedFilterText {
            items = items.filter { MockQuery.matches(text, in: $0.title, $0.artistName, $0.albumTitle) }
        }
        if let genre = query.normalizedGenre {
            items = items.filter { MockQuery.hasGenre($0.genreNames, genre) }
        }
        items = MockQuery.sorted(items, by: query.effectiveSort(for: .songs), ascending: query.ascending, key: \.mockSortKey)
        return MockQuery.page(items, offset: query.clampedOffset, limit: query.clampedLimit)
    }

    func libraryAlbums(_ query: LibraryQuery) async throws -> Page<AlbumItem> {
        try await beginRequest()
        var items = data.libraryAlbums
        if let text = query.normalizedFilterText {
            items = items.filter { MockQuery.matches(text, in: $0.title, $0.artistName) }
        }
        if let genre = query.normalizedGenre {
            items = items.filter { MockQuery.hasGenre($0.genreNames, genre) }
        }
        items = MockQuery.sorted(items, by: query.effectiveSort(for: .albums), ascending: query.ascending, key: \.mockSortKey)
        return MockQuery.page(items, offset: query.clampedOffset, limit: query.clampedLimit)
    }

    func libraryArtists(_ query: LibraryQuery) async throws -> Page<ArtistItem> {
        try await beginRequest()
        var items = data.libraryArtists
        if let text = query.normalizedFilterText {
            items = items.filter { MockQuery.matches(text, in: $0.name) }
        }
        if let genre = query.normalizedGenre {
            items = items.filter { MockQuery.hasGenre($0.genreNames, genre) }
        }
        items = MockQuery.sorted(items, by: query.effectiveSort(for: .artists), ascending: query.ascending, key: \.mockSortKey)
        return MockQuery.page(items, offset: query.clampedOffset, limit: query.clampedLimit)
    }

    func libraryPlaylists(_ query: LibraryQuery) async throws -> Page<PlaylistItem> {
        try await beginRequest()
        var items = data.libraryPlaylists
        if let text = query.normalizedFilterText {
            items = items.filter { MockQuery.matches(text, in: $0.name, $0.shortDescription) }
        }
        // 歌单没有流派，忽略 query.genre。
        items = MockQuery.sorted(items, by: query.effectiveSort(for: .playlists), ascending: query.ascending, key: \.mockSortKey)
        return MockQuery.page(items, offset: query.clampedOffset, limit: query.clampedLimit)
    }

    // MARK: 详情

    func albumTracks(_ album: AlbumItem) async throws -> [TrackItem] {
        try await beginRequest()
        guard let ids = data.albumTrackIDs[album.id] else { throw MusicDataError.notFound }
        return ids.compactMap(data.song(id:))
    }

    func playlistTracks(_ playlist: PlaylistItem) async throws -> [TrackItem] {
        try await beginRequest()
        guard let ids = data.playlistTrackIDs[playlist.id] else { throw MusicDataError.notFound }
        return ids.compactMap(data.song(id:))
    }

    func artistDetail(_ artist: ArtistItem) async throws -> ArtistDetail {
        try await beginRequest()
        guard let albumIDs = data.artistAlbumIDs[artist.id] else { throw MusicDataError.notFound }
        let albums = albumIDs.compactMap(data.album(id:)).sorted { lhs, rhs in
            let left = lhs.releaseDate ?? .distantPast
            let right = rhs.releaseDate ?? .distantPast
            return left != right ? left > right : lhs.id < rhs.id
        }
        let songs = albumIDs.flatMap { data.albumTrackIDs[$0] ?? [] }.compactMap(data.song(id:))
        let topSongs = MockQuery.sorted(songs, by: .playCount, ascending: false, key: \.mockSortKey)
            .prefix(Self.artistTopSongCount)
        return ArtistDetail(topSongs: Array(topSongs), albums: albums)
    }

    func recentlyPlayed(limit: Int) async throws -> [TrackItem] {
        try await beginRequest()
        let limit = min(max(1, limit), MusicKitRepository.recentlyPlayedMaxLimit)
        let played = data.librarySongs.filter { $0.lastPlayedDate != nil }
        return Array(MockQuery.sorted(played, by: .lastPlayed, ascending: false, key: \.mockSortKey).prefix(limit))
    }

    func resolveTracks(_ refs: [TrackRef]) async throws -> [TrackItem?] {
        guard !refs.isEmpty else { return [] }
        try await beginRequest()
        return refs.map { ref -> TrackItem? in
            if let id = ref.libraryId, let song = data.song(id: id), song.source == .library { return song }
            if let id = ref.catalogId, let song = data.song(id: id), song.source == .catalog { return song }
            if let isrc = ref.isrc, let song = data.catalogSong(isrc: isrc) { return song }
            return nil
        }
    }

    // MARK: 推荐与电台

    func personalRecommendations() async throws -> [RecommendationShelf] {
        guard try await beginRecommendationRequest() else { return [] }
        return RecommendationShelf.displayable(data.recommendationShelves)
    }

    /// 曲库里同流派的艺人在前、其余在后（都按数据顺序），最多 `similarArtistCount` 位；资料库艺人按同名的曲库艺人算。
    func similarArtists(_ artist: ArtistItem) async throws -> [ArtistItem] {
        guard try await beginRecommendationRequest() else { return [] }
        let base = try catalogArtist(for: artist)
        let others = data.catalogArtists.filter { $0.id != base.id }
        let genre = base.genreNames.first
        let ordered = others.filter { $0.genreNames.first == genre } + others.filter { $0.genreNames.first != genre }
        return Array(ordered.prefix(Self.similarArtistCount))
    }

    func artistStation(_ artist: ArtistItem) async throws -> StationItem? {
        guard try await beginRecommendationRequest() else { return nil }
        let base = try catalogArtist(for: artist)
        return MockMusicData.station(id: "ra.mock-artist-\(base.id)", name: "\(base.name) 电台")
    }

    /// 资料库歌曲按 ISRC 找曲库版本，没有 ISRC（约 20%）时返回 nil，模拟"换不到曲库歌曲"。
    func trackStation(_ track: TrackItem) async throws -> StationItem? {
        guard try await beginRecommendationRequest() else { return nil }
        guard let known = data.song(id: track.id) else { throw MusicDataError.notFound }
        let catalog = known.source == .catalog ? known : known.ref.isrc.flatMap(data.catalogSong(isrc:))
        guard let catalog else { return nil }
        return MockMusicData.station(id: "ra.mock-song-\(catalog.id)", name: "\(catalog.title) 电台")
    }

    // MARK: 曲库取歌（每日推荐用）

    /// 曲库取歌四个方法（`catalogTopSongs`、`catalogChartSongs`、`catalogSongs(matching:)`、`songs(in:)`）的模拟结果。
    nonisolated enum CatalogMode: Hashable, Sendable {
        /// 确定的假数据（`MockMusicData.discoverySongs`、`chartSongs`；推荐项按已有的专辑 / 歌单曲目）。
        case normal
        /// 什么都没有：四个方法都返回空数组（测空态）。
        case empty
        /// 每次都抛出该错误，直到改回 `.normal`（测错误态；只失败一次用 `failNextRequest(with:)`）。
        case failing(MusicDataError)
    }

    /// 曲库取歌的模拟结果，默认 `.normal`。照常计延迟与 `failNextRequest(with:)`。
    var catalogMode: CatalogMode = .normal

    /// 在曲库艺人里"搜"这个名字（标准化后包含即算），同名的优先、否则第一个，返回该艺人在 `discoverySongs` 里的歌（数据顺序）。
    /// 艺人在曲库但没有新歌（没被选中的资料库艺人）时也是空数组。
    func catalogTopSongs(forArtistNamed name: String, limit: Int) async throws -> [TrackItem] {
        guard let name = Self.searchTerm(name) else { return [] }
        guard try await beginCatalogRequest() else { return [] }
        let key = CatalogSongFetch.artistKey(name)
        let candidates = data.catalogArtists.filter { CatalogSongFetch.artistKey($0.name).contains(key) }
        guard let artist = CatalogSongFetch.bestArtist(in: candidates, named: name, nameOf: { $0.name }) else { return [] }
        let songs = data.discoverySongs.filter { $0.artistName == artist.name }
        return Array(songs.uniquedByID().prefix(CatalogSongFetch.clampedLimit(limit)))
    }

    /// 排行榜：`MockMusicData.chartSongs`（30 首）的前 `limit` 首。
    func catalogChartSongs(limit: Int) async throws -> [TrackItem] {
        guard try await beginCatalogRequest() else { return [] }
        return Array(data.chartSongs.uniquedByID().prefix(CatalogSongFetch.clampedLimit(limit)))
    }

    /// 在 `discoverySongs` 里按标题 / 艺人包含匹配（不区分大小写与变音符号，同 `searchCatalog`）。
    func catalogSongs(matching term: String, limit: Int) async throws -> [TrackItem] {
        guard let term = Self.searchTerm(term) else { return [] }
        guard try await beginCatalogRequest() else { return [] }
        let songs = data.discoverySongs.filter { MockQuery.matches(term, in: $0.title, $0.artistName) }
        return Array(songs.uniquedByID().prefix(CatalogSongFetch.clampedLimit(limit)))
    }

    /// 推荐项按 ID 取已有的专辑 / 歌单曲目（与 `albumTracks`、`playlistTracks` 相同，确定）；电台返回空数组（不计请求）。
    /// 推荐里的专辑是资料库专辑的曲库版本，这些歌多与资料库歌曲共用 ISRC（与真实情况一样，由调用方排除）。
    func songs(in item: RecommendedItem, limit: Int) async throws -> [TrackItem] {
        let ids: [String]?
        switch item {
        case .album(let album): ids = data.albumTrackIDs[album.id]
        case .playlist(let playlist): ids = data.playlistTrackIDs[playlist.id]
        case .station: return []
        }
        guard try await beginCatalogRequest() else { return [] }
        guard let ids else { throw MusicDataError.notFound }
        return Array(ids.compactMap(data.song(id:)).uniquedByID().prefix(CatalogSongFetch.clampedLimit(limit)))
    }

    /// 曲库取歌的请求：照常计数、延迟、一次性错误注入，再按 `catalogMode` 抛错。返回 false 表示应返回空结果（`.empty`）。
    private func beginCatalogRequest() async throws -> Bool {
        try await beginRequest()
        switch catalogMode {
        case .normal: return true
        case .empty: return false
        case .failing(let error): throw error
        }
    }

    // MARK: 曲目 → 专辑 / 艺人（正在播放页点歌名、艺人名）

    /// 数据里有这首歌、且它在某张专辑里时取那张专辑（资料库歌曲 → 资料库专辑，曲库歌曲 → 曲库专辑，相当于专辑关系）；
    /// 否则按“专辑名 + 艺人名”在曲库专辑里挑（`CatalogSongFetch.bestAlbum`，相当于搜曲库兜底），对不上为 nil
    /// （例如 `discoverySongs` 的专辑不在数据里）。占位条目直接 nil，不计请求。
    func album(containing track: TrackItem) async throws -> AlbumItem? {
        guard !track.isPlaybackPlaceholder else { return nil }
        try await beginRequest()
        if data.song(id: track.id) != nil, let albumID = albumIDsByTrackID[track.id], let album = data.album(id: albumID) {
            return album
        }
        guard let title = track.albumTitle else { return nil }
        return CatalogSongFetch.bestAlbum(
            in: data.catalogAlbums, titled: title, artistNamed: track.artistName, titleOf: \.title, artistOf: \.artistName
        )
    }

    /// 按署名找艺人：数据里有这首歌时用数据里的署名（相当于艺人关系），没有时用传入的署名（相当于按名字兜底）。整串同名优先，
    /// 否则按 `CatalogSongFetch.artistCredits` 拆开逐位找；每位先找曲库里同名的艺人（与 MusicKit 实现一样优先曲库艺人），
    /// 没有再找资料库艺人。都找不到为空数组；占位条目直接空数组，不计请求。
    func artists(of track: TrackItem) async throws -> [ArtistItem] {
        guard !track.isPlaybackPlaceholder else { return [] }
        try await beginRequest()
        let credit = data.song(id: track.id)?.artistName ?? track.artistName
        let catalogArtists = data.catalogArtists, libraryArtists = data.libraryArtists
        func find(_ name: String) -> ArtistItem? {
            CatalogSongFetch.sameNamedArtist(in: catalogArtists, named: name, nameOf: \.name)
                ?? CatalogSongFetch.sameNamedArtist(in: libraryArtists, named: name, nameOf: \.name)
        }
        if let whole = find(credit) { return [whole] }
        let parts = CatalogSongFetch.artistCredits(credit)
        guard parts.count > 1 else { return [] }
        var seen = Set<String>()
        return parts.compactMap(find).filter { seen.insert($0.id).inserted }
    }

    /// 曲目 ID → 所在专辑 ID（资料库专辑在前、曲库专辑在后，按数据顺序取第一张）。
    private var albumIDsByTrackID: [String: String] {
        if let cached = storedAlbumIDsByTrackID { return cached }
        var index: [String: String] = [:]
        for album in data.libraryAlbums + data.catalogAlbums {
            for trackID in data.albumTrackIDs[album.id] ?? [] where index[trackID] == nil {
                index[trackID] = album.id
            }
        }
        storedAlbumIDsByTrackID = index
        return index
    }

    private var storedAlbumIDsByTrackID: [String: String]?

    // MARK: 内部

    /// 推荐与电台的请求：照常计数、延迟、一次性错误注入，再按 `recommendationsMode` 抛错。
    /// 返回 false 表示应返回空结果（`.empty`）。
    private func beginRecommendationRequest() async throws -> Bool {
        try await beginRequest()
        switch recommendationsMode {
        case .normal: return true
        case .empty: return false
        case .failing(let error): throw error
        }
    }

    /// 艺人对应的曲库艺人：曲库艺人按 ID，资料库艺人按同名；都找不到抛 `.notFound`。
    private func catalogArtist(for artist: ArtistItem) throws -> ArtistItem {
        let found: ArtistItem? = switch artist.source {
        case .catalog:
            data.catalogArtists.first { $0.id == artist.id }
        case .library:
            data.libraryArtists.first { $0.id == artist.id }.flatMap { library in
                data.catalogArtists.first { $0.name == library.name }
            }
        }
        guard let found else { throw MusicDataError.notFound }
        return found
    }

    /// 模拟一次请求：计数、延迟（取消时抛 `.cancelled`）、注入的错误。
    private func beginRequest() async throws {
        requestCount += 1
        do {
            try Task.checkCancellation()
            if latency > .zero {
                try await Task.sleep(for: latency)
            }
        } catch {
            throw MusicDataError.cancelled
        }
        if let failure = pendingFailure {
            pendingFailure = nil
            throw failure
        }
    }

    private static func searchTerm(_ term: String) -> String? {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - 推荐与电台假数据

nonisolated extension MockMusicData {
    /// 推荐货架（由曲库数据派生，确定）：为你推荐（个人电台 + 6 张专辑）、精选歌单（6 个）、电台（4 个，含 1 个直播），
    /// 另有一个空货架，经 `RecommendationShelf.displayable(_:)` 后被丢掉。
    var recommendationShelves: [RecommendationShelf] {
        let stations = [
            Self.station(id: "ra.mock-genre-pop", name: "流行电台"),
            Self.station(id: "ra.mock-genre-rock", name: "摇滚电台"),
            Self.station(id: "ra.mock-genre-jazz", name: "爵士电台"),
            Self.station(id: "ra.mock-live", name: "Mock 直播", isLive: true),
        ]
        return [
            RecommendationShelf(
                id: "mock-rec-for-you",
                title: "为你推荐",
                reason: "根据你最近的播放",
                nextRefreshDate: Self.referenceDate.addingTimeInterval(86_400),
                items: [.station(Self.station(id: "ra.mock-personal", name: "个人电台"))]
                    + catalogAlbums.prefix(6).map(RecommendedItem.album)
            ),
            RecommendationShelf(id: "mock-rec-playlists", title: "精选歌单", items: catalogPlaylists.prefix(6).map(RecommendedItem.playlist)),
            RecommendationShelf(id: "mock-rec-empty", title: "暂无内容", items: []),
            RecommendationShelf(id: "mock-rec-stations", title: "电台", reason: "随时开播，不用挑歌", items: stations.map(RecommendedItem.station)),
        ]
    }

    /// 假电台：封面为渐变占位图，可播放。
    static func station(id: String, name: String, isLive: Bool = false) -> StationItem {
        StationItem(id: id, name: name, artwork: .placeholder(seed: id), isLive: isLive)
    }
}

// MARK: - 曲库取歌假数据（每日推荐用）

nonisolated extension MockMusicData {
    /// `discoverySongs` 里每位艺人的歌曲数。
    static let discoverySongsPerArtist = 3
    /// 排行榜歌曲数。
    static let chartSongCount = 30

    /// 排行榜（确定）：先排每位艺人的第 1 首、再第 2 首……取前 30 首，资料库艺人与曲库新艺人交错。
    var chartSongs: [TrackItem] {
        let perArtist = Self.discoverySongsPerArtist
        let order = (0 ..< perArtist).flatMap { stride(from: $0, to: discoverySongs.count, by: perArtist) }
        return order.prefix(Self.chartSongCount).map { discoverySongs[$0] }
    }

    /// 曲库里不在资料库的歌（共 60 首，按艺人排列）。确定生成、不用随机数，不影响其余数据：
    /// 资料库第 1、3、…、19 位艺人（10 位）各 3 首新歌，加 10 位资料库里没有的曲库艺人（`MockNames.catalogArtists` 前 10 位，
    /// 相似艺人能推荐到他们）各 3 首。标题取自单独的词表（词头与资料库歌曲不同，不会重名），ISRC 前缀 CNMMD（不与资料库共用），
    /// 曲库 ID 从 1700002001 起；每位艺人一张新专辑，流派为艺人的流派 + "音乐"；没有播放次数、加入 / 播放日期。
    static func makeDiscoverySongs(libraryArtists: [ArtistItem], catalogArtists: [ArtistItem]) -> [TrackItem] {
        let familiar = stride(from: 0, to: min(20, libraryArtists.count), by: 2).map { libraryArtists[$0] }
        let libraryNames = Set(libraryArtists.map(\.name))
        let newcomerNames = Set(MockNames.catalogArtists.prefix(10))
        let newcomers = catalogArtists.filter { newcomerNames.contains($0.name) && !libraryNames.contains($0.name) }
        var songs: [TrackItem] = []
        for (artistIndex, artist) in (familiar + newcomers).enumerated() {
            let albumTitle = discoveryAlbumTitles[artistIndex % discoveryAlbumTitles.count]
            let artwork = ArtworkSource.placeholder(seed: "mock-discovery-album-\(artistIndex + 1)")
            let genre = artist.genreNames.first ?? MockNames.genres[0]
            for _ in 0 ..< discoverySongsPerArtist {
                let index = songs.count
                let id = String(1_700_002_001 + index)
                guard let ref = TrackRef(catalogId: id, isrc: "CNMMD\(20 + index % 7)\(pad(index + 1, 5))") else { continue }
                songs.append(TrackItem(
                    id: id,
                    ref: ref,
                    title: discoveryTitle(index),
                    artistName: artist.name,
                    albumTitle: albumTitle,
                    duration: TimeInterval(150 + index * 37 % 180),
                    artwork: artwork,
                    genreNames: [genre, MockNames.allMusicGenre],
                    releaseDate: referenceDate - 86_400 * Double(7 + index * 11),
                    source: .catalog
                ))
            }
        }
        return songs
    }

    /// 第 `index` 首的标题：偶数用中文、奇数用英文，各 30 个互不相同。
    private static func discoveryTitle(_ index: Int) -> String {
        let number = index / 2
        let head = number % 10
        let tail = (number + number / 10) % 10
        return index.isMultiple(of: 2)
            ? discoveryZhHeads[head] + discoveryZhTails[tail]
            : discoveryEnHeads[head] + " " + discoveryEnTails[tail]
    }

    private static let discoveryZhHeads = ["晨光", "潮汐", "萤火", "雪国", "长街", "归途", "花火", "极光", "林荫", "雨季"]
    private static let discoveryZhTails = ["序章", "来电", "航线", "长信", "微光", "旋律", "晚风", "边境", "归来", "手记"]
    private static let discoveryEnHeads = ["Ivory", "Hollow", "Scarlet", "Gentle", "Restless", "Marble", "Copper", "Lucid", "Woven", "Hidden"]
    private static let discoveryEnTails = ["Parade", "Motel", "Orbit", "Season", "Mirror", "Ritual", "Meadow", "Voyage", "Postcard", "Compass"]
    private static let discoveryAlbumTitles = [
        "新的一页", "Open Water", "远行记", "Night Market", "潮间带", "Paper Moons", "夜行动物", "Slow Burn", "第二季", "Undertow",
        "小城故事集", "Bright Side", "风向", "Far Shore", "无声处", "Late Bloom", "光与影", "Soft Focus", "回声谷", "Long Way Round",
    ]
}
#endif

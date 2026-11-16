import Foundation
import MusicMateCore

/// 音乐数据入口（视图层只经它取曲库与资料库数据）。实时实现 `MusicKitRepository`，调试用 `MockMusicRepository`。
///
/// - 所有方法 `async throws`，抛出的错误总是 ``MusicDataError``；
/// - 支持 Task 取消：调用方取消后抛 ``MusicDataError/cancelled``，不会返回部分结果；
/// - 耗时转换在后台完成，不阻塞主线程；
/// - 搜索输入防抖（300 ms）由调用方（搜索界面）负责。
@MainActor
protocol MusicRepository: AnyObject {
    /// 搜索 Apple Music 曲库。歌曲按 `offset` / `limit` 分页（`limit` 上限 25）；
    /// `offset > 0` 时只返回歌曲。`term` 去掉首尾空白后为空时返回空结果。
    func searchCatalog(term: String, offset: Int, limit: Int) async throws -> SearchResults

    /// 搜索用户资料库，每类最多 `limit` 条；不分页（`songsNextOffset` 恒为 nil）。
    func searchLibrary(term: String, limit: Int) async throws -> SearchResults

    /// 资料库歌曲分页（排序、文本 / 流派筛选）。
    func librarySongs(_ query: LibraryQuery) async throws -> Page<TrackItem>

    /// 资料库专辑分页。不支持的排序（播放次数）退回按标题。
    func libraryAlbums(_ query: LibraryQuery) async throws -> Page<AlbumItem>

    /// 资料库艺人分页。只支持按名称、加入时间排序。
    func libraryArtists(_ query: LibraryQuery) async throws -> Page<ArtistItem>

    /// 资料库歌单分页。忽略流派筛选。
    func libraryPlaylists(_ query: LibraryQuery) async throws -> Page<PlaylistItem>

    /// 专辑全部曲目（按专辑顺序；只含歌曲，不含音乐视频）。专辑不存在时抛 `.notFound`。
    func albumTracks(_ album: AlbumItem) async throws -> [TrackItem]

    /// 歌单全部曲目（按歌单顺序；只含歌曲）。歌单不存在时抛 `.notFound`。
    func playlistTracks(_ playlist: PlaylistItem) async throws -> [TrackItem]

    /// 艺人详情：热门歌曲与专辑。艺人不存在时抛 `.notFound`。
    func artistDetail(_ artist: ArtistItem) async throws -> ArtistDetail

    /// 最近播放的歌曲，新的在前，最多 `limit` 首（上限 30）。
    func recentlyPlayed(limit: Int) async throws -> [TrackItem]

    /// 按 `TrackRef` 批量解析（冷启动恢复队列用）。结果与输入一一对应、顺序相同，解析不到的位置为 nil。
    /// 每个引用依次尝试 libraryId → catalogId → isrc。
    func resolveTracks(_ refs: [TrackRef]) async throws -> [TrackItem?]

    // MARK: 推荐与电台（1.2，FR-REC-02）

    /// Apple Music 的个人推荐，按 Apple Music 给出的顺序；货架里只有专辑、歌单、电台（都来自曲库），
    /// 经 `RecommendationShelf.displayable(_:)` 整理（去重、丢掉空货架）。没有推荐时返回空数组——
    /// 响应不说明原因（新账户、未订阅、所在地区不提供等都可能）。
    func personalRecommendations() async throws -> [RecommendationShelf]

    /// 相似艺人（来自曲库，按 Apple Music 给出的顺序）。资料库艺人先换成对应的曲库艺人，换不到时返回空数组。
    /// 艺人不存在时抛 `.notFound`。
    func similarArtists(_ artist: ArtistItem) async throws -> [ArtistItem]

    /// 艺人电台；没有电台、或资料库艺人换不到曲库艺人时返回 nil。艺人不存在时抛 `.notFound`。
    func artistStation(_ artist: ArtistItem) async throws -> StationItem?

    /// 以这首歌为起点的电台；没有电台、或资料库歌曲没有曲库版本（按曲库 ID、ISRC 都找不到）时返回 nil。
    /// 曲库歌曲不存在时抛 `.notFound`。
    func trackStation(_ track: TrackItem) async throws -> StationItem?

    // MARK: 曲库取歌（每日推荐用）
    //
    // 四个方法的结果都按 `TrackItem.id` 去重（保留先出现的，顺序不变），最多 `limit` 首（夹在 1...`CatalogSongFetch.maxLimit`）。
    // 得到的是曲库歌曲：ref 为 catalogId + isrc，libraryId 为 nil；是否已在资料库里由调用方按 ref 比对。
    // 转成 Core 的 `RuleTrack` 用 `TrackItem.ruleTrack`。

    /// 曲库里这位艺人的热门歌曲：按名字搜曲库艺人，标准化后（`CatalogSongFetch.artistKey`）同名的优先，否则取第一个结果，
    /// 再取它的热门歌曲（Apple Music 的 topSongs）。名字去掉首尾空白后为空（不发请求）或搜不到艺人时返回空数组。
    func catalogTopSongs(forArtistNamed name: String, limit: Int) async throws -> [TrackItem]

    /// 曲库排行榜歌曲（最常播放，所在地区的榜单），按榜单顺序。
    func catalogChartSongs(limit: Int) async throws -> [TrackItem]

    /// 按词搜曲库歌曲（与 `searchCatalog` 同一实现，只搜歌曲、按页取到 `limit`）。词去掉首尾空白后为空时返回空数组，不发请求。
    func catalogSongs(matching term: String, limit: Int) async throws -> [TrackItem]

    /// 把推荐里的专辑 / 歌单展开为歌曲（按专辑 / 歌单顺序，只含歌曲）；电台没有固定曲目，返回空数组（不发请求）。
    /// 专辑 / 歌单不存在时抛 `.notFound`。
    func songs(in item: RecommendedItem, limit: Int) async throws -> [TrackItem]

    // MARK: 曲目 → 专辑 / 艺人（正在播放页点歌名、艺人名）
    //
    // 引擎认不出来源的占位条目（`TrackItem.isPlaybackPlaceholder`）直接返回 nil / 空数组，不发请求。

    /// 这首歌所在的专辑：先取歌曲的专辑关系（资料库歌曲 → 资料库专辑，曲库歌曲 → 曲库专辑），取不到再按“专辑名 + 艺人名”
    /// 搜曲库（`CatalogSongFetch.bestAlbum`，专辑名对不上不凑数）；都没有返回 nil。
    func album(containing track: TrackItem) async throws -> AlbumItem?

    /// 这首歌的艺人（按署名顺序，可能多位）：优先曲库艺人（艺人页的热门歌、专辑来自曲库）——资料库艺人按名字换成曲库里
    /// 同名的艺人，换不到保留资料库艺人；关系取不到时按署名（`CatalogSongFetch.artistCredits`）找同名艺人。都没有返回空数组。
    func artists(of track: TrackItem) async throws -> [ArtistItem]
}

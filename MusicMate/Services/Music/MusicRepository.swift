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
}

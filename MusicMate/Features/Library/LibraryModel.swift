import Foundation
import Observation

/// 资料库列表的加载状态。
nonisolated enum LibraryPhase: Hashable, Sendable {
    /// 还没加载过（该种类还没显示过，或刚换了数据仓库）。
    case idle
    /// 正在加载第一页。
    case loading
    /// 有内容（可能还有下一页）。
    case loaded
    /// 没有内容（资料库为空，或筛选后无结果）。
    case empty
    /// 第一页加载失败，可重试（`retry()`）。调用方取消不会进入此状态。
    case failed(MusicDataError)
}

/// 资料库分页的常量与纯函数。
nonisolated enum LibraryPaging {
    /// 每页条数（PRD 13：滚动列表懒加载，每页 100）。
    static let pageSize = LibraryQuery.defaultLimit
    /// 滚到最后几条以内时预取下一页。
    static let prefetchDistance = 10
    /// 文本筛选的防抖时间。
    static let filterDebounce: Duration = .milliseconds(300)

    /// 下一页的 offset：本页为空、没有下一页、或 offset 没有前进时视为末页（防止无限请求）。
    static func nextOffset(itemCount: Int, reported: Int?, requestedOffset: Int) -> Int? {
        guard itemCount > 0, let reported, reported > requestedOffset else { return nil }
        return reported
    }
}

extension LibraryContentKind {
    /// 顶部切换的顺序：歌单在最前，其后是歌曲、专辑、艺人。
    nonisolated static let displayOrder: [LibraryContentKind] = [.playlists, .songs, .albums, .artists]

    /// 顶部切换用的名称。
    nonisolated var displayName: String {
        switch self {
        case .songs: String(localized: "歌曲")
        case .albums: String(localized: "专辑")
        case .artists: String(localized: "艺人")
        case .playlists: String(localized: "歌单")
        }
    }
}

extension LibrarySort {
    /// 排序菜单里的名称。
    nonisolated var displayName: String {
        switch self {
        case .title: String(localized: "名称")
        case .dateAdded: String(localized: "加入时间")
        case .lastPlayed: String(localized: "最近播放")
        case .playCount: String(localized: "播放次数")
        }
    }

    /// 切换到该排序时的默认方向：名称从 A 到 Z；时间、次数从新到旧 / 从多到少。
    nonisolated var defaultAscending: Bool { self == .title }

    /// 排序方向的名称（比“升序 / 降序”直观）。
    nonisolated func directionName(ascending: Bool) -> String {
        switch self {
        case .title: ascending ? String(localized: "A 到 Z") : String(localized: "Z 到 A")
        case .dateAdded, .lastPlayed: ascending ? String(localized: "最早的在前") : String(localized: "最近的在前")
        case .playCount: ascending ? String(localized: "最少的在前") : String(localized: "最多的在前")
        }
    }
}

/// 从已加载歌曲汇总候选流派（MusicKit 没有“列出资料库流派”的接口）。
nonisolated struct LibraryGenreTally: Hashable, Sendable {
    private(set) var counts: [String: Int] = [:]

    /// 记一首歌的流派：去掉首尾空白，空名忽略，同一首歌里重复的只记一次。
    mutating func add(_ genreNames: [String]) {
        var seen = Set<String>()
        for raw in genreNames {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(name).inserted else { continue }
            counts[name, default: 0] += 1
        }
    }

    /// 候选流派：出现次数从多到少，次数相同按名称。
    var ranked: [String] {
        counts.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            switch lhs.key.localizedStandardCompare(rhs.key) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return lhs.key < rhs.key
            }
        }
        .map(\.key)
    }
}

/// 一类资料库内容（歌曲 / 专辑 / 艺人 / 歌单）的分页列表（可单测，不依赖 SwiftUI）。1.0 只读。
///
/// - 每页 `pageSize` 条（默认 100）；`loadMoreIfNeeded(after:)` 在滚到最后 `prefetchDistance` 条以内时加载下一页，
///   加载中不重复请求，末页（`nextOffset == nil`）停止。
/// - 排序只接受该种类支持的项（`LibrarySort.supported(for:)`）；切换排序、方向、筛选都会重置分页、
///   取消进行中的请求，过期结果丢弃。
/// - 文本筛选有防抖（默认 300 ms）；流派筛选只给歌曲（`genres` 非 nil），候选流派从已加载歌曲的 `genreNames` 累积汇总，
///   选中某个流派后其他候选仍保留。
/// - 网络请求、MusicKit 转换都在数据层（后台）完成，这里只在主线程拼接结果。
@MainActor
@Observable
final class LibraryListModel<Item: Identifiable & Sendable> {
    typealias Fetch = @MainActor (any MusicRepository, LibraryQuery) async throws -> Page<Item>

    let kind: LibraryContentKind
    let pageSize: Int

    private(set) var phase: LibraryPhase = .idle
    private(set) var items: [Item] = []
    /// 下一页的 offset；nil 表示已到末页（或还没加载）。
    private(set) var nextOffset: Int?
    private(set) var isLoadingMore = false
    /// 加载下一页失败（已加载的内容保留；`retry()` 重试）。
    private(set) var loadMoreError: MusicDataError?
    private(set) var sort: LibrarySort = .title
    private(set) var ascending = true
    /// 当前生效的筛选文本（已去掉首尾空白；nil 为不筛选）。
    private(set) var activeFilterText: String?
    /// 当前流派筛选（只用于歌曲）。
    private(set) var genre: String?
    /// 流派筛选标签的候选（只用于歌曲）。
    private(set) var genreOptions: [String] = []

    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private let genresOf: ((Item) -> [String])?
    @ObservationIgnored private var repository: (any MusicRepository)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadMoreTask: Task<Void, Never>?
    @ObservationIgnored private var filterTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// 内容可能已过期，下次 `loadIfNeeded()` 时重新加载（见 `markStale()`）。
    @ObservationIgnored private var isStale = false
    @ObservationIgnored private var loadedIDs = Set<Item.ID>()
    @ObservationIgnored private var genreTally = LibraryGenreTally()
    @ObservationIgnored private var talliedIDs = Set<Item.ID>()

    init(
        kind: LibraryContentKind,
        repository: (any MusicRepository)? = nil,
        pageSize: Int = LibraryPaging.pageSize,
        debounce: Duration = LibraryPaging.filterDebounce,
        genres: ((Item) -> [String])? = nil,
        fetch: @escaping Fetch
    ) {
        self.kind = kind
        self.repository = repository
        self.pageSize = max(1, pageSize)
        self.debounce = debounce
        self.genresOf = genres
        self.fetch = fetch
    }

    /// 该种类可选的排序（歌曲四种；专辑、歌单三种；艺人两种）。
    var supportedSorts: [LibrarySort] { LibrarySort.supported(for: kind) }
    var supportsGenreFilter: Bool { genresOf != nil }
    var hasMore: Bool { nextOffset != nil }
    var isFiltered: Bool { activeFilterText != nil || genre != nil }
    var canLoadMore: Bool { phase == .loaded && nextOffset != nil && !isLoadingMore }

    /// 当前条件下第一页的查询。
    var query: LibraryQuery {
        LibraryQuery(sort: sort, ascending: ascending, filterText: activeFilterText, genre: genre, offset: 0, limit: pageSize)
    }

    // MARK: 命令

    /// 换数据仓库（视图出现、调试面板切换假数据 / 真实数据）：同一个仓库不动；换了就丢掉已加载内容、流派候选与流派筛选，
    /// 回到 `.idle`，等 `loadIfNeeded()` 再加载（不在后台给没显示的列表发请求）。
    func setRepository(_ repository: any MusicRepository) {
        if let current = self.repository, current === repository { return }
        self.repository = repository
        cancelInFlight()
        resetPages()
        genre = nil
        genreTally = LibraryGenreTally()
        talliedIDs.removeAll()
        genreOptions = []
        phase = .idle
    }

    /// 列表显示时调用：还没加载过、或上次失败时加载第一页；已加载的不重复请求。
    func loadIfNeeded() {
        switch phase {
        case .idle, .failed:
            startLoad()
        case .loaded, .empty:
            // 内容可能已过期（`markStale()`）：保留现有内容，在后台重新取第一页。
            guard isStale, refreshTask == nil else { break }
            refreshTask = Task { [weak self] in
                await self?.refresh()
                self?.refreshTask = nil
            }
        case .loading:
            break
        }
    }

    /// 标记内容可能已过期（资料库在别处被改动，例如本 App 新建了歌单）：下次 `loadIfNeeded()` 时重新加载。
    /// 还没加载过的列表不用标记（加载时取到的就是最新的）。
    func markStale() {
        switch phase {
        case .loaded, .empty, .loading: isStale = true
        case .idle, .failed: break
        }
    }

    /// 下拉刷新：按当前排序与筛选重新取第一页。刷新期间保留现有内容，成功后整体替换（已加载的后续页丢弃，滚动时再取）；
    /// 失败或被取消时保留现有内容（原本没有内容时显示失败）。首次加载还在进行时只等它完成。
    func refresh() async {
        guard let repository else { return }
        if phase == .loading {
            await loadTask?.value
            guard isStale, phase != .loading else { return }
        }
        cancelInFlight()
        isLoadingMore = false
        loadMoreError = nil
        isStale = false
        let generation = self.generation
        let query = self.query
        do {
            let page = try await fetch(repository, query)
            guard generation == self.generation else { return }
            loadedIDs.removeAll()
            let fresh = page.items.filter { loadedIDs.insert($0.id).inserted }
            items = fresh
            nextOffset = LibraryPaging.nextOffset(itemCount: page.items.count, reported: page.nextOffset, requestedOffset: query.clampedOffset)
            absorbGenres(from: fresh)
            phase = fresh.isEmpty ? .empty : .loaded
        } catch {
            guard generation == self.generation else { return }
            if let failure = MusicDataError.reportable(error) {
                if items.isEmpty { phase = .failed(failure) }
            } else {
                // 被取消（例如下拉刷新的手势结束）：没刷新成，下次显示时再试。
                isStale = true
            }
        }
    }

    /// 重新加载第一页（保留排序与筛选）。
    func reload() {
        startLoad()
    }

    /// 失败后重试：第一页失败就重新加载，下一页失败就重试下一页。
    func retry() {
        if case .failed = phase {
            startLoad()
        } else if loadMoreError != nil {
            loadMore()
        }
    }

    /// 切换排序（该种类不支持的忽略），方向回到该排序的默认值；重置分页。
    func setSort(_ newSort: LibrarySort) {
        guard newSort.isSupported(for: kind), newSort != sort else { return }
        sort = newSort
        ascending = newSort.defaultAscending
        restart()
    }

    /// 切换排序方向；重置分页。
    func setAscending(_ value: Bool) {
        guard value != ascending else { return }
        ascending = value
        restart()
    }

    /// 文本筛选：去掉首尾空白后与当前生效的相同则不动（取消等待中的防抖）；否则防抖结束后重置分页重新加载，
    /// `immediately` 或列表还没显示过时立即生效。
    func setFilterText(_ text: String, immediately: Bool = false) {
        let normalized = LibraryQuery(filterText: text).normalizedFilterText
        filterTask?.cancel()
        filterTask = nil
        guard normalized != activeFilterText else { return }
        guard !immediately, debounce > .zero, phase != .idle else {
            activeFilterText = normalized
            restart()
            return
        }
        let delay = debounce
        filterTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.filterTask = nil
            self.activeFilterText = normalized
            self.restart()
        }
    }

    /// 流派筛选（只用于歌曲；nil 为全部）；重置分页。
    func setGenre(_ newGenre: String?) {
        guard supportsGenreFilter else { return }
        let normalized = LibraryQuery(genre: newGenre).normalizedGenre
        guard normalized != genre else { return }
        genre = normalized
        restart()
    }

    /// 某一条显示出来时调用：它在最后 `prefetchDistance` 条以内就加载下一页。
    /// 加载中、下一页失败后（等用户点重试）、末页都不发请求。
    func loadMoreIfNeeded(after id: Item.ID) {
        guard canLoadMore, loadMoreError == nil else { return }
        guard items.suffix(LibraryPaging.prefetchDistance).contains(where: { $0.id == id }) else { return }
        loadMore()
    }

    /// 加载下一页，拼到 `items` 后面（按 id 去重）。失败写 `loadMoreError`。
    func loadMore() {
        guard canLoadMore, repository != nil, let offset = nextOffset else { return }
        isLoadingMore = true
        loadMoreError = nil
        let generation = self.generation
        let query = self.query.page(at: offset)
        loadMoreTask = Task { [weak self] in
            await self?.performLoadMore(query, generation: generation)
        }
    }

    /// 单测用：等防抖、第一页、下一页的请求结束。
    func waitUntilIdle() async {
        await filterTask?.value
        await loadTask?.value
        await loadMoreTask?.value
        await refreshTask?.value
    }

    // MARK: 内部

    /// 条件变了：没显示过的列表只记下条件，显示过的立即重新加载。
    private func restart() {
        guard phase != .idle else { return }
        startLoad()
    }

    private func startLoad() {
        cancelInFlight()
        resetPages()
        guard repository != nil else {
            phase = .idle
            return
        }
        phase = .loading
        let generation = self.generation
        let query = self.query
        loadTask = Task { [weak self] in
            await self?.performLoad(query, generation: generation)
        }
    }

    private func cancelInFlight() {
        generation += 1
        loadTask?.cancel()
        loadTask = nil
        loadMoreTask?.cancel()
        loadMoreTask = nil
    }

    private func resetPages() {
        isStale = false
        items = []
        loadedIDs.removeAll()
        nextOffset = nil
        isLoadingMore = false
        loadMoreError = nil
    }

    private func performLoad(_ query: LibraryQuery, generation: Int) async {
        guard let repository else { return }
        do {
            let page = try await fetch(repository, query)
            guard generation == self.generation else { return }
            let fresh = page.items.filter { loadedIDs.insert($0.id).inserted }
            items = fresh
            nextOffset = LibraryPaging.nextOffset(itemCount: page.items.count, reported: page.nextOffset, requestedOffset: query.clampedOffset)
            absorbGenres(from: fresh)
            phase = fresh.isEmpty ? .empty : .loaded
        } catch {
            guard generation == self.generation else { return }
            if let failure = MusicDataError.reportable(error) {
                phase = .failed(failure)
            } else {
                // 不是本模型取消的（例如数据层自己取消）：回到未加载，下次显示时再加载。
                phase = .idle
            }
        }
    }

    private func performLoadMore(_ query: LibraryQuery, generation: Int) async {
        guard let repository else {
            isLoadingMore = false
            return
        }
        do {
            let page = try await fetch(repository, query)
            guard generation == self.generation else { return }
            let fresh = page.items.filter { loadedIDs.insert($0.id).inserted }
            items.append(contentsOf: fresh)
            nextOffset = LibraryPaging.nextOffset(itemCount: page.items.count, reported: page.nextOffset, requestedOffset: query.clampedOffset)
            absorbGenres(from: fresh)
            isLoadingMore = false
        } catch {
            guard generation == self.generation else { return }
            isLoadingMore = false
            loadMoreError = MusicDataError.reportable(error)
        }
    }

    private func absorbGenres(from newItems: [Item]) {
        guard let genresOf else { return }
        var changed = false
        for item in newItems where talliedIDs.insert(item.id).inserted {
            genreTally.add(genresOf(item))
            changed = true
        }
        if changed { genreOptions = genreTally.ranked }
    }
}

/// 让 `LibraryModel` 不关心条目类型地操作四个列表。
@MainActor
protocol LibraryListControlling: AnyObject {
    func setRepository(_ repository: any MusicRepository)
    func setFilterText(_ text: String, immediately: Bool)
    func loadIfNeeded()
}

extension LibraryListModel: LibraryListControlling {}

/// 资料库页的状态（可单测）：当前内容种类、共用的筛选文本，以及四个分页列表（各自保留排序、流派与已加载的页）。
/// 筛选文本只作用于当前显示的列表，切换种类时带过去。
@MainActor
@Observable
final class LibraryModel {
    let songs: LibraryListModel<TrackItem>
    let albums: LibraryListModel<AlbumItem>
    let artists: LibraryListModel<ArtistItem>
    let playlists: LibraryListModel<PlaylistItem>

    /// 默认先显示歌单（用户反馈：打开资料库先看到歌单，可以直接播放）。
    private var storedKind: LibraryContentKind = .playlists
    private var storedFilterText = ""
    @ObservationIgnored private var isActive = false

    init(
        repository: (any MusicRepository)? = nil,
        pageSize: Int = LibraryPaging.pageSize,
        debounce: Duration = LibraryPaging.filterDebounce
    ) {
        songs = LibraryListModel(kind: .songs, repository: repository, pageSize: pageSize, debounce: debounce, genres: { $0.genreNames }) {
            try await $0.librarySongs($1)
        }
        albums = LibraryListModel(kind: .albums, repository: repository, pageSize: pageSize, debounce: debounce) {
            try await $0.libraryAlbums($1)
        }
        artists = LibraryListModel(kind: .artists, repository: repository, pageSize: pageSize, debounce: debounce) {
            try await $0.libraryArtists($1)
        }
        playlists = LibraryListModel(kind: .playlists, repository: repository, pageSize: pageSize, debounce: debounce) {
            try await $0.libraryPlaylists($1)
        }
    }

    /// 当前显示的种类；页面已显示时切换会加载该种类（已加载过的不重复请求）。
    var selectedKind: LibraryContentKind {
        get { storedKind }
        set {
            guard newValue != storedKind else { return }
            storedKind = newValue
            if isActive { activateSelected() }
        }
    }

    /// 搜索框文字：过滤当前列表（防抖）。
    var filterText: String {
        get { storedFilterText }
        set {
            storedFilterText = newValue
            list(for: storedKind).setFilterText(newValue, immediately: false)
        }
    }

    /// 页面出现时调用：加载当前种类。
    func activate() {
        isActive = true
        activateSelected()
    }

    /// 视图出现、调试面板切换数据仓库时调用；换了仓库的列表回到未加载，当前种类立即重新加载。
    func setRepository(_ repository: any MusicRepository) {
        for kind in LibraryContentKind.allCases {
            list(for: kind).setRepository(repository)
        }
        if isActive { activateSelected() }
    }

    /// 本 App 写入了资料库的歌单（新建歌单、加歌）之后调用：歌单列表标记为已过期，正在显示时立即在后台重新加载。
    func playlistsDidChange() {
        playlists.markStale()
        if isActive, storedKind == .playlists { playlists.loadIfNeeded() }
    }

    func list(for kind: LibraryContentKind) -> any LibraryListControlling {
        switch kind {
        case .songs: songs
        case .albums: albums
        case .artists: artists
        case .playlists: playlists
        }
    }

    private func activateSelected() {
        let list = list(for: storedKind)
        list.setFilterText(storedFilterText, immediately: true)
        list.loadIfNeeded()
    }
}

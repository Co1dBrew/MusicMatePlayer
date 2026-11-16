import Foundation
import MusicMateCore
import Observation

/// 搜索范围（PRD 4 节“搜索”）。
nonisolated enum SearchScope: String, CaseIterable, Identifiable, Hashable, Sendable {
    /// Apple Music 曲库（歌曲分页）。
    case catalog
    /// 用户资料库（不分页）。
    case library

    var id: Self { self }

    var title: String {
        switch self {
        case .catalog: String(localized: "Apple Music 曲库")
        case .library: String(localized: "我的资料库")
        }
    }
}

/// 搜索页状态。`results` 只在 `.results` / `.empty` 时有意义。
nonisolated enum SearchPhase: Hashable, Sendable {
    /// 没有搜索词（或正在等待防抖结束的第一次输入）。
    case idle
    /// 第一页请求中。
    case loading
    /// 有结果。
    case results
    /// 搜索完成但没有任何结果（不伪造数据）。
    case empty
    /// 失败，可重试（`retry()`）。调用方取消不会进入此状态。
    case failed(MusicDataError)
}

extension MusicDataError {
    /// 需要提示给用户的错误：调用方已取消（`.cancelled` / `CancellationError`）时为 nil，界面不提示。
    nonisolated static func reportable(_ error: any Error) -> MusicDataError? {
        if error is CancellationError { return nil }
        let failure = error as? MusicDataError ?? .unknown("unexpected")
        return failure == .cancelled ? nil : failure
    }
}

/// 搜索页的状态与逻辑（可单测，不依赖 SwiftUI）。
///
/// - 输入防抖（默认 300 ms，数据层不做）；新输入、切换范围都会取消旧请求（含加载更多），过期的结果丢弃。
/// - 切换范围、`submit()`（键盘“搜索”）、`retry()` 不等防抖。
/// - 曲库歌曲分页：`loadMore()` 把下一页拼到 `results.songs` 后面（按 id 去重）。资料库搜索不分页。
/// - 内存缓存最近 `cacheCapacity` 次查询（范围 + 搜索词）的结果（含已加载的分页）；失败不缓存；换数据仓库时清空。
/// - 搜索记录（`SearchHistoryStore`，开关关闭时它自己不写）：用户明确提交（`submit()`，含自然语言选曲转来的词、点“最近搜索”）
///   时记搜索词，不是每次按键；从结果播放歌曲（`didPlay`）、打开专辑 / 艺人 / 歌单（`didOpen`）时记到当前词上。
@MainActor
@Observable
final class SearchModel {
    nonisolated static let defaultDebounce: Duration = .milliseconds(300)
    nonisolated static let catalogPageSize = 25
    nonisolated static let libraryLimit = 100
    nonisolated static let defaultCacheCapacity = 20

    /// 缓存键：范围 + 去掉首尾空白的搜索词。
    nonisolated struct CacheKey: Hashable, Sendable {
        var scope: SearchScope
        var term: String
    }

    private(set) var phase: SearchPhase = .idle
    private(set) var results: SearchResults = .empty
    /// 正在显示（或请求中）的范围与搜索词；没有搜索词时为 nil。
    private(set) var activeKey: CacheKey?
    private(set) var isLoadingMore = false
    /// 加载更多失败（不影响已显示的结果）。
    private(set) var loadMoreError: MusicDataError?
    /// 歌曲分组是否展开显示全部（每次新搜索收起）。
    var showsAllSongs = false

    private var storedQuery = ""
    private var storedScope: SearchScope = .catalog

    /// 搜索框文字（绑定 `.searchable`）。改动后防抖再搜索。
    var query: String {
        get { storedQuery }
        set {
            guard newValue != storedQuery else { return }
            storedQuery = newValue
            scheduleSearch(delay: debounce)
        }
    }

    /// 搜索范围。切换后立即搜索（命中缓存则不发请求）。
    var scope: SearchScope {
        get { storedScope }
        set {
            guard newValue != storedScope else { return }
            storedScope = newValue
            scheduleSearch(delay: .zero)
        }
    }

    var activeTerm: String? { activeKey?.term }

    /// 曲库搜索还有下一页歌曲。
    var canLoadMore: Bool {
        phase == .results && activeKey?.scope == .catalog && results.songsNextOffset != nil && !isLoadingMore
    }

    @ObservationIgnored private var repository: (any MusicRepository)?
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let cacheCapacity: Int
    @ObservationIgnored private var cache: [CacheKey: SearchResults] = [:]
    @ObservationIgnored private var cacheOrder: [CacheKey] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isDebouncing = false
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var loadMoreTask: Task<Void, Never>?
    @ObservationIgnored private var history: SearchHistoryStore?
    /// 防抖等待（单测注入，用来断言哪些操作没有等防抖）。
    @ObservationIgnored private let sleeper: @MainActor (Duration) async throws -> Void

    init(
        repository: (any MusicRepository)? = nil,
        debounce: Duration = SearchModel.defaultDebounce,
        cacheCapacity: Int = SearchModel.defaultCacheCapacity,
        history: SearchHistoryStore? = nil,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.repository = repository
        self.debounce = debounce
        self.cacheCapacity = max(0, cacheCapacity)
        self.history = history
        self.sleeper = sleep
    }

    /// 视图出现时接上搜索记录（`env.searchHistory`）。
    func setHistory(_ history: SearchHistoryStore) {
        self.history = history
    }

    /// 视图出现、或调试面板切换假数据 / 真实数据时调用：换了仓库就清空缓存并重新搜索当前词。
    func setRepository(_ repository: any MusicRepository) {
        if let current = self.repository, current === repository { return }
        self.repository = repository
        cache.removeAll()
        cacheOrder.removeAll()
        if let activeKey { startSearch(activeKey, delay: .zero) }
    }

    /// 键盘“搜索”：记一次搜索词；还在防抖时不再等，立即搜索当前词。
    func submit() {
        guard let activeKey else { return }
        history?.record(query: activeKey.term)
        guard isDebouncing else { return }
        startSearch(activeKey, delay: .zero)
    }

    /// 点了“最近搜索”里的词：填入并提交。
    func searchRecent(_ term: String) {
        query = term
        submit()
    }

    /// 从结果里点按播放了这首歌：记到当前搜索词上。
    func didPlay(_ track: TrackItem) {
        recordSelection(.init(kind: .song, title: track.title, artistName: track.artistName, track: track.ref))
    }

    /// 从结果里打开了专辑 / 艺人 / 歌单详情：记到当前搜索词上（歌单的策划者 Core 不当作艺人）。
    func didOpen(_ route: MusicDetailRoute) {
        switch route {
        case .album(let album): recordSelection(.init(kind: .album, title: album.title, artistName: album.artistName))
        case .artist(let artist): recordSelection(.init(kind: .artist, title: artist.name))
        case .playlist(let playlist): recordSelection(.init(kind: .playlist, title: playlist.name, artistName: playlist.curatorName))
        }
    }

    /// 取走 `router` 的待搜索词（自然语言选曲的“搜索 Apple Music”）并在曲库中立即搜索；没有待搜索词时不动、返回 false。
    /// 先设搜索词再 `submit()`（`submit()` 只在防抖期间生效）；范围不是曲库时，切换范围本身就会立即搜索。
    @discardableResult
    func consumePendingSearch(from router: AppRouter) -> Bool {
        guard let term = router.takePendingSearchQuery() else { return false }
        query = term
        scope = .catalog
        submit()
        return true
    }

    /// 失败后重试当前搜索。
    func retry() {
        guard let activeKey else { return }
        startSearch(activeKey, delay: .zero)
    }

    /// 加载曲库歌曲的下一页（失败写 `loadMoreError`，可再次调用重试）。
    func loadMore() {
        guard canLoadMore, let key = activeKey, let offset = results.songsNextOffset else { return }
        isLoadingMore = true
        loadMoreError = nil
        let generation = self.generation
        loadMoreTask = Task { [weak self] in
            await self?.performLoadMore(key, offset: offset, generation: generation)
        }
    }

    /// 单测用：等进行中的搜索与加载更多结束。
    func waitUntilIdle() async {
        await searchTask?.value
        await loadMoreTask?.value
    }

    nonisolated static func normalizedTerm(_ text: String) -> String? {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? nil : term
    }

    // MARK: 内部

    private func scheduleSearch(delay: Duration) {
        let key = Self.normalizedTerm(storedQuery).map { CacheKey(scope: storedScope, term: $0) }
        guard key != activeKey else { return }
        guard let key else {
            cancelPendingWork()
            generation += 1
            activeKey = nil
            results = .empty
            phase = .idle
            return
        }
        startSearch(key, delay: delay)
    }

    private func startSearch(_ key: CacheKey, delay: Duration) {
        cancelPendingWork()
        generation += 1
        let generation = self.generation
        if activeKey != key { showsAllSongs = false }
        activeKey = key
        isDebouncing = delay > .zero
        let sleeper = self.sleeper
        searchTask = Task { [weak self] in
            if delay > .zero {
                do { try await sleeper(delay) } catch { return }
            }
            guard !Task.isCancelled else { return }
            await self?.perform(key, generation: generation)
        }
    }

    private func recordSelection(_ selection: SearchHistoryEntry.Selection) {
        guard let term = activeTerm else { return }
        history?.recordSelection(selection, forQuery: term)
    }

    private func cancelPendingWork() {
        searchTask?.cancel()
        searchTask = nil
        loadMoreTask?.cancel()
        loadMoreTask = nil
        isLoadingMore = false
        loadMoreError = nil
        isDebouncing = false
    }

    private func perform(_ key: CacheKey, generation: Int) async {
        isDebouncing = false
        if let cached = cachedResults(for: key) {
            show(cached)
            return
        }
        results = .empty
        guard let repository else {
            phase = .failed(.unavailable)
            return
        }
        phase = .loading
        do {
            let found = try await fetch(key, offset: 0, from: repository)
            guard generation == self.generation else { return }
            store(found, for: key)
            show(found)
        } catch {
            guard generation == self.generation, let failure = MusicDataError.reportable(error) else { return }
            phase = .failed(failure)
        }
    }

    private func performLoadMore(_ key: CacheKey, offset: Int, generation: Int) async {
        guard let repository else {
            isLoadingMore = false
            return
        }
        do {
            let page = try await fetch(key, offset: offset, from: repository)
            guard generation == self.generation else { return }
            var merged = results
            var known = Set(merged.songs.map(\.id))
            merged.songs.append(contentsOf: page.songs.filter { known.insert($0.id).inserted })
            merged.songsNextOffset = page.songsNextOffset
            results = merged
            store(merged, for: key)
            isLoadingMore = false
        } catch {
            guard generation == self.generation else { return }
            isLoadingMore = false
            loadMoreError = MusicDataError.reportable(error)
        }
    }

    private func fetch(_ key: CacheKey, offset: Int, from repository: any MusicRepository) async throws -> SearchResults {
        switch key.scope {
        case .catalog:
            try await repository.searchCatalog(term: key.term, offset: offset, limit: Self.catalogPageSize)
        case .library:
            try await repository.searchLibrary(term: key.term, limit: Self.libraryLimit)
        }
    }

    private func show(_ found: SearchResults) {
        results = found
        phase = found.isEmpty ? .empty : .results
    }

    // MARK: 缓存（LRU）

    private func cachedResults(for key: CacheKey) -> SearchResults? {
        guard let found = cache[key] else { return nil }
        touch(key)
        return found
    }

    private func store(_ found: SearchResults, for key: CacheKey) {
        guard cacheCapacity > 0 else { return }
        cache[key] = found
        touch(key)
        while cacheOrder.count > cacheCapacity {
            cache.removeValue(forKey: cacheOrder.removeFirst())
        }
    }

    private func touch(_ key: CacheKey) {
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
    }
}

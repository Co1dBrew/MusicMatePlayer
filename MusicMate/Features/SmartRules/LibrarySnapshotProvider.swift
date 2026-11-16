import Foundation
import MusicMateCore
import Observation

/// 规则求值用的资料库快照：全部资料库歌曲（分页拉取）及对应的求值输入（PRD FR-LIB-02）。
nonisolated struct LibrarySnapshot: Sendable {
    /// 资料库歌曲（按标题排序，与拉取顺序一致）。
    let items: [TrackItem]
    /// 与 `items` 一一对应的求值输入。
    let ruleTracks: [RuleTrack]
    /// 拉取完成的时间。
    let loadedAt: Date
    /// 达到上限后停止拉取：只有前 `items.count` 首参与求值。
    let isTruncated: Bool
    /// 已加载歌曲里出现过的流派（去重，按本地化顺序），供编辑器选择。
    let genres: [String]
    /// 同一批流派按出现次数（含该流派的歌曲数）从多到少，次数相同按本地化顺序；自然语言选曲的流派候选用（取前 40 个）。
    let genresByCount: [String]
    private let itemsByRef: [TrackRef: TrackItem]
    private let itemsByLibraryID: [String: TrackItem]

    init(items: [TrackItem], loadedAt: Date, isTruncated: Bool) {
        let ruleTracks = items.map(Self.ruleTrack(from:))
        var genres: [String] = []
        // 每个流派出现在几首歌里（同一首歌重复列出只算一次）。
        var counts: [String: Int] = [:]
        for item in items {
            var namesInItem = Set<String>()
            for name in item.genreNames {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, namesInItem.insert(trimmed).inserted else { continue }
                if counts[trimmed] == nil { genres.append(trimmed) }
                counts[trimmed, default: 0] += 1
            }
        }
        self.items = items
        self.ruleTracks = ruleTracks
        self.loadedAt = loadedAt
        self.isTruncated = isTruncated
        let byName = genres.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        self.genres = byName
        self.genresByCount = byName.sorted { lhs, rhs in
            let lhsCount = counts[lhs, default: 0], rhsCount = counts[rhs, default: 0]
            return lhsCount != rhsCount ? lhsCount > rhsCount : lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
        self.itemsByRef = Dictionary(zip(ruleTracks.map(\.ref), items), uniquingKeysWith: { first, _ in first })
        self.itemsByLibraryID = Dictionary(
            zip(ruleTracks, items).compactMap { track, item in track.ref.libraryId.map { ($0, item) } },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// 求值结果里的歌曲 → 界面用的 `TrackItem`（保持顺序）。
    func items(for tracks: some Sequence<RuleTrack>) -> [TrackItem] {
        tracks.compactMap { itemsByRef[$0.ref] }
    }

    func item(for ref: TrackRef) -> TrackItem? {
        itemsByRef[ref]
    }

    /// 同一个资料库条目（推荐显示 / 播放用）：ref 带 libraryId 时只按 libraryId 精确取——ref 里其他 ID 过期了也能取到，也不会
    /// 按 catalogId / ISRC 换成别的歌（iTunes Match 匹配上的上传歌曲可能带着另一首曲库歌的 catalogId）；没有 libraryId 时同 `item(for:)`。
    func libraryItem(for ref: TrackRef) -> TrackItem? {
        if let libraryId = ref.libraryId { return itemsByLibraryID[libraryId] }
        return itemsByRef[ref]
    }

    /// TrackItem → RuleTrack（同 `TrackItem.ruleTrack`）：可空字段（播放次数、上次播放、加入时间）保持 nil，即"未知"，不填 0。
    /// 资料库歌曲的 ref 带 libraryId；没有 libraryId 的条目由 `RuleEvaluator` 跳过。
    static func ruleTrack(from item: TrackItem) -> RuleTrack {
        item.ruleTrack
    }
}

/// 资料库快照的提供者（`env.librarySnapshot`，整个进程一份）：每页 100 首分页拉取全部资料库歌曲（上限 20 000 首），
/// 可取消、进度可见（`phase`）；内存缓存带时间戳，同一数据仓库在有效期内直接复用，"刷新"重新拉取。
/// 换数据仓库（调试面板切 Mock）时缓存失效。同时发起的读取共用同一次拉取。
@Observable
final class LibrarySnapshotProvider {
    nonisolated enum Phase: Sendable {
        case idle
        /// 拉取中，已读取 `loadedCount` 首。
        case loading(loadedCount: Int)
        case loaded
        case failed(MusicDataError)
    }

    nonisolated static let defaultPageSize = 100
    nonisolated static let defaultMaximumTrackCount = 20_000
    /// 缓存有效期：超过后下次 `load` 重新拉取。
    nonisolated static let defaultMaximumAge: TimeInterval = 10 * 60

    private(set) var snapshot: LibrarySnapshot?
    private(set) var phase: Phase = .idle

    @ObservationIgnored private let pageSize: Int
    @ObservationIgnored private let maximumTrackCount: Int
    @ObservationIgnored private let maximumAge: TimeInterval
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var snapshotSource: ObjectIdentifier?
    @ObservationIgnored private var task: Task<LibrarySnapshot?, Never>?
    @ObservationIgnored private var taskSource: ObjectIdentifier?
    @ObservationIgnored private var generation = 0

    init(
        pageSize: Int = LibrarySnapshotProvider.defaultPageSize,
        maximumTrackCount: Int = LibrarySnapshotProvider.defaultMaximumTrackCount,
        maximumAge: TimeInterval = LibrarySnapshotProvider.defaultMaximumAge,
        now: @escaping () -> Date = { .now }
    ) {
        self.pageSize = max(1, pageSize)
        self.maximumTrackCount = max(1, maximumTrackCount)
        self.maximumAge = maximumAge
        self.now = now
    }

    var isLoading: Bool {
        if case .loading = phase { true } else { false }
    }

    /// 进度：拉取中为已读取的歌曲数，否则为快照里的歌曲数。
    var loadedCount: Int {
        if case let .loading(count) = phase { count } else { snapshot?.items.count ?? 0 }
    }

    var failure: MusicDataError? {
        if case let .failed(error) = phase { error } else { nil }
    }

    /// 取快照：同一数据仓库且未过期时直接用缓存，否则拉取。失败或取消时返回 nil（原因见 `phase`）。
    func load(from repository: any MusicRepository) async -> LibrarySnapshot? {
        let source = ObjectIdentifier(repository)
        dropSnapshot(ifNotFrom: source)
        if let snapshot, now().timeIntervalSince(snapshot.loadedAt) < maximumAge {
            return snapshot
        }
        return await fetch(from: repository, source: source)
    }

    /// "刷新"：重新拉取（拉取期间旧快照仍可用）。
    func refresh(from repository: any MusicRepository) async -> LibrarySnapshot? {
        let source = ObjectIdentifier(repository)
        dropSnapshot(ifNotFrom: source)
        return await fetch(from: repository, source: source)
    }

    /// 取消进行中的拉取（已有快照时保留）。
    func cancel() {
        task?.cancel()
    }

    private func dropSnapshot(ifNotFrom source: ObjectIdentifier) {
        guard snapshotSource != nil, snapshotSource != source else { return }
        snapshot = nil
        snapshotSource = nil
    }

    private func fetch(from repository: any MusicRepository, source: ObjectIdentifier) async -> LibrarySnapshot? {
        if let task, taskSource == source {
            return await task.value
        }
        task?.cancel()
        generation += 1
        let generation = generation
        let task = Task { await self.run(repository, source: source, generation: generation) }
        self.task = task
        taskSource = source
        let result = await task.value
        if self.generation == generation {
            self.task = nil
            taskSource = nil
        }
        return result
    }

    private func run(_ repository: any MusicRepository, source: ObjectIdentifier, generation: Int) async -> LibrarySnapshot? {
        phase = .loading(loadedCount: 0)
        var items: [TrackItem] = []
        var query = LibraryQuery(sort: .title, ascending: true, limit: pageSize)
        var isTruncated = false
        do {
            while true {
                try Task.checkCancellation()
                let page = try await repository.librarySongs(query)
                guard generation == self.generation else { return nil }
                items.append(contentsOf: page.items)
                if items.count >= maximumTrackCount {
                    isTruncated = items.count > maximumTrackCount || page.hasMore
                    items = Array(items.prefix(maximumTrackCount))
                    phase = .loading(loadedCount: items.count)
                    break
                }
                phase = .loading(loadedCount: items.count)
                guard let next = page.nextOffset, !page.items.isEmpty else { break }
                query.offset = next
            }
        } catch {
            guard generation == self.generation else { return nil }
            let failure: MusicDataError = (error as? MusicDataError)
                ?? (error is CancellationError ? .cancelled : .unknown(String(describing: type(of: error))))
            if failure == .cancelled {
                phase = snapshot == nil ? .idle : .loaded
            } else {
                phase = .failed(failure)
            }
            return nil
        }
        let snapshot = await Self.makeSnapshot(items: items, loadedAt: now(), isTruncated: isTruncated)
        guard generation == self.generation else { return nil }
        self.snapshot = snapshot
        snapshotSource = source
        phase = .loaded
        return snapshot
    }

    /// 映射与建索引在主线程外做（最多 20 000 首）。
    @concurrent
    nonisolated private static func makeSnapshot(items: [TrackItem], loadedAt: Date, isTruncated: Bool) async -> LibrarySnapshot {
        LibrarySnapshot(items: items, loadedAt: loadedAt, isTruncated: isTruncated)
    }
}

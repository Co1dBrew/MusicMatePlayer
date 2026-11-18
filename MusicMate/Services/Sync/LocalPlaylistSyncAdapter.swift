import Foundation
import MusicMateCore

/// 本机歌单（`LocalPlaylistStore`）接入 iCloud 同步（FR-SYNC-01）：每个歌单一条记录 `playlist-<UUID>`，状态是 Core 的
/// `SyncPlaylistState`（名字 LWW、条目按 UUID 合并、删除胜出）。
///
/// - 差分（本机 → 状态）：本机多出的条目 `addEntry`；状态里显示着（`liveEntries`）、本机没有的 `removeEntry`；名字不同 `rename`；
///   顺序不同（拖动排序）时保留最长一段相对顺序不变的条目，其余的 `moveEntry` 到前后两条之间；歌单没了 `delete`。
///   只和 `liveEntries` 比：两边离线加了同一首时被去重藏起来的那条本来就不写回本机，不能当成本机删除。
/// - 写回（状态 → 本机）：`liveEntries` 按显示顺序整份写回（`applySynced(_:)`）；本机已有的条目照旧，新来的按本机资料库对应
///   （PRD R16，见 `entry(from:resolver:)`），上次对不上的再对一次；歌单墓碑 → 本机删除（`removeSynced(id:)`，
///   是快速收藏目标时清空选择）。写回的条目与名字和状态一致，写回引起的通知差分不出变化，不回声。
/// - 快速收藏的选择不在歌单记录里同步。
@MainActor
final class LocalPlaylistSyncAdapter: SyncAdapter {
    typealias State = SyncPlaylistState

    private static let namePrefix = "playlist-"

    static func recordID(_ playlistID: UUID) -> SyncRecordID {
        SyncRecordID(type: .playlist, name: namePrefix + playlistID.uuidString)
    }

    static func playlistID(of id: SyncRecordID) -> UUID? {
        guard id.type == .playlist, id.name.hasPrefix(namePrefix) else { return nil }
        return UUID(uuidString: String(id.name.dropFirst(namePrefix.count)))
    }

    let store: LocalPlaylistStore
    var onChange: (@MainActor (_ ids: Set<SyncRecordID>?) -> Void)?
    var recordType: SyncRecordType { .playlist }

    /// 本机资料库里的歌（对应远端条目用）；拿不到（还没读过资料库、读得不全）时为 nil，远端条目先当作都能播放。
    private let libraryRefs: @MainActor () -> [TrackRef]?

    init(store: LocalPlaylistStore, libraryRefs: @escaping @MainActor () -> [TrackRef]? = { nil }) {
        self.store = store
        self.libraryRefs = libraryRefs
        store.onPlaylistsChange = { [weak self] ids in
            self?.onChange?(Set(ids.map { LocalPlaylistSyncAdapter.recordID($0) }))
        }
    }

    // MARK: SyncAdapter

    func currentRecordIDs() -> Set<SyncRecordID> {
        Set(store.playlists.map { Self.recordID($0.id) })
    }

    /// 已有歌单：名字的修改时间取创建时间，条目取加入时间（`SyncPlaylistState.fromLocal`）。
    func initialPayloads(origin: String) -> [SyncRecordID: State] {
        var states: [SyncRecordID: State] = [:]
        for playlist in store.playlists {
            states[Self.recordID(playlist.id)] = Self.initialState(of: playlist, origin: origin)
        }
        return states
    }

    func updatedPayload(previous: State?, for id: SyncRecordID, now: Date, origin: String) -> State? {
        guard let playlistID = Self.playlistID(of: id) else { return previous }
        let local = store.playlist(id: playlistID)
        guard var state = previous else {
            return local.map { Self.initialState(of: $0, origin: origin) }
        }
        // 删除胜出：写回时本机已经删掉，之后也不会再有这个歌单。
        guard !state.isDeleted else { return state }
        guard let local else {
            state.delete(at: now, origin: origin)
            return state
        }
        if local.name != state.name.value {
            state.rename(to: local.name, at: now, origin: origin)
        }
        let added = local.entries.filter { state.entries[$0.id] == nil }
        if !added.isEmpty {
            state.addEntries(added.map { Self.seed($0) }, origin: origin)
        }
        let localIDs = Set(local.entries.map(\.id))
        for entry in state.liveEntries where !localIDs.contains(entry.id) {
            state.removeEntry(id: entry.id, at: now, origin: origin)
        }
        Self.reorder(&state, toMatch: local.entries.map(\.id), at: now, origin: origin)
        return state
    }

    func merge(_ local: State, _ remote: State) -> State {
        local.merged(with: remote)
    }

    func apply(_ state: State, for id: SyncRecordID) {
        guard let playlistID = Self.playlistID(of: id), state.id == playlistID else { return }
        guard !state.isDeleted else {
            store.removeSynced(id: playlistID)
            return
        }
        let existing = store.playlist(id: playlistID)
        let kept = Dictionary((existing?.entries ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let live = state.liveEntries
        // 有新来的或上次对不上的条目才读本机资料库；读不到时本机已有的条目（含对不上的）照旧。
        let needsLibrary = live.contains { kept[$0.id]?.isUnmatched ?? true }
        let resolver = needsLibrary ? libraryRefs().map { SyncTrackResolver(local: $0) } : nil
        let entries = live.map { item -> LocalPlaylist.Entry in
            if let entry = kept[item.id], !entry.isUnmatched || resolver == nil { return entry }
            return Self.entry(from: item, resolver: resolver)
        }
        store.applySynced(LocalPlaylist(
            id: playlistID,
            name: state.name.value,
            createdAt: existing?.createdAt ?? state.createdAt,
            entries: entries
        ))
    }

    // MARK: 曲目对应与换算

    /// 别的设备上来的条目在本机的样子（PRD R16、FR-SYNC-01“曲目对应”）：
    /// - 按曲库 ID、ISRC 对上本机资料库的歌：用本机的引用（补全对方的 ID），按本机资料库播放；
    /// - 对不上、带着资料库 ID（只在原设备上有意义）：有曲库 ID 就去掉资料库 ID、按曲库播放；没有就保留原样，标为暂不可播放；
    /// - 对不上、本来就只有曲库 ID / ISRC：各设备通用，原样保留；
    /// - 拿不到本机资料库（`resolver` 为 nil）：原样保留，先当作能播放。
    static func entry(from live: SyncPlaylistState.LiveEntry, resolver: SyncTrackResolver?) -> LocalPlaylist.Entry {
        let payload = live.payload
        var ref = payload.ref
        var trackID = payload.trackID
        var unmatched = false
        switch resolver?.resolve(payload.ref) {
        case .matched(let localRef)?:
            ref = localRef.match(payload.ref) == .different ? localRef : localRef.merged(with: payload.ref)
            trackID = localRef.libraryId ?? localRef.catalogId ?? trackID
        case .unmatched? where payload.ref.libraryId != nil:
            if let catalogId = payload.ref.catalogId, let catalogRef = TrackRef(catalogId: catalogId, isrc: payload.ref.isrc) {
                ref = catalogRef
                trackID = catalogId
            } else {
                unmatched = true
            }
        case .unmatched?, nil:
            break
        }
        return LocalPlaylist.Entry(
            id: live.id,
            trackID: trackID,
            ref: ref,
            title: payload.title,
            artistName: payload.artistName,
            albumTitle: payload.albumTitle,
            durationSeconds: payload.durationSeconds,
            artworkURL: payload.artworkURL,
            addedAt: live.addedAt,
            unmatched: unmatched ? true : nil
        )
    }

    static func initialState(of playlist: LocalPlaylist, origin: String) -> State {
        .fromLocal(
            id: playlist.id,
            name: playlist.name,
            createdAt: playlist.createdAt,
            entries: playlist.entries.map { seed($0) },
            origin: origin
        )
    }

    static func seed(_ entry: LocalPlaylist.Entry) -> SyncPlaylistEntrySeed {
        SyncPlaylistEntrySeed(
            id: entry.id,
            payload: SyncTrackPayload(
                trackID: entry.trackID,
                ref: entry.ref,
                title: entry.title,
                artistName: entry.artistName,
                albumTitle: entry.albumTitle,
                durationSeconds: entry.durationSeconds,
                artworkURL: entry.artworkURL
            ),
            addedAt: entry.addedAt
        )
    }

    // MARK: 排序

    /// 本机顺序（拖动排序后）与状态的显示顺序不同时改排序键：保留最长一段相对顺序不变的条目，其余的移到前后两条之间，
    /// 改动的条目最少（另一台设备同时排序时冲突最少）。浮点间隔用尽时整段重排。
    private static func reorder(_ state: inout State, toMatch localOrder: [UUID], at date: Date, origin: String) {
        let live = state.liveEntries
        let positionByID = Dictionary(live.map { ($0.id, $0.position) }, uniquingKeysWith: { first, _ in first })
        let order = localOrder.filter { positionByID[$0] != nil }
        let orderIDs = Set(order)
        guard live.map(\.id).filter({ orderIDs.contains($0) }) != order else { return }

        let positions = order.map { positionByID[$0] ?? 0 }
        let kept = longestIncreasingRun(positions)
        var assigned = positions
        for index in order.indices where !kept.contains(index) {
            let lower: Double? = index > 0 ? assigned[index - 1] : nil
            let upper = ((index + 1)..<order.count).first { kept.contains($0) }.map { assigned[$0] }
            assigned[index] = switch (lower, upper) {
            case let (lower?, upper?): (lower + upper) / 2
            case let (lower?, nil): lower + 1000
            case let (nil, upper?): upper - 1000
            case (nil, nil): 0
            }
        }
        if zip(assigned, assigned.dropFirst()).contains(where: { $0 >= $1 }) {
            let start = positions.min() ?? 0
            assigned = order.indices.map { start + Double($0) * 1000 }
        }
        for (index, id) in order.enumerated() where assigned[index] != positions[index] {
            state.moveEntry(id: id, to: assigned[index], at: date, origin: origin)
        }
    }

    /// `values` 里一个最长严格递增子序列的下标。
    private static func longestIncreasingRun(_ values: [Double]) -> Set<Int> {
        var tails: [Int] = []
        var previous = [Int?](repeating: nil, count: values.count)
        for index in values.indices {
            var low = 0
            var high = tails.count
            while low < high {
                let mid = (low + high) / 2
                if values[tails[mid]] < values[index] {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            previous[index] = low > 0 ? tails[low - 1] : nil
            if low == tails.count {
                tails.append(index)
            } else {
                tails[low] = index
            }
        }
        var result = Set<Int>()
        var cursor = tails.last
        while let index = cursor {
            result.insert(index)
            cursor = previous[index]
        }
        return result
    }
}

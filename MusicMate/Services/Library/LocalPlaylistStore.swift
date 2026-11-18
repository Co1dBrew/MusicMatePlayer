import Foundation
import MusicKit
import MusicMateCore
import Observation

// MARK: - 模型

/// 本机歌单：只存在 MusicMate 里，**不写入 Apple Music 资料库**，“音乐”App 里看不到；开启 iCloud 同步（FR-SYNC-01）后
/// 经用户自己的 iCloud 同步到同一账户的其他设备（`LocalPlaylistSyncAdapter`）。
/// 可以随意增删（资料库歌单的条目 App 删不了，见 `PlaylistWriteGateway`）。
nonisolated struct LocalPlaylist: Codable, Hashable, Identifiable, Sendable {
    /// 歌单里的一首歌：曲目引用 + 显示信息（离线、解析不到时也能显示）。
    nonisolated struct Entry: Codable, Hashable, Identifiable, Sendable {
        var id: UUID
        /// 加入时的 `TrackItem.id`。
        var trackID: String
        var ref: TrackRef
        var title: String
        var artistName: String
        var albumTitle: String?
        var durationSeconds: TimeInterval?
        /// 只保存能直接下载的封面地址。
        var artworkURL: URL?
        /// 加入时间（加入时写当前时间）。
        var addedAt: Date
        /// 从别的设备同步来、在本机资料库里对不上的条目（PRD R16）为 `true`：条目保留，标为暂不可播放
        /// （`track.isPlayable` 为 false，歌曲行照“不可播放”置灰）；再收到这个歌单的同步时重新对应。
        /// 本机加入的条目与旧文件没有这个字段（nil）。
        var unmatched: Bool?

        /// 暂不可播放（见 `unmatched`）。
        var isUnmatched: Bool { unmatched == true }

        /// 播放、显示用的曲目（交给播放器后由引擎按 `ref` 解析）。
        var track: TrackItem {
            TrackItem(
                id: trackID,
                ref: ref,
                title: title,
                artistName: artistName,
                albumTitle: albumTitle,
                duration: durationSeconds,
                artwork: artworkURL.map { .url($0) },
                isPlayable: !isUnmatched,
                source: ref.libraryId != nil ? .library : .catalog
            )
        }
    }

    var id: UUID
    var name: String
    var createdAt: Date
    /// 最近加入的在前。
    var entries: [Entry] = []

    var tracks: [TrackItem] { entries.map(\.track) }

    func contains(_ ref: TrackRef) -> Bool {
        entries.contains { $0.ref.match(ref) == .same }
    }
}

nonisolated enum LocalPlaylistError: Error, Hashable, Sendable, LocalizedError {
    /// 名称为空。
    case emptyName
    /// 名称超过 `LocalPlaylistStore.maxNameLength`。
    case nameTooLong
    /// 歌单已不存在。
    case notFound
    /// 这首歌没有可保存的标识（电台推送的曲目等）。
    case trackNotSavable
    /// 写入磁盘失败（关联值只含错误码）。
    case saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyName: String(localized: "请输入歌单名称。")
        case .nameTooLong: String(localized: "歌单名称最多 \(LocalPlaylistStore.maxNameLength) 个字。")
        case .notFound: String(localized: "歌单已不存在。")
        case .trackNotSavable: String(localized: "这首歌无法加入歌单（电台推送的曲目没有可保存的标识）。")
        case .saveFailed: String(localized: "保存歌单时出错，请稍后重试。")
        }
    }
}

// MARK: - 存储

/// 本机歌单与“快速收藏”目标的唯一状态源（AppEnvironment 持有唯一实例）。
///
/// - 只读写本机的 `localPlaylists.json`，不访问 MusicKit、不联网，也不需要 Apple Music 授权。
/// - 每次修改立即保存；保存失败时内存里的修改回滚并抛 `LocalPlaylistError.saveFailed`。
/// - 同一首歌在一个歌单里只有一份（`TrackRef.match` 判断）。
/// - 快速收藏：`toggleFavorite(_:)` 把曲目加入 / 移出 `favoritesPlaylist`；还没选目标时自动新建“我的收藏”。
/// - iCloud 同步（FR-SYNC-01）：歌单变了经 `onPlaylistsChange` 通知 `LocalPlaylistSyncAdapter`；别的设备来的修改经
///   `applySynced(_:)` / `removeSynced(id:)` 写回。快速收藏的选择不在歌单记录里，在设置记录里同步（`onAnyChange`）。
@MainActor
@Observable
final class LocalPlaylistStore {
    nonisolated static let maxNameLength = 60

    /// 全部本机歌单，最近创建的在前。
    private(set) var playlists: [LocalPlaylist] = []
    /// 快速收藏的目标歌单；nil 表示还没选（第一次收藏时自动新建）。
    private(set) var favoritesPlaylistID: UUID?
    /// 歌单或快速收藏目标变了就加 1（每次保存成功后）；“猜你喜欢”的信号汇总（`PreferenceSignalsCollector`）观察它。
    private(set) var changeToken = 0

    /// 歌单变了（新建、改名、删除、增删条目、排序，含同步写回）时调用，参数是变了的歌单。
    /// 只改快速收藏的选择时不调用。由 `LocalPlaylistSyncAdapter` 设置。
    @ObservationIgnored var onPlaylistsChange: (@MainActor (_ ids: Set<UUID>) -> Void)?
    /// 每次保存后调用（歌单或快速收藏的选择变了，含同步写回），与 `changeToken` 同步。由 `SettingsSyncAdapter` 设置：
    /// 快速收藏的选择在设置里同步，歌单比设置晚到时等歌单到了再写回选择。
    @ObservationIgnored var onAnyChange: (@MainActor () -> Void)?

    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private let now: () -> Date

    init(store: JSONFileStore, log: AppLog, now: @escaping () -> Date = { .now }) {
        self.store = store
        self.log = log
        self.now = now
        if let file = store.load(File.self, forKey: .localPlaylists) {
            playlists = file.playlists
            favoritesPlaylistID = file.favoritesPlaylistID.flatMap { id in
                file.playlists.contains { $0.id == id } ? id : nil
            }
        }
    }

    // MARK: 查询

    func playlist(id: UUID) -> LocalPlaylist? {
        playlists.first { $0.id == id }
    }

    var favoritesPlaylist: LocalPlaylist? {
        favoritesPlaylistID.flatMap(playlist(id:))
    }

    /// 这首歌能否保存到歌单：引擎认不出来源的条目（电台推送）只有占位标识，不能保存。
    nonisolated static func canSave(_ track: TrackItem) -> Bool {
        !track.id.hasPrefix(PlayerCoordinator.unknownTrackPrefix)
    }

    func isFavorite(_ track: TrackItem) -> Bool {
        favoritesPlaylist?.contains(track.ref) ?? false
    }

    // MARK: 歌单

    @discardableResult
    func createPlaylist(name: String) throws(LocalPlaylistError) -> LocalPlaylist {
        let playlist = LocalPlaylist(id: UUID(), name: try Self.validated(name), createdAt: now())
        try mutate(affecting: [playlist.id]) { $0.playlists.insert(playlist, at: 0) }
        log.info(.music, "localPlaylist created")
        return playlist
    }

    func rename(id: UUID, to name: String) throws(LocalPlaylistError) {
        let name = try Self.validated(name)
        try mutatePlaylist(id) { $0.name = name }
    }

    /// 删除歌单；它是快速收藏目标时目标一并清空（下次收藏重新新建或由用户另选）。
    func delete(id: UUID) throws(LocalPlaylistError) {
        guard playlist(id: id) != nil else { throw .notFound }
        try mutate(affecting: [id]) { state in
            state.playlists.removeAll { $0.id == id }
            if state.favoritesPlaylistID == id { state.favoritesPlaylistID = nil }
        }
        log.info(.music, "localPlaylist deleted")
    }

    /// 设置快速收藏的目标歌单；nil = 清空。
    func setFavoritesPlaylist(id: UUID?) throws(LocalPlaylistError) {
        if let id, playlist(id: id) == nil { throw .notFound }
        guard id != favoritesPlaylistID else { return }
        try mutate(affecting: []) { $0.favoritesPlaylistID = id }
    }

    // MARK: 曲目

    /// 把曲目加到歌单最前面。已在歌单里时不重复加入，返回 false。
    @discardableResult
    func add(_ track: TrackItem, to id: UUID) throws(LocalPlaylistError) -> Bool {
        try add([track], to: id) == 1
    }

    /// 批量加入（保持给定顺序），返回实际加入的数量（已在歌单里的、不能保存的跳过）。
    @discardableResult
    func add(_ tracks: [TrackItem], to id: UUID) throws(LocalPlaylistError) -> Int {
        guard let playlist = playlist(id: id) else { throw .notFound }
        var fresh: [LocalPlaylist.Entry] = []
        for track in tracks where Self.canSave(track) {
            guard !playlist.contains(track.ref), !fresh.contains(where: { $0.ref.match(track.ref) == .same }) else { continue }
            fresh.append(Self.entry(for: track, at: now()))
        }
        guard !fresh.isEmpty else {
            if tracks.count == 1, let only = tracks.first, !Self.canSave(only) { throw .trackNotSavable }
            return 0
        }
        try mutatePlaylist(id) { $0.entries.insert(contentsOf: fresh, at: 0) }
        return fresh.count
    }

    /// 把曲目从歌单里移除；不在歌单里时返回 false。
    @discardableResult
    func remove(_ ref: TrackRef, from id: UUID) throws(LocalPlaylistError) -> Bool {
        guard let playlist = playlist(id: id) else { throw .notFound }
        guard playlist.contains(ref) else { return false }
        try mutatePlaylist(id) { $0.entries.removeAll { $0.ref.match(ref) == .same } }
        return true
    }

    func removeEntries(_ entryIDs: Set<UUID>, from id: UUID) throws(LocalPlaylistError) {
        guard !entryIDs.isEmpty else { return }
        try mutatePlaylist(id) { $0.entries.removeAll { entryIDs.contains($0.id) } }
    }

    /// 歌单内拖动排序（SwiftUI `onMove` 语义）。
    func moveEntries(in id: UUID, from source: IndexSet, to destination: Int) throws(LocalPlaylistError) {
        try mutatePlaylist(id) { $0.entries.move(fromOffsets: source, toOffset: destination) }
    }

    // MARK: 快速收藏

    nonisolated enum FavoriteChange: Hashable, Sendable {
        case added(playlistName: String)
        case removed(playlistName: String)
    }

    /// 一键收藏 / 取消收藏：曲目不在目标歌单里就加入，已在就移除。还没选目标（或目标已删除）时自动新建“我的收藏”并设为目标。
    @discardableResult
    func toggleFavorite(_ track: TrackItem) throws(LocalPlaylistError) -> FavoriteChange {
        guard Self.canSave(track) else { throw .trackNotSavable }
        let target: LocalPlaylist
        if let existing = favoritesPlaylist {
            target = existing
        } else {
            target = try createPlaylist(name: Self.defaultFavoritesName)
            try setFavoritesPlaylist(id: target.id)
        }
        if target.contains(track.ref) {
            try remove(track.ref, from: target.id)
            return .removed(playlistName: target.name)
        }
        try add(track, to: target.id)
        return .added(playlistName: target.name)
    }

    nonisolated static var defaultFavoritesName: String { String(localized: "我的收藏") }

    // MARK: 同步写回（只给 LocalPlaylistSyncAdapter 用）

    /// 写入别的设备同步来的歌单：本机已有就整份替换名字与条目，没有就按创建时间插入（最近创建的在前）。
    /// 条目按给定顺序原样保存（不去重、不校验名字），与同步状态一致，下次比较时才不会把差的部分当成本机删除。
    /// 与本机现有内容相同时什么也不做。保存失败只记日志、内存照样更新（下一次保存成功时一并写入）：
    /// 不更新的话，这些内容在本机缺着，会被当成本机删除传给别的设备。
    func applySynced(_ playlist: LocalPlaylist) {
        if let index = playlists.firstIndex(where: { $0.id == playlist.id }) {
            let current = playlists[index]
            guard current.name != playlist.name || current.entries != playlist.entries else { return }
            writeSynced(playlist.id) { state in
                state.playlists[index].name = playlist.name
                state.playlists[index].entries = playlist.entries
            }
        } else {
            writeSynced(playlist.id) { state in
                let index = state.playlists.firstIndex { $0.createdAt < playlist.createdAt } ?? state.playlists.endIndex
                state.playlists.insert(playlist, at: index)
            }
        }
    }

    /// 别的设备删除了这个歌单：从本机删掉，它是快速收藏目标时目标一并清空（同 `delete(id:)`）。本机没有时什么也不做。
    /// 保存失败的处理同 `applySynced(_:)`。
    func removeSynced(id: UUID) {
        guard playlist(id: id) != nil else { return }
        writeSynced(id) { state in
            state.playlists.removeAll { $0.id == id }
            if state.favoritesPlaylistID == id { state.favoritesPlaylistID = nil }
        }
    }

    // MARK: 内部

    private nonisolated struct File: Codable {
        var version = 1
        var favoritesPlaylistID: UUID?
        var playlists: [LocalPlaylist]
    }

    private struct State {
        var playlists: [LocalPlaylist]
        var favoritesPlaylistID: UUID?
    }

    private nonisolated static func validated(_ name: String) throws(LocalPlaylistError) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .emptyName }
        guard trimmed.count <= maxNameLength else { throw .nameTooLong }
        return trimmed
    }

    private func mutatePlaylist(_ id: UUID, _ change: (inout LocalPlaylist) -> Void) throws(LocalPlaylistError) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { throw .notFound }
        try mutate(affecting: [id]) { change(&$0.playlists[index]) }
    }

    /// 先保存、成功后才更新内存里的状态，再通知变了的歌单（`ids` 为空时不通知）。
    private func mutate(affecting ids: Set<UUID>, _ change: (inout State) -> Void) throws(LocalPlaylistError) {
        var state = State(playlists: playlists, favoritesPlaylistID: favoritesPlaylistID)
        change(&state)
        try save(state)
        commit(state, affecting: ids)
    }

    /// 同步写回：保存失败也更新内存（见 `applySynced(_:)`）。
    private func writeSynced(_ id: UUID, _ change: (inout State) -> Void) {
        var state = State(playlists: playlists, favoritesPlaylistID: favoritesPlaylistID)
        change(&state)
        try? save(state)
        commit(state, affecting: [id])
        log.debug(.music, "localPlaylist sync write")
    }

    private func save(_ state: State) throws(LocalPlaylistError) {
        do {
            try store.save(File(favoritesPlaylistID: state.favoritesPlaylistID, playlists: state.playlists), forKey: .localPlaylists)
        } catch {
            let code = AppLog.code(of: error)
            log.error(.music, "localPlaylist save failed: \(code)")
            throw .saveFailed(code)
        }
    }

    private func commit(_ state: State, affecting ids: Set<UUID>) {
        playlists = state.playlists
        favoritesPlaylistID = state.favoritesPlaylistID
        changeToken &+= 1
        if !ids.isEmpty {
            onPlaylistsChange?(ids)
        }
        onAnyChange?()
    }

    private nonisolated static func entry(for track: TrackItem, at date: Date) -> LocalPlaylist.Entry {
        LocalPlaylist.Entry(
            id: UUID(),
            trackID: track.id,
            ref: track.ref,
            title: track.title,
            artistName: track.artistName,
            albumTitle: track.albumTitle,
            durationSeconds: track.duration,
            artworkURL: artworkURL(for: track.artwork),
            addedAt: date
        )
    }

    private nonisolated static func artworkURL(for artwork: ArtworkSource?) -> URL? {
        let url: URL? = switch artwork {
        case let .url(value)?: value
        case let .musicKit(value)?: value.url(width: 600, height: 600)
        case .placeholder?, nil: nil
        }
        guard let url, url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }
}

extension StoreKey {
    /// 本机歌单与快速收藏目标（`LocalPlaylistStore`）。
    static let localPlaylists = StoreKey(rawValue: "localPlaylists")
}

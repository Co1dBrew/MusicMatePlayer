#if DEBUG_PANEL
import Foundation
import MusicMateCore

/// 假的资料库写入客户端（模拟器 + 假数据、单测）：歌单只在内存里，任何曲目引用都能解析（`unresolvableRefs` 除外）。
///
/// 故障注入：`failWrites(after:with:count:)`（再成功 N 次写入后，接下来若干次写入失败，即"第 N+1 批失败"）、
/// `deniesPermission`（权限拒绝）、`deletePlaylist(id:)`（模拟用户在“音乐”App 里删了歌单）；
/// 测试控制：`holdsWrites` / `releaseHeldWrites()`（挂起写入，测执行中重复提交）、`writeDelay`、`calls`（写入调用记录）。
final class MockLibraryWriteClient: LibraryWriteClient {
    nonisolated enum CallKind: String, Sendable, Hashable {
        case create, add, replace
    }

    /// 一次写入调用（新建、追加、替换；解析与读回不算）。
    nonisolated struct Call: Sendable, Hashable {
        var kind: CallKind
        var playlistID: String?
        var itemCount: Int
        var startedAt: ContinuousClock.Instant
        var finishedAt: ContinuousClock.Instant
        var failed: Bool
    }

    private struct MockPlaylist {
        var name: String
        var tracks: [TrackRef]
    }

    private struct FailurePlan {
        var successesBeforeFailure: Int
        var error: LibraryWriteError
        var remaining: Int
    }

    var writeDelay: Duration
    var deniesPermission = false
    var unresolvableRefs: Set<TrackRef> = []
    /// 为 true 时写入调用挂起，直到 `releaseHeldWrites()`。
    var holdsWrites = false
    private(set) var calls: [Call] = []
    private var playlists: [String: MockPlaylist] = [:]
    private var nextPlaylistNumber = 1
    private var failurePlan: FailurePlan?
    private var heldWrites: [CheckedContinuation<Void, Never>] = []

    init(writeDelay: Duration = .zero) {
        self.writeDelay = writeDelay
    }

    var playlistCount: Int { playlists.count }
    var heldWriteCount: Int { heldWrites.count }

    func tracks(inPlaylist id: String) -> [TrackRef]? { playlists[id]?.tracks }
    func name(ofPlaylist id: String) -> String? { playlists[id]?.name }

    /// 再成功 `successfulWrites` 次写入后，接下来 `count` 次写入抛 `error`。
    func failWrites(after successfulWrites: Int = 0, with error: LibraryWriteError, count: Int = 1) {
        failurePlan = FailurePlan(successesBeforeFailure: successfulWrites, error: error, remaining: count)
    }

    /// 模拟用户在“音乐”App 里删了歌单。
    func deletePlaylist(id: String) {
        playlists[id] = nil
    }

    func releaseHeldWrites() {
        holdsWrites = false
        let waiting = heldWrites
        heldWrites = []
        for continuation in waiting { continuation.resume() }
    }

    // MARK: LibraryWriteClient

    func resolve(_ refs: [TrackRef]) async throws -> [LibraryWriteItem?] {
        if deniesPermission { throw LibraryWriteError.notAuthorized }
        return refs.map { ref in
            unresolvableRefs.contains(ref) ? nil : LibraryWriteItem(ref: ref, itemID: ref.preferredKey)
        }
    }

    func createPlaylist(name: String, description: String?, items: [LibraryWriteItem]) async throws -> String {
        try await write(.create, playlistID: nil, itemCount: items.count) {
            let id = "mock-playlist-\(nextPlaylistNumber)"
            nextPlaylistNumber += 1
            playlists[id] = MockPlaylist(name: name, tracks: items.map(\.ref))
            return id
        }
    }

    func add(_ items: [LibraryWriteItem], toPlaylist playlistID: String) async throws {
        try await write(.add, playlistID: playlistID, itemCount: items.count) {
            guard playlists[playlistID] != nil else { throw LibraryWriteError.playlistNotFound }
            playlists[playlistID]?.tracks += items.map(\.ref)
        }
    }

    func replaceItems(_ items: [LibraryWriteItem], inPlaylist playlistID: String) async throws {
        try await write(.replace, playlistID: playlistID, itemCount: items.count) {
            guard playlists[playlistID] != nil else { throw LibraryWriteError.playlistNotFound }
            playlists[playlistID]?.tracks = items.map(\.ref)
        }
    }

    func playlistEntries(id playlistID: String) async throws -> [TrackRef] {
        if deniesPermission { throw LibraryWriteError.notAuthorized }
        guard let playlist = playlists[playlistID] else { throw LibraryWriteError.playlistNotFound }
        return playlist.tracks
    }

    // MARK: 内部

    private func write<T>(
        _ kind: CallKind,
        playlistID: String?,
        itemCount: Int,
        _ apply: () throws -> T
    ) async throws -> T {
        let index = calls.count
        let start = ContinuousClock.now
        calls.append(Call(kind: kind, playlistID: playlistID, itemCount: itemCount, startedAt: start, finishedAt: start, failed: false))
        do {
            if holdsWrites {
                await withCheckedContinuation { heldWrites.append($0) }
            }
            if writeDelay > .zero {
                try await Task.sleep(for: writeDelay)
            }
            if deniesPermission { throw LibraryWriteError.notAuthorized }
            try consumeInjectedFailure()
            let value = try apply()
            calls[index].finishedAt = ContinuousClock.now
            return value
        } catch {
            calls[index].finishedAt = ContinuousClock.now
            calls[index].failed = true
            throw error
        }
    }

    private func consumeInjectedFailure() throws {
        guard var plan = failurePlan else { return }
        if plan.successesBeforeFailure > 0 {
            plan.successesBeforeFailure -= 1
            failurePlan = plan
            return
        }
        plan.remaining -= 1
        failurePlan = plan.remaining > 0 ? plan : nil
        throw plan.error
    }
}
#endif

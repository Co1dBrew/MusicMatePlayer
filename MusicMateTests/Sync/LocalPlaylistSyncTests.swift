import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 一台测试设备：本机歌单 store（自己的临时目录）、歌单适配器、Mock 传输与协调器；与别的设备共用一个 `MockCloud` 和时钟。
@MainActor
final class PlaylistSyncTestDevice {
    let cloud: MockCloud
    let clock: SyncTestClock
    let fileStore: JSONFileStore
    let sleeper: SyncTestSleeper
    /// 本机资料库里的歌（`nil` = 还没读过资料库）。
    let library: [TrackRef]?
    private(set) var playlists: LocalPlaylistStore
    private(set) var transport: MockSyncTransport
    private(set) var coordinator: SyncCoordinator

    init(cloud: MockCloud, clock: SyncTestClock, library: [TrackRef]? = nil) {
        let fileStore = SyncTestDevice.temporaryStore()
        let sleeper = SyncTestSleeper()
        let parts = Self.make(cloud: cloud, fileStore: fileStore, clock: clock, sleeper: sleeper, library: library)
        self.cloud = cloud
        self.clock = clock
        self.fileStore = fileStore
        self.sleeper = sleeper
        self.library = library
        playlists = parts.playlists
        transport = parts.transport
        coordinator = parts.coordinator
    }

    /// 模拟 App 重启：从文件重新读本机歌单，新的适配器、传输与协调器。
    func relaunch() {
        let parts = Self.make(cloud: cloud, fileStore: fileStore, clock: clock, sleeper: sleeper, library: library)
        playlists = parts.playlists
        transport = parts.transport
        coordinator = parts.coordinator
    }

    private static func make(
        cloud: MockCloud,
        fileStore: JSONFileStore,
        clock: SyncTestClock,
        sleeper: SyncTestSleeper,
        library: [TrackRef]?
    ) -> (playlists: LocalPlaylistStore, transport: MockSyncTransport, coordinator: SyncCoordinator) {
        let playlists = LocalPlaylistStore(store: fileStore, log: AppLog(capacity: 50), now: { clock.tick() })
        let transport = MockSyncTransport(cloud: cloud)
        let coordinator = SyncCoordinator(
            store: fileStore,
            transport: transport,
            log: AppLog(capacity: 50),
            now: { clock.tick() },
            pushDelay: .seconds(2),
            sleep: { await sleeper.sleep($0) }
        )
        coordinator.register(LocalPlaylistSyncAdapter(store: playlists, libraryRefs: { library }))
        return (playlists, transport, coordinator)
    }
}

/// 记下 `LocalPlaylistStore.onPlaylistsChange` 的每次通知。
@MainActor
private final class PlaylistChangeLog {
    var batches: [Set<UUID>] = []
}

/// 加“对不上”字段之前的歌单文件格式（`LocalPlaylistStore.File` version 1）。
private nonisolated struct OldPlaylistEntry: Codable, Sendable {
    var id: UUID
    var trackID: String
    var ref: TrackRef
    var title: String
    var artistName: String
    var albumTitle: String?
    var durationSeconds: TimeInterval?
    var artworkURL: URL?
    var addedAt: Date
}

private nonisolated struct OldPlaylist: Codable, Sendable {
    var id: UUID
    var name: String
    var createdAt: Date
    var entries: [OldPlaylistEntry]
}

private nonisolated struct OldPlaylistFile: Codable, Sendable {
    var version = 1
    var favoritesPlaylistID: UUID?
    var playlists: [OldPlaylist]
}

/// FR-SYNC-01 本机歌单同步（E2E-29、E2E-30、R16）：两台设备共用一个 `MockCloud`；时间来自共用的测试时钟，先做的修改时间早。
@MainActor
struct LocalPlaylistSyncTests {
    private typealias Device = PlaylistSyncTestDevice

    /// 格式合法的 ISRC（格式不对的在 TrackRef 里会被丢掉）。
    private static func isrc(_ number: Int) -> String {
        String(format: "USMM12%06d", number)
    }

    private func song(_ id: String) -> TrackItem {
        TrackItem(id: id, ref: TrackRef(catalogId: id, isrc: Self.isrc(Int(id) ?? 0))!, title: "歌曲 \(id)", artistName: "测试艺人", duration: 180, source: .catalog)
    }

    private func librarySong(_ libraryID: String, isrc: String) -> TrackItem {
        TrackItem(id: libraryID, ref: TrackRef(libraryId: libraryID, isrc: isrc)!, title: "资料库歌曲 \(libraryID)", artistName: "测试艺人", source: .library)
    }

    /// 歌单里各条目的曲库 ID（显示顺序）。
    private func songs(_ device: Device, _ id: UUID) -> [String] {
        device.playlists.playlist(id: id)?.entries.map { $0.ref.catalogId ?? "?" } ?? []
    }

    private func entryIDs(_ device: Device, _ id: UUID) -> [UUID] {
        device.playlists.playlist(id: id)?.entries.map(\.id) ?? []
    }

    private func expectSynced(_ device: Device, sourceLocation: SourceLocation = #_sourceLocation) {
        if case .synced = device.coordinator.status { return }
        Issue.record("status is \(device.coordinator.status)", sourceLocation: sourceLocation)
    }

    /// A 上建好歌单（含给定的歌）后两台都开启同步，B 收到同一歌单；返回歌单 ID。
    private func sharedPlaylist(_ a: Device, _ b: Device, name: String, songs ids: [String]) async throws -> UUID {
        let playlist = try a.playlists.createPlaylist(name: name)
        try a.playlists.add(ids.map { song($0) }, to: playlist.id)
        #expect(await a.coordinator.enable())
        #expect(await b.coordinator.enable())
        #expect(songs(b, playlist.id) == ids)
        return playlist.id
    }

    @Test("E2E-29：A 新建歌单加歌 → B 出现同一歌单与条目；对上本机资料库的用本机引用，对不上的保留并标暂不可播放；写回不回声")
    func newPlaylistAppearsOnOtherDevice() async throws {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = Device(cloud: cloud, clock: clock)
        let b = Device(cloud: cloud, clock: clock, library: [TrackRef(libraryId: "i.B2", isrc: Self.isrc(2))!])
        #expect(await a.coordinator.enable())
        #expect(await b.coordinator.enable())

        let playlist = try a.playlists.createPlaylist(name: "通勤")
        try a.playlists.add(song("1"), to: playlist.id)
        try a.playlists.add(librarySong("i.A2", isrc: Self.isrc(2)), to: playlist.id)
        try a.playlists.add(librarySong("i.A3", isrc: Self.isrc(3)), to: playlist.id)
        await a.coordinator.pushNow()
        let sends = b.transport.sendCount
        await b.coordinator.syncNow()

        let source = try #require(a.playlists.playlist(id: playlist.id))
        let copy = try #require(b.playlists.playlist(id: playlist.id))
        #expect(copy.name == "通勤")
        #expect(copy.entries.map(\.id) == source.entries.map(\.id))
        #expect(copy.entries.map(\.title) == source.entries.map(\.title))
        try #require(copy.entries.count == 3)

        // 只在 A 的资料库里有：保留原样，暂不可播放（歌曲行按“不可播放”置灰）。
        let missing = copy.entries[0]
        #expect(missing.isUnmatched)
        #expect(missing.track.isPlayable == false)
        #expect(missing.ref == source.entries[0].ref)
        // 按 ISRC 对上了 B 的资料库：换成 B 的资料库 ID。
        let matched = copy.entries[1]
        #expect(matched.ref == TrackRef(libraryId: "i.B2", isrc: Self.isrc(2)))
        #expect(matched.trackID == "i.B2")
        #expect(!matched.isUnmatched && matched.track.isPlayable)
        // 曲库里的歌各设备通用：B 的资料库里没有也照常播放。
        let catalog = copy.entries[2]
        #expect(catalog.ref == source.entries[2].ref)
        #expect(!catalog.isUnmatched && catalog.track.isPlayable)
        #expect(source.entries.allSatisfy { !$0.isUnmatched })

        // 写回引起的通知差分不出变化：不回声。
        #expect(b.transport.sendCount == sends)
        #expect(b.transport.pendingRecordIDs.isEmpty)
        #expect(b.coordinator.scheduledSync == nil)
        expectSynced(b)

        // 写进了文件：重启后照样。
        b.relaunch()
        #expect(b.playlists.playlist(id: playlist.id) == copy)
    }

    @Test("E2E-30：两台都离线，各往同一歌单加不同的歌、各删一首 → 都联网后两边一致：新增的都在，删掉的都不在")
    func offlineEditsOnBothDevicesMerge() async throws {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = Device(cloud: cloud, clock: clock)
        let b = Device(cloud: cloud, clock: clock)
        let id = try await sharedPlaylist(a, b, name: "跑步", songs: ["1", "2", "3"])

        a.transport.isOffline = true
        b.transport.isOffline = true
        try a.playlists.add(song("4"), to: id)
        try a.playlists.remove(song("1").ref, from: id)
        try b.playlists.add(song("5"), to: id)
        try b.playlists.remove(song("2").ref, from: id)
        await a.coordinator.pushNow()
        #expect(a.coordinator.status == .unavailable(.network))

        a.transport.isOffline = false
        b.transport.isOffline = false
        await a.coordinator.syncNow()
        await b.coordinator.syncNow()
        await a.coordinator.syncNow()

        #expect(songs(a, id) == ["5", "4", "3"])
        #expect(songs(b, id) == ["5", "4", "3"])
        #expect(entryIDs(a, id) == entryIDs(b, id))
        expectSynced(a)
        expectSynced(b)
    }

    @Test("两台离线都加同一首 → 联网后只留一条（两边是同一条）；再删掉它，两边都没有")
    func sameSongAddedOnBothDevicesKeepsOne() async throws {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = Device(cloud: cloud, clock: clock)
        let b = Device(cloud: cloud, clock: clock)
        let id = try await sharedPlaylist(a, b, name: "收藏", songs: ["1"])

        a.transport.isOffline = true
        b.transport.isOffline = true
        try a.playlists.add(song("9"), to: id)
        try b.playlists.add(song("9"), to: id)
        a.transport.isOffline = false
        b.transport.isOffline = false
        await a.coordinator.syncNow()
        await b.coordinator.syncNow()
        await a.coordinator.syncNow()

        #expect(songs(a, id) == ["9", "1"])
        #expect(songs(b, id) == ["9", "1"])
        #expect(entryIDs(a, id) == entryIDs(b, id))

        // 被去重藏起来的那条不会冒出来。
        try b.playlists.remove(song("9").ref, from: id)
        await b.coordinator.pushNow()
        await a.coordinator.syncNow()
        #expect(songs(a, id) == ["1"])
        #expect(songs(b, id) == ["1"])
    }

    @Test("A 删除歌单、B 离线往里加歌 → 联网后两边都没有这个歌单（删除胜出）；B 上它是快速收藏目标时选择清空")
    func deletionWinsOverOfflineAdd() async throws {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = Device(cloud: cloud, clock: clock)
        let b = Device(cloud: cloud, clock: clock)
        let id = try await sharedPlaylist(a, b, name: "旧歌", songs: ["1"])
        try b.playlists.setFavoritesPlaylist(id: id)

        b.transport.isOffline = true
        try a.playlists.delete(id: id)
        await a.coordinator.pushNow()
        try b.playlists.add(song("2"), to: id)
        b.transport.isOffline = false
        await b.coordinator.syncNow()
        await a.coordinator.syncNow()

        #expect(a.playlists.playlist(id: id) == nil)
        #expect(b.playlists.playlist(id: id) == nil)
        #expect(b.playlists.favoritesPlaylistID == nil)
        #expect(try cloud.state(SyncPlaylistState.self, for: LocalPlaylistSyncAdapter.recordID(id))?.isDeleted == true)
        expectSynced(a)
        expectSynced(b)
    }

    @Test("改名以最后一次修改为准（LWW）")
    func renameIsLastWriterWins() async throws {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = Device(cloud: cloud, clock: clock)
        let b = Device(cloud: cloud, clock: clock)
        let id = try await sharedPlaylist(a, b, name: "原名", songs: ["1"])

        a.transport.isOffline = true
        b.transport.isOffline = true
        try a.playlists.rename(id: id, to: "A 改的名")
        try b.playlists.rename(id: id, to: "B 改的名")
        a.transport.isOffline = false
        b.transport.isOffline = false
        await a.coordinator.syncNow()
        await b.coordinator.syncNow()
        await a.coordinator.syncNow()

        #expect(a.playlists.playlist(id: id)?.name == "B 改的名")
        #expect(b.playlists.playlist(id: id)?.name == "B 改的名")
        #expect(songs(a, id) == ["1"])
    }

    @Test("拖动排序同步到另一台设备（挪到最前、挪到两条之间），写回不回声")
    func reorderSyncs() async throws {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = Device(cloud: cloud, clock: clock)
        let b = Device(cloud: cloud, clock: clock)
        let id = try await sharedPlaylist(a, b, name: "排序", songs: ["1", "2", "3", "4"])

        try a.playlists.moveEntries(in: id, from: IndexSet(integer: 3), to: 0)
        #expect(songs(a, id) == ["4", "1", "2", "3"])
        await a.coordinator.pushNow()
        let sends = b.transport.sendCount
        await b.coordinator.syncNow()
        #expect(songs(b, id) == ["4", "1", "2", "3"])
        #expect(b.transport.sendCount == sends)
        #expect(b.transport.pendingRecordIDs.isEmpty)

        try b.playlists.moveEntries(in: id, from: IndexSet(integer: 2), to: 1)
        #expect(songs(b, id) == ["4", "2", "1", "3"])
        await b.coordinator.pushNow()
        await a.coordinator.syncNow()
        #expect(songs(a, id) == ["4", "2", "1", "3"])
        #expect(a.transport.pendingRecordIDs.isEmpty)
    }

    @Test("关闭同步后本机歌单保留，另一台的修改不再过来；重启后照样")
    func disablingKeepsLocalData() async throws {
        let cloud = MockCloud()
        let clock = SyncTestClock()
        let a = Device(cloud: cloud, clock: clock)
        let b = Device(cloud: cloud, clock: clock)
        let id = try await sharedPlaylist(a, b, name: "保留", songs: ["1", "2"])

        b.coordinator.disable()
        #expect(songs(b, id) == ["1", "2"])
        try a.playlists.add(song("3"), to: id)
        await a.coordinator.pushNow()
        await b.coordinator.syncNow()
        #expect(songs(a, id) == ["3", "1", "2"])
        #expect(songs(b, id) == ["1", "2"])

        b.relaunch()
        #expect(!b.coordinator.isEnabled)
        #expect(songs(b, id) == ["1", "2"])
    }

    @Test("旧格式的歌单文件（条目没有“对不上”字段）照常读取，条目可以播放")
    func readsOldFormatFile() throws {
        let fileStore = SyncTestDevice.temporaryStore()
        let playlistID = UUID()
        let entryID = UUID()
        let ref = try #require(TrackRef(libraryId: "i.1", isrc: Self.isrc(1)))
        let entry = OldPlaylistEntry(
            id: entryID,
            trackID: "i.1",
            ref: ref,
            title: "老歌",
            artistName: "艺人",
            durationSeconds: 200,
            addedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        let old = OldPlaylist(id: playlistID, name: "老歌单", createdAt: Date(timeIntervalSince1970: 1_700_000_000), entries: [entry])
        try fileStore.save(OldPlaylistFile(favoritesPlaylistID: playlistID, playlists: [old]), forKey: .localPlaylists)

        let store = LocalPlaylistStore(store: fileStore, log: AppLog(capacity: 10))
        let loaded = try #require(store.playlist(id: playlistID)?.entries.first)
        #expect(loaded.id == entryID)
        #expect(loaded.ref == ref)
        #expect(loaded.unmatched == nil)
        #expect(loaded.track.isPlayable)
        #expect(store.favoritesPlaylistID == playlistID)
    }

    @Test("store 通知变了的歌单（只改快速收藏的选择不通知）；同步写回按创建时间插入、内容相同不写，远端删除清空快速收藏选择")
    func storeHooksForSync() throws {
        let clock = SyncTestClock()
        let store = LocalPlaylistStore(store: SyncTestDevice.temporaryStore(), log: AppLog(capacity: 10), now: { clock.tick() })
        let changes = PlaylistChangeLog()
        store.onPlaylistsChange = { changes.batches.append($0) }

        let playlist = try store.createPlaylist(name: "甲")
        try store.add(song("1"), to: playlist.id)
        try store.setFavoritesPlaylist(id: playlist.id)
        #expect(changes.batches == [[playlist.id], [playlist.id]])

        let older = LocalPlaylist(id: UUID(), name: "远端的", createdAt: Date(timeIntervalSince1970: 1_000))
        store.applySynced(older)
        #expect(store.playlists.map(\.id) == [playlist.id, older.id])
        #expect(changes.batches.last == [older.id])
        let token = store.changeToken
        store.applySynced(older)
        #expect(store.changeToken == token)

        store.removeSynced(id: playlist.id)
        #expect(store.playlists.map(\.id) == [older.id])
        #expect(store.favoritesPlaylistID == nil)
        #expect(changes.batches.last == [playlist.id])
    }
}

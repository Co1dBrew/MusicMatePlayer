#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

@MainActor
@Suite("资料库写入网关")
struct PlaylistWriteGatewayTests {
    @Test("拒绝非本 App 创建的歌单，不发请求")
    func rejectsPlaylistsNotCreatedByApp() async {
        let h = LibraryWriteHarness()
        let report = await h.gateway.append(h.refs([1, 2]), to: "p.notOurs")
        #expect(report.failure == .notAppCreated)
        #expect(report.batches.allSatisfy { $0.status == .notAttempted })
        #expect(report.pendingTracks == h.refs([1, 2]))
        #expect(h.client.calls.isEmpty)
        do {
            _ = try await h.gateway.entries(ofPlaylist: "p.notOurs")
            Issue.record("应拒绝读取非本 App 创建的歌单")
        } catch {
            #expect(error as? LibraryWriteError == .notAppCreated)
        }
    }

    @Test("改动了资料库的写入才增加 libraryChangeCount")
    func countsLibraryChanges() async throws {
        let h = LibraryWriteHarness()
        _ = await h.gateway.append(h.refs([1]), to: "p.notOurs")
        #expect(h.gateway.libraryChangeCount == 0)

        let created = await h.gateway.createPlaylist(name: "新歌单", tracks: h.refs([1, 2]))
        #expect(h.gateway.libraryChangeCount == 1)
        _ = await h.gateway.append(h.refs([3]), to: try #require(created.playlistID))
        #expect(h.gateway.libraryChangeCount == 2)
    }

    @Test("并发写入按先后串行，两次写入调用之间至少间隔 minimumWriteInterval")
    func serializesAndThrottlesWrites() async throws {
        let interval = Duration.milliseconds(30)
        let h = LibraryWriteHarness(minimumWriteInterval: interval)
        let idA = try #require(await h.gateway.createPlaylist(name: "A", tracks: []).playlistID)
        let idB = try #require(await h.gateway.createPlaylist(name: "B", tracks: []).playlistID)
        h.client.writeDelay = .milliseconds(5)

        let first = Task { await h.gateway.append(h.refs([1, 2, 3, 4]), to: idA) }
        let second = Task { await h.gateway.append(h.refs([5, 6, 7, 8]), to: idB) }
        let reportA = await first.value
        let reportB = await second.value
        #expect(reportA.succeeded && reportB.succeeded)
        #expect(!h.gateway.isWriting)

        let calls = Array(h.client.calls.suffix(4))
        #expect(calls.map(\.playlistID) == [idA, idA, idB, idB])
        for (previous, next) in zip(calls, calls.dropFirst()) {
            #expect(next.startedAt - previous.finishedAt >= interval)
        }
        #expect(h.client.tracks(inPlaylist: idA) == h.refs([1, 2, 3, 4]))
        #expect(h.client.tracks(inPlaylist: idB) == h.refs([5, 6, 7, 8]))
    }

    @Test("网络错误退避重试，用尽后失败；新建歌单的调用不重试")
    func retriesNetworkErrors() async throws {
        let h = LibraryWriteHarness(maxAttempts: 3)
        let id = try #require(await h.gateway.createPlaylist(name: "测试", tracks: h.refs([1, 2])).playlistID)

        h.client.failWrites(with: .network, count: 1)
        let recovered = await h.gateway.append(h.refs([3, 4]), to: id)
        #expect(recovered.succeeded)
        #expect(recovered.batches.first?.attempts == 2)

        h.client.failWrites(with: .network, count: 3)
        let exhausted = await h.gateway.append(h.refs([5]), to: id)
        #expect(exhausted.failure == .network)
        #expect(exhausted.batches.first?.attempts == 3)
        #expect(exhausted.pendingTracks == h.refs([5]))
        #expect(try await h.gateway.entries(ofPlaylist: id) == h.refs([1, 2, 3, 4]))

        h.client.failWrites(with: .network, count: 1)
        let notRetried = await h.gateway.createPlaylist(name: "新歌单", tracks: h.refs([9]))
        #expect(notRetried.failure == .network)
        #expect(notRetried.batches.first?.attempts == 1)
        #expect(notRetried.playlistID == nil)
        #expect(h.gateway.appCreatedPlaylists().count == 1)
    }

    @Test("解析不到的曲目跳过并列出")
    func skipsUnresolvableTracks() async throws {
        let h = LibraryWriteHarness()
        h.client.unresolvableRefs = Set(h.refs([2]))
        let report = await h.gateway.createPlaylist(name: "测试", tracks: h.refs([1, 2, 3]))
        #expect(report.succeeded)
        #expect(report.skippedTracks == h.refs([2]))
        #expect(report.pendingTracks.isEmpty)
        let playlistID = try #require(report.playlistID)
        #expect(h.client.tracks(inPlaylist: playlistID) == h.refs([1, 3]))
    }

    @Test("同步分支：默认 B；能力报告为替换语义 → A；调试覆盖优先")
    func branchPolicyResolution() throws {
        let byDefault = SyncBranchPolicy.resolve(debugOverride: nil, editItemsReplaces: false)
        #expect(byDefault.mode == .append && byDefault.source == .shippingDefault)
        let overridden = SyncBranchPolicy.resolve(debugOverride: .append, editItemsReplaces: true)
        #expect(overridden.mode == .append && overridden.source == .debugOverride)
        let h = LibraryWriteHarness()
        #expect(h.policy.mode == .append)
        #expect(h.policy.source == .shippingDefault)

        try h.store.save(LibraryWriteHarness.capabilityReport(.appends), forKey: .playlistCapabilityReport)
        h.policy.reload()
        #expect(h.policy.mode == .append)

        try h.store.save(LibraryWriteHarness.capabilityReport(.replaces), forKey: .playlistCapabilityReport)
        h.policy.reload()
        #expect(h.policy.mode == .replace)
        #expect(h.policy.source == .capabilityReport)
        #expect(h.gateway.allowsReplace)

        h.policy.debugOverride = .append
        #expect(h.policy.mode == .append)
        #expect(h.policy.source == .debugOverride)
        h.policy.debugOverride = nil
        #expect(h.policy.mode == .replace)

        #expect(PlaylistSyncMode.append.offersSaveAsNew)
        #expect(!PlaylistSyncMode.replace.offersSaveAsNew)
        #expect(PlaylistSyncMode.replace.branchTitle == "同步后与规则一致")
        #expect(PlaylistSyncMode.append.branchTitle == "只增不减")
    }
}
#endif

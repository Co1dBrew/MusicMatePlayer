#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 用 `LibraryWriteHarness`（每批 2 首、不节流、`MockLibraryWriteClient`）。
@MainActor
@Suite("加入歌单")
struct AddToPlaylistModelTests {
    @Test("新建歌单：名称去掉首尾空白，确认前不写入，确认后创建并登记（不绑定规则）")
    func createsAndRegistersNewPlaylist() async throws {
        let h = LibraryWriteHarness()
        let model = AddToPlaylistModel(tracks: h.refs([1, 2, 3]), gateway: h.gateway)
        model.newPlaylistName = "  周末  "
        model.chooseNewPlaylist()
        #expect(model.isAwaitingConfirmation)
        #expect(model.pendingDestination == .new(name: "周末"))
        #expect(h.client.calls.isEmpty)

        await model.confirm()
        let result = try #require(model.result)
        #expect(result.succeeded)
        #expect(result.writtenCount == 3)
        #expect(model.didFinishSuccessfully)
        let id = try #require(result.playlistID)
        #expect(h.client.name(ofPlaylist: id) == "周末")
        #expect(h.client.tracks(inPlaylist: id) == h.refs([1, 2, 3]))
        let registered = try #require(h.gateway.appCreatedPlaylist(id: id))
        #expect(registered.name == "周末")
        #expect(registered.sourceRuleID == nil)
        #expect(model.playlists.map(\.id) == [id])
    }

    @Test("预填名称（本机歌单导入）：去掉首尾空白、超过上限的部分截掉，可直接新建同名歌单")
    func prefillsSuggestedName() async throws {
        let h = LibraryWriteHarness()
        let model = AddToPlaylistModel(tracks: h.refs([1, 2]), gateway: h.gateway, suggestedName: "  我的收藏 ")
        #expect(model.newPlaylistName == "我的收藏")
        #expect(model.canCreatePlaylist)
        model.chooseNewPlaylist()
        await model.confirm()
        let id = try #require(model.result?.playlistID)
        #expect(h.client.name(ofPlaylist: id) == "我的收藏")
        #expect(h.client.tracks(inPlaylist: id) == h.refs([1, 2]))

        let long = String(repeating: "长", count: AddToPlaylistModel.maxNameLength + 20)
        let truncated = AddToPlaylistModel(tracks: h.refs([1]), gateway: h.gateway, suggestedName: long)
        #expect(truncated.newPlaylistName.count == AddToPlaylistModel.maxNameLength)
        #expect(truncated.newNameIssue == nil)
    }

    @Test("加入已有歌单：所选去重，追加在原有歌曲之后，解析不到的跳过，不新建歌单")
    func appendsToExistingPlaylist() async throws {
        let h = LibraryWriteHarness()
        let id = try #require(await h.gateway.createPlaylist(name: "常听", tracks: h.refs([1])).playlistID)
        h.client.unresolvableRefs = Set(h.refs([4]))
        let model = AddToPlaylistModel(tracks: h.refs([2, 3, 4, 2]), gateway: h.gateway)
        #expect(model.tracks == h.refs([2, 3, 4]))

        model.choose(try #require(model.playlists.first))
        #expect(model.pendingDestination?.name == "常听")
        await model.confirm()
        let result = try #require(model.result)
        #expect(result.succeeded)
        #expect(result.writtenCount == 2)
        #expect(result.skippedCount == 1)
        #expect(h.client.tracks(inPlaylist: id) == h.refs([1, 2, 3]))
        #expect(h.client.playlistCount == 1)
        #expect(AddToPlaylistText.summaryLines(result) == ["已把 2 首歌加入“常听”。", "1 首在资料库中找不到，已跳过。"])
    }

    @Test("写入中途失败：已写入的保留，重试只写剩下的")
    func retryWritesOnlyPendingTracks() async throws {
        let h = LibraryWriteHarness(maxAttempts: 1)
        let id = try #require(await h.gateway.createPlaylist(name: "A", tracks: []).playlistID)
        let model = AddToPlaylistModel(tracks: h.refs([1, 2, 3, 4, 5]), gateway: h.gateway)
        h.client.failWrites(after: 1, with: .network)
        model.choose(try #require(model.playlists.first))
        await model.confirm()

        let failed = try #require(model.result)
        #expect(failed.failure == .network)
        #expect(failed.writtenCount == 2)
        #expect(failed.pendingTracks == h.refs([3, 4, 5]))
        #expect(failed.canRetry)
        #expect(!failed.offersSettings)
        #expect(!model.didFinishSuccessfully)

        await model.retry()
        let retried = try #require(model.result)
        #expect(retried.succeeded)
        #expect(retried.writtenCount == 5)
        #expect(h.client.tracks(inPlaylist: id) == h.refs([1, 2, 3, 4, 5]))
    }

    @Test("新建歌单后中途失败：重试追加到同一个新歌单，不重复新建")
    func retryAfterCreationAppendsToSamePlaylist() async throws {
        let h = LibraryWriteHarness(maxAttempts: 1)
        let model = AddToPlaylistModel(tracks: h.refs([1, 2, 3]), gateway: h.gateway)
        h.client.failWrites(after: 1, with: .network)
        model.newPlaylistName = "新歌单"
        model.chooseNewPlaylist()
        await model.confirm()

        let failed = try #require(model.result)
        let id = try #require(failed.playlistID)
        #expect(failed.pendingTracks == h.refs([3]))
        await model.retry()
        #expect(model.result?.succeeded == true)
        #expect(h.client.playlistCount == 1)
        #expect(h.client.tracks(inPlaylist: id) == h.refs([1, 2, 3]))
    }

    @Test("没有权限：不发请求，给“去设置”")
    func notAuthorizedOffersSettings() async throws {
        let h = LibraryWriteHarness()
        h.auth.isAuthorized = false
        let model = AddToPlaylistModel(tracks: h.refs([1]), gateway: h.gateway)
        model.newPlaylistName = "周末"
        model.chooseNewPlaylist()
        await model.confirm()

        let result = try #require(model.result)
        #expect(result.failure == .notAuthorized)
        #expect(result.offersSettings)
        #expect(result.writtenCount == 0)
        #expect(h.client.calls.isEmpty)
        #expect(h.gateway.appCreatedPlaylists().isEmpty)
    }

    @Test("名称校验：去掉首尾空白后不能为空，不超过上限")
    func validatesPlaylistName() {
        let limit = AddToPlaylistModel.maxNameLength
        #expect(AddToPlaylistModel.nameIssue("") == .empty)
        #expect(AddToPlaylistModel.nameIssue(" \n ") == .empty)
        #expect(AddToPlaylistModel.nameIssue("  周末  ") == nil)
        #expect(AddToPlaylistModel.nameIssue(String(repeating: "歌", count: limit)) == nil)
        #expect(AddToPlaylistModel.nameIssue(" " + String(repeating: "歌", count: limit) + " ") == nil)
        #expect(AddToPlaylistModel.nameIssue(String(repeating: "歌", count: limit + 1)) == .tooLong)

        let h = LibraryWriteHarness()
        let model = AddToPlaylistModel(tracks: h.refs([1]), gateway: h.gateway)
        model.newPlaylistName = "   "
        #expect(!model.canCreatePlaylist)
        model.chooseNewPlaylist()
        #expect(!model.isAwaitingConfirmation)
        #expect(model.pendingDestination == nil)
    }

    @Test("没有选中歌曲时不能提交")
    func emptySelectionCannotSubmit() async throws {
        let h = LibraryWriteHarness()
        _ = await h.gateway.createPlaylist(name: "A", tracks: [])
        let model = AddToPlaylistModel(tracks: [], gateway: h.gateway)
        #expect(!model.canSubmit)
        model.newPlaylistName = "周末"
        #expect(!model.canCreatePlaylist)

        model.chooseNewPlaylist()
        model.choose(try #require(model.playlists.first))
        await model.confirm()
        #expect(model.pendingDestination == nil)
        #expect(model.stage == .choosing)
        #expect(h.client.calls.count == 1)
    }

    @Test("规则同步的歌单不出现在列表里")
    func excludesRuleBoundPlaylists() async throws {
        let h = LibraryWriteHarness()
        let manual = try #require(await h.gateway.createPlaylist(name: "手动", tracks: []).playlistID)
        _ = await h.gateway.createPlaylist(name: "规则", tracks: [], sourceRuleID: UUID())
        let model = AddToPlaylistModel(tracks: h.refs([1]), gateway: h.gateway)
        #expect(model.playlists.map(\.id) == [manual])
        #expect(h.gateway.appCreatedPlaylists().count == 2)
    }
}
#endif

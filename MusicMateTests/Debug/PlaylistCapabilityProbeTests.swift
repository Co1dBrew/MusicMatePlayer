#if DEBUG_PANEL
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

struct FakeProbeFailure: Error {}

/// 假的资料库写入客户端：内存里的歌单。`edit(_:items:)` 按 `editReplaces` 替换或追加，
/// `keepsOrder = false` 时按 ID 排序（模拟忽略传入顺序）；`failing` 里的调用抛错。
@MainActor
final class FakePlaylistCapabilityClient: PlaylistCapabilityClient {
    var unavailable: String?
    var songIDs = ["s1", "s2", "s3"]
    var editReplaces = true
    var keepsOrder = true
    /// songs / create / add / editItems / editDetails / read
    var failing: Set<String> = []
    private(set) var calls: [String] = []
    private var playlists: [String: PlaylistProbeContents] = [:]

    func unavailableReason() -> String? { unavailable }

    func librarySongs(limit: Int) async throws -> [PlaylistProbeSong] {
        try record("songs")
        return songIDs.prefix(limit).map { PlaylistProbeSong(id: $0) }
    }

    func createPlaylist(name: String, description: String, items: [PlaylistProbeSong]) async throws -> PlaylistProbeHandle {
        try record("create")
        let handle = PlaylistProbeHandle(id: "p\(playlists.count + 1)")
        playlists[handle.id] = PlaylistProbeContents(name: name, description: description, itemIDs: items.map(\.id))
        return handle
    }

    func add(_ song: PlaylistProbeSong, to playlist: PlaylistProbeHandle) async throws {
        try record("add")
        playlists[playlist.id]?.itemIDs.append(song.id)
    }

    func edit(_ playlist: PlaylistProbeHandle, items: [PlaylistProbeSong]) async throws {
        try record("editItems")
        let ids = keepsOrder ? items.map(\.id) : items.map(\.id).sorted()
        if editReplaces {
            playlists[playlist.id]?.itemIDs = ids
        } else {
            playlists[playlist.id]?.itemIDs += ids
        }
    }

    func edit(_ playlist: PlaylistProbeHandle, name: String, description: String) async throws {
        try record("editDetails")
        playlists[playlist.id]?.name = name
        playlists[playlist.id]?.description = description
    }

    func readBack(_ playlist: PlaylistProbeHandle) async throws -> PlaylistProbeContents {
        if failing.contains("read") { throw FakeProbeFailure() }
        guard let contents = playlists[playlist.id] else { throw FakeProbeFailure() }
        return contents
    }

    private func record(_ call: String) throws {
        calls.append(call)
        if failing.contains(call) { throw FakeProbeFailure() }
    }
}

// MARK: - 判定纯函数

struct PlaylistCapabilityVerdictTests {
    @Test func replaceRecommendsBranchA() {
        #expect(PlaylistCapabilityVerdict.recommend(createSucceeded: true, appendSupported: true, editItems: .replaces) == .branchA)
        #expect(PlaylistCapabilityVerdict.recommend(createSucceeded: true, appendSupported: false, editItems: .replaces) == .branchA)
    }

    @Test func appendOnlyRecommendsBranchB() {
        #expect(PlaylistCapabilityVerdict.recommend(createSucceeded: true, appendSupported: true, editItems: .appends) == .branchB)
        #expect(PlaylistCapabilityVerdict.recommend(createSucceeded: true, appendSupported: false, editItems: .appends) == .branchB)
        #expect(PlaylistCapabilityVerdict.recommend(createSucceeded: true, appendSupported: true, editItems: .unknown) == .branchB)
    }

    @Test func failedEditFallsBackToAppendOrUndetermined() {
        #expect(PlaylistCapabilityVerdict.recommend(createSucceeded: true, appendSupported: true, editItems: nil) == .branchB)
        #expect(PlaylistCapabilityVerdict.recommend(createSucceeded: true, appendSupported: false, editItems: nil) == .undetermined)
        #expect(PlaylistCapabilityVerdict.recommend(createSucceeded: true, appendSupported: false, editItems: .unknown) == .undetermined)
    }

    @Test func everythingFailedIsUndetermined() {
        #expect(PlaylistCapabilityVerdict.recommend(createSucceeded: false, appendSupported: false, editItems: nil) == .undetermined)
        // 创建失败时其余结果不可信。
        #expect(PlaylistCapabilityVerdict.recommend(createSucceeded: false, appendSupported: true, editItems: .replaces) == .undetermined)
    }

    @Test func editBehaviorDistinguishesReplaceFromAppend() {
        #expect(PlaylistCapabilityVerdict.editBehavior(before: ["a", "b"], sent: ["c"], after: ["c"]) == .replaces)
        #expect(PlaylistCapabilityVerdict.editBehavior(before: ["a", "b"], sent: ["c"], after: ["a", "b", "c"]) == .appends)
        #expect(PlaylistCapabilityVerdict.editBehavior(before: ["a", "b"], sent: ["c"], after: ["a"]) == .unknown)
        // 修改前为空时无法区分。
        #expect(PlaylistCapabilityVerdict.editBehavior(before: [], sent: ["c"], after: ["c"]) == .unknown)
        // 只有一首歌时传入原有的那首：替换后仍 1 首，追加后 2 首。
        #expect(PlaylistCapabilityVerdict.editBehavior(before: ["a"], sent: ["a"], after: ["a"]) == .replaces)
        #expect(PlaylistCapabilityVerdict.editBehavior(before: ["a"], sent: ["a"], after: ["a", "a"]) == .appends)
        #expect(PlaylistCapabilityVerdict.appendWorked(before: ["a"], added: "b", after: ["a", "b"]))
        #expect(!PlaylistCapabilityVerdict.appendWorked(before: ["a"], added: "b", after: ["a"]))
    }

    @Test func reorderBehaviorClassification() {
        #expect(PlaylistCapabilityVerdict.reorderBehavior(before: ["c"], sent: ["b", "a"], after: ["b", "a"]) == .followsOrder)
        #expect(PlaylistCapabilityVerdict.reorderBehavior(before: ["a", "b"], sent: ["b", "a"], after: ["a", "b", "b", "a"]) == .appended)
        #expect(PlaylistCapabilityVerdict.reorderBehavior(before: ["c"], sent: ["b", "a"], after: ["a", "b"]) == .orderIgnored)
        #expect(PlaylistCapabilityVerdict.reorderBehavior(before: ["b", "a"], sent: ["b", "a"], after: ["b", "a"]) == .inconclusive)
    }
}

// MARK: - 完整探测流程（假客户端）

@MainActor
struct PlaylistCapabilityProbeTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private func run(_ client: FakePlaylistCapabilityClient) async -> PlaylistCapabilityReport {
        await PlaylistCapabilityProbe(client: client).run(at: date, context: "test")
    }

    @Test func replacingClientRecommendsBranchA() async throws {
        let client = FakePlaylistCapabilityClient()
        let report = await run(client)
        #expect(report.recommendation == .branchA)
        #expect(report.editItemsBehavior == .replaces)
        #expect(report.results.map(\.step) == PlaylistCapabilityStep.allCases)
        #expect(report.results.allSatisfy { $0.outcome == .supported })
        #expect(report.failureReason == nil)
        let name = try #require(report.playlistName)
        #expect(name == PlaylistCapabilityProbe.playlistName(at: date) + "（已改名）")
        #expect(name.hasPrefix("MusicMate 能力探测 "))
        #expect(client.calls == ["songs", "create", "add", "editItems", "editItems", "editDetails"])
        #expect(report.exportText.contains("推荐同步分支 A（替换）"))
        #expect(report.exportText.contains("| add(_:to:) 追加 | 支持 |"))
    }

    @Test func appendingClientRecommendsBranchB() async {
        let client = FakePlaylistCapabilityClient()
        client.editReplaces = false
        let report = await run(client)
        #expect(report.editItemsBehavior == .appends)
        #expect(report.result(for: .editItems)?.outcome == .supported)
        #expect(report.result(for: .reorderItems)?.outcome == .unsupported)
        #expect(report.recommendation == .branchB)
    }

    @Test func orderIgnoringReplaceStillRecommendsBranchA() async {
        let client = FakePlaylistCapabilityClient()
        client.keepsOrder = false
        let report = await run(client)
        #expect(report.editItemsBehavior == .replaces)
        #expect(report.result(for: .reorderItems)?.outcome == .unsupported)
        #expect(report.recommendation == .branchA)
    }

    @Test func failedEditFallsBackToBranchB() async {
        let client = FakePlaylistCapabilityClient()
        client.failing = ["editItems"]
        let report = await run(client)
        #expect(report.result(for: .editItems)?.outcome == .failed)
        #expect(report.result(for: .editItems)?.error != nil)
        #expect(report.result(for: .appendItem)?.outcome == .supported)
        #expect(report.result(for: .editDetails)?.outcome == .supported)
        #expect(report.editItemsBehavior == nil)
        #expect(report.recommendation == .branchB)
    }

    @Test func failedEditAndAppendIsUndetermined() async {
        let client = FakePlaylistCapabilityClient()
        client.failing = ["editItems", "add"]
        let report = await run(client)
        #expect(report.result(for: .appendItem)?.outcome == .failed)
        #expect(report.recommendation == .undetermined)
    }

    @Test func failedCreateSkipsEverythingElse() async {
        let client = FakePlaylistCapabilityClient()
        client.failing = ["create"]
        let report = await run(client)
        #expect(report.recommendation == .undetermined)
        #expect(report.result(for: .createPlaylist)?.outcome == .failed)
        #expect(report.results.count == PlaylistCapabilityStep.allCases.count)
        #expect(report.results.dropFirst().allSatisfy { $0.outcome == .skipped })
        #expect(report.failureReason?.hasPrefix("创建歌单失败") == true)
        #expect(report.playlistName == nil)
        #expect(client.calls == ["songs", "create"])
    }

    @Test func unavailableClientDoesNotWrite() async {
        let client = FakePlaylistCapabilityClient()
        client.unavailable = "模拟器上没有 Apple Music 资料库"
        let report = await run(client)
        #expect(report.recommendation == .undetermined)
        #expect(report.failureReason == "模拟器上没有 Apple Music 资料库")
        #expect(client.calls.isEmpty)
        #expect(report.results.allSatisfy { $0.outcome == .skipped })
    }

    @Test func emptyLibraryIsUndetermined() async {
        let client = FakePlaylistCapabilityClient()
        client.songIDs = []
        let report = await run(client)
        #expect(report.recommendation == .undetermined)
        #expect(report.failureReason?.contains("没有歌曲") == true)
        #expect(client.calls == ["songs"])
    }

    @Test func modelSavesAndReloadsReport() async throws {
        let environment = makeDebugTestEnvironment()
        let model = DebugPanelModel(environment: environment)
        await model.runCapabilityProbe(client: FakePlaylistCapabilityClient(), at: date)
        #expect(!model.isProbing)
        let report = try #require(model.capabilityReport)
        #expect(report.recommendation == .branchA)
        let saved = try #require(environment.store.load(PlaylistCapabilityReport.self, forKey: .playlistCapabilityReport))
        #expect(saved == report)
        let reopened = DebugPanelModel(environment: environment)
        #expect(reopened.capabilityReport == nil)
        reopened.loadSavedCapabilityReport()
        #expect(reopened.capabilityReport == report)
    }
}
#endif

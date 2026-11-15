import Foundation
import MusicMateCore
import Observation

/// “加入歌单”面板的流程（PRD FR-LIB-04 前半，不是 Pro）：
/// 选目标（本 App 创建、不绑定规则的歌单，或新建）→ 确认 → 经 `PlaylistWriteGateway` 分批写入（进度）→ 结果（重试 / 去设置）。
///
/// - 新建的歌单由网关登记到 `AppCreatedPlaylistStore`（`sourceRuleID` 为 nil），这里不再登记。
/// - 规则同步的歌单（`sourceRuleID != nil`）不列出：下次同步可能覆盖手动加入的歌。
/// - 只在所选曲目内部去重；不读回歌单去重（已在歌单里的歌会再加一次，行为待 M0 W2 / W10 确认）。
/// - 重试只写还没写入的部分（`PlaylistWriteReport.pendingTracks`）：新歌单已建好时追加到它，建歌单那一步就失败时重新新建。
@Observable
final class AddToPlaylistModel {
    /// 写入目标。
    nonisolated enum Destination: Hashable, Sendable {
        case existing(AppCreatedPlaylist)
        case new(name: String)

        var name: String {
            switch self {
            case let .existing(playlist): playlist.name
            case let .new(name): name
            }
        }

        var isNew: Bool {
            if case .new = self { true } else { false }
        }
    }

    nonisolated enum Stage: Hashable, Sendable {
        case choosing
        case writing(Destination)
        case finished(AddToPlaylistResult)
    }

    /// 新歌单名称的问题。
    nonisolated enum NameIssue: Hashable, Sendable {
        case empty
        case tooLong

        var message: String {
            switch self {
            case .empty: String(localized: "请填写歌单名称。")
            case .tooLong: String(localized: "歌单名称不能超过 \(AddToPlaylistModel.maxNameLength) 个字。")
            }
        }
    }

    /// 新歌单名称上限（去掉首尾空白后的字符数；规则名称没有上限，取与主题名称相同的 40）。
    nonisolated static let maxNameLength = 40

    /// 要加入的曲目（所选顺序，已去重）。
    let tracks: [TrackRef]
    /// 可加入的歌单：本 App 创建、不绑定规则，最近创建的在前。
    private(set) var playlists: [AppCreatedPlaylist] = []
    var newPlaylistName = ""
    private(set) var stage: Stage = .choosing
    /// 等待确认的目标（`choose` / `chooseNewPlaylist` 设定，`confirm` 执行）。
    private(set) var pendingDestination: Destination?
    /// 确认弹窗是否显示。
    var isAwaitingConfirmation = false
    /// 已写入的曲目数（含之前几次），写入中随进度更新。
    private(set) var writtenCount = 0

    @ObservationIgnored private let gateway: PlaylistWriteGateway
    @ObservationIgnored private var written: [TrackRef] = []
    @ObservationIgnored private var skipped: [TrackRef] = []

    /// - Parameter suggestedName: 新歌单名称的预填值（本机歌单导入时用它的名称；超过上限的部分截掉）。
    init(tracks: [TrackRef], gateway: PlaylistWriteGateway, suggestedName: String = "") {
        var seen = Set<TrackRef>()
        self.tracks = tracks.filter { seen.insert($0).inserted }
        self.gateway = gateway
        newPlaylistName = String(suggestedName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxNameLength))
        reloadPlaylists()
    }

    var isWriting: Bool {
        if case .writing = stage { true } else { false }
    }

    var result: AddToPlaylistResult? {
        if case let .finished(result) = stage { result } else { nil }
    }

    /// 写完且没有失败（面板关闭后调用方退出选择模式）。
    var didFinishSuccessfully: Bool { result?.succeeded == true }

    /// 还在选目标，且有曲目可加。
    var canSubmit: Bool { stage == .choosing && !tracks.isEmpty }

    var newNameIssue: NameIssue? { Self.nameIssue(newPlaylistName) }

    var canCreatePlaylist: Bool { canSubmit && newNameIssue == nil }

    /// 名称校验：去掉首尾空白后不能为空，不超过 `maxNameLength` 个字符。
    nonisolated static func nameIssue(_ name: String) -> NameIssue? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        if trimmed.count > maxNameLength { return .tooLong }
        return nil
    }

    func reloadPlaylists() {
        playlists = gateway.appCreatedPlaylists().filter { $0.sourceRuleID == nil }
    }

    /// 选已有歌单：弹出确认，不写入。
    func choose(_ playlist: AppCreatedPlaylist) {
        guard canSubmit else { return }
        requestConfirmation(.existing(playlist))
    }

    /// 新建歌单（名称去掉首尾空白）：弹出确认，不写入。
    func chooseNewPlaylist() {
        guard canCreatePlaylist else { return }
        requestConfirmation(.new(name: newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    /// 确认后写入。
    func confirm() async {
        isAwaitingConfirmation = false
        guard canSubmit, let destination = pendingDestination else { return }
        pendingDestination = nil
        switch destination {
        case let .existing(playlist):
            await run(tracks, destination: destination, playlistID: playlist.id)
        case .new:
            await run(tracks, destination: destination, playlistID: nil)
        }
    }

    /// 失败后重试：只写还没写入的曲目。
    func retry() async {
        guard let result, result.canRetry else { return }
        await run(result.pendingTracks, destination: result.destination, playlistID: result.playlistID)
    }

    private func requestConfirmation(_ destination: Destination) {
        pendingDestination = destination
        isAwaitingConfirmation = true
    }

    private func run(_ refs: [TrackRef], destination: Destination, playlistID: String?) async {
        stage = .writing(destination)
        let base = written.count
        writtenCount = base
        let onProgress: (PlaylistWriteProgress) -> Void = { [weak self] progress in
            self?.writtenCount = base + progress.writtenTracks.count
        }
        let report: PlaylistWriteReport
        if let playlistID {
            report = await gateway.append(refs, to: playlistID, onProgress: onProgress)
        } else {
            report = await gateway.createPlaylist(name: destination.name, tracks: refs, onProgress: onProgress)
        }
        written += report.writtenTracks
        skipped += report.skippedTracks
        writtenCount = written.count
        stage = .finished(AddToPlaylistResult(
            destination: destination,
            playlistID: report.playlistID ?? playlistID,
            writtenCount: written.count,
            skippedCount: skipped.count,
            pendingTracks: report.failure == nil ? [] : report.pendingTracks,
            failure: report.failure
        ))
        reloadPlaylists()
    }
}

/// 一次“加入歌单”的结果（含之前几次重试已写入的）。
nonisolated struct AddToPlaylistResult: Hashable, Sendable {
    let destination: AddToPlaylistModel.Destination
    /// 目标歌单 ID；新建那一步就失败时为 nil。
    let playlistID: String?
    /// 已加入的曲目数。
    let writtenCount: Int
    /// 在资料库里解析不到而跳过的曲目数。
    let skippedCount: Int
    /// 还没写入的曲目（成功时为空）。
    let pendingTracks: [TrackRef]
    let failure: LibraryWriteError?

    var succeeded: Bool { failure == nil }

    /// 权限类失败：给“去设置”。
    var offersSettings: Bool { failure == .notAuthorized }

    /// 可以重试：网络、未知、权限（去设置打开后回来再试）类失败，且还有没写入的曲目或歌单还没建成。
    /// 歌单已被删除、不是本 App 创建的不重试。
    var canRetry: Bool {
        guard let failure else { return false }
        switch failure {
        case .network, .unknown, .cancelled, .notAuthorized:
            return !pendingTracks.isEmpty || playlistID == nil
        case .playlistNotFound, .notAppCreated, .replaceUnavailable, .invalidName:
            return false
        }
    }
}

/// “加入歌单”面板的文案（纯函数）。
enum AddToPlaylistText {
    static func selectionSummary(count: Int) -> String {
        String(localized: "将把所选的 \(count) 首歌加入歌单。")
    }

    static func confirmationMessage(_ destination: AddToPlaylistModel.Destination, count: Int) -> String {
        switch destination {
        case let .existing(playlist):
            String(localized: "将把 \(count) 首歌加入“\(playlist.name)”。")
        case let .new(name):
            String(localized: "将在你的资料库中新建歌单“\(name)”，并加入 \(count) 首歌。MusicMate 无法删除歌单，如需删除请在“音乐”App 中操作。")
        }
    }

    static func destinationTitle(_ destination: AddToPlaylistModel.Destination) -> String {
        destination.isNew
            ? String(localized: "新建歌单“\(destination.name)”")
            : String(localized: "加入“\(destination.name)”")
    }

    static func createdLine(_ date: Date) -> String {
        String(localized: "创建于 \(date.formatted(date: .abbreviated, time: .omitted))")
    }

    static func resultTitle(_ result: AddToPlaylistResult) -> String {
        if result.succeeded {
            return result.writtenCount > 0 ? String(localized: "已加入歌单") : String(localized: "没有加入任何歌曲")
        }
        return result.writtenCount > 0 ? String(localized: "部分歌曲未加入") : String(localized: "未能加入歌单")
    }

    /// 结果明细：已加入、跳过、还没加入（失败原因另行显示）。
    static func summaryLines(_ result: AddToPlaylistResult) -> [String] {
        var lines: [String] = []
        if result.writtenCount > 0 {
            lines.append(String(localized: "已把 \(result.writtenCount) 首歌加入“\(result.destination.name)”。"))
        }
        if result.skippedCount > 0 {
            lines.append(String(localized: "\(result.skippedCount) 首在资料库中找不到，已跳过。"))
        }
        if !result.succeeded, !result.pendingTracks.isEmpty {
            lines.append(String(localized: "还有 \(result.pendingTracks.count) 首没有加入。"))
        }
        if lines.isEmpty {
            lines.append(String(localized: "没有可以加入的歌曲。"))
        }
        return lines
    }

    /// 重试按钮下的说明。
    static func retryFootnote(_ result: AddToPlaylistResult) -> String {
        result.playlistID == nil
            ? String(localized: "歌单还没有建成，重试会重新新建。如果“音乐”App 里已经出现这个歌单，就不必重试。")
            : String(localized: "重试只补写还没写入的歌曲，不会重复添加。")
    }
}

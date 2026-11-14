import Foundation
import MusicMateCore
import Observation

/// "同步到 Apple Music 歌单"的界面流程（PRD 流程 E、E2E-09）：
/// 准备（不写入）→ 确认面板（影响范围、分支说明）→ 二次确认 → 执行 → 结果面板（每批明细、失败原因、重试）。
/// 不需要写入的准备（已是最新 / 没有命中 / 规则需修改）直接给出说明。
@Observable
final class SmartRuleSyncFlow {
    nonisolated enum Stage: Sendable {
        case idle
        /// 需要写入：展示影响范围，等用户确认。
        case reviewing(SyncPreparation)
        /// 不需要写入：已是最新 / 没有命中 / 规则需修改。
        case notice(SyncPreparation)
        case syncing(SyncPreparation)
        case finished(SmartSyncResult)
    }

    private(set) var stage: Stage = .idle
    /// 二次确认（确认面板上点"同步"后弹出）。
    var isAwaitingFinalConfirmation = false
    /// 新建歌单时的名称（确认面板可修改）。
    var playlistName = ""

    @ObservationIgnored private let service: SmartPlaylistSyncService
    @ObservationIgnored private var rule: SmartRule?
    @ObservationIgnored private var evaluation: RuleEvaluation?

    init(service: SmartPlaylistSyncService) {
        self.service = service
    }

    var isPresented: Bool {
        if case .idle = stage { false } else { true }
    }

    var isSyncing: Bool {
        if case .syncing = stage { true } else { false }
    }

    var preparation: SyncPreparation? {
        switch stage {
        case let .reviewing(preparation), let .notice(preparation), let .syncing(preparation): preparation
        case .idle, .finished: nil
        }
    }

    var result: SmartSyncResult? {
        if case let .finished(result) = stage { result } else { nil }
    }

    /// 权限类失败：给"去设置"。
    var offersSettings: Bool {
        result?.failure == .write(.notAuthorized)
    }

    /// 分支 B（只增不减）且已有目标歌单时，可"另存为新歌单"。
    var offersSaveAsNew: Bool {
        guard let preparation, preparation.mode.offersSaveAsNew, !preparation.isSaveAsNew else { return false }
        switch preparation.kind {
        case .updatePlaylist, .upToDate: return true
        case .createPlaylist, .nothingMatched, .ruleNeedsChanges: return false
        }
    }

    /// 点"同步到 Apple Music 歌单"：只准备，不写入。
    func begin(rule: SmartRule, evaluation: RuleEvaluation) {
        self.rule = rule
        self.evaluation = evaluation
        present(service.prepare(rule: rule, evaluation: evaluation))
    }

    /// 分支 B："另存为新歌单"（只含当前命中的新歌单，成为该规则的同步目标）。
    func beginSaveAsNew() {
        guard let rule, let evaluation else { return }
        present(service.saveAsNewPlaylist(rule: rule, evaluation: evaluation))
    }

    /// 确认面板上点"同步"：弹出二次确认。
    func requestConfirmation() {
        guard case .reviewing = stage else { return }
        isAwaitingFinalConfirmation = true
    }

    /// 二次确认后执行。
    func confirm() async {
        isAwaitingFinalConfirmation = false
        guard case var .reviewing(preparation) = stage else { return }
        if case .createPlaylist = preparation.kind {
            let name = playlistName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { preparation.playlistName = name }
        }
        await run(preparation)
    }

    /// 失败后"重试"：重新准备；目标歌单不变时直接执行（用户已确认过），目标变了（如原歌单被删、要新建）回到确认面板。
    func retry() async {
        guard let previous = result, previous.canRetry, let rule, let evaluation else { return }
        let preparation = service.prepare(rule: rule, evaluation: evaluation)
        if preparation.requiresWrite, preparation.destinationPlaylistID == previous.playlistID {
            await run(preparation)
        } else {
            present(preparation)
        }
    }

    /// 关闭面板（写入中不能关闭）。
    func dismiss() {
        guard !isSyncing else { return }
        stage = .idle
        isAwaitingFinalConfirmation = false
    }

    private func present(_ preparation: SyncPreparation) {
        playlistName = preparation.playlistName
        isAwaitingFinalConfirmation = false
        stage = preparation.requiresWrite ? .reviewing(preparation) : .notice(preparation)
    }

    private func run(_ preparation: SyncPreparation) async {
        stage = .syncing(preparation)
        let result = await service.execute(preparation)
        stage = .finished(result)
    }
}

/// 同步界面的文案（纯函数；用到 App 侧 `PlaylistSyncMode` 扩展，主线程调用）。
enum SmartSyncText {
    /// Apple Music 歌单不会自动更新的说明（规则视图与确认面板都显示）。
    static var staticPlaylistNote: String {
        String(localized: "Apple Music 里的歌单不会随规则自动更新：规则命中的歌曲变化后，需要再次同步。")
    }

    static func impact(_ impact: SyncImpact) -> String {
        String(localized: "新增 \(impact.addedCount) 首 · 移除 \(impact.removedCount) 首 · 同步后共 \(impact.totalCount) 首")
    }

    static func title(_ preparation: SyncPreparation) -> String {
        switch preparation.kind {
        case .createPlaylist:
            preparation.isSaveAsNew ? String(localized: "另存为新歌单") : String(localized: "新建歌单")
        case .updatePlaylist: String(localized: "更新歌单“\(preparation.playlistName)”")
        case .upToDate: String(localized: "已是最新")
        case .nothingMatched: String(localized: "没有命中的歌曲")
        case .ruleNeedsChanges: String(localized: "规则需要修改")
        }
    }

    /// 不需要写入时的说明。
    static func noticeMessage(_ preparation: SyncPreparation) -> String {
        switch preparation.kind {
        case .upToDate:
            preparation.mode.offersSaveAsNew
                ? String(localized: "歌单“\(preparation.playlistName)”已包含当前命中的全部歌曲，不需要同步。当前同步方式只增不减：不再命中的歌曲仍留在歌单里；如需与规则一致，可以另存为新歌单。")
                : String(localized: "歌单“\(preparation.playlistName)”已与规则一致，不需要同步。")
        case .nothingMatched:
            String(localized: "规则当前没有命中任何歌曲，不会创建空歌单。可以修改条件后再同步。")
        case .ruleNeedsChanges:
            String(localized: "规则没有条件，或有无效、无法识别的条件。请先编辑规则，再同步。")
        case .createPlaylist, .updatePlaylist:
            ""
        }
    }

    /// 二次确认的说明。
    static func confirmationMessage(_ preparation: SyncPreparation, playlistName: String) -> String {
        let impact = preparation.impact
        switch preparation.kind {
        case .createPlaylist:
            return String(localized: "将在你的资料库中新建歌单“\(playlistName)”，写入 \(impact.totalCount) 首歌曲。MusicMate 无法删除歌单，如需删除请在“音乐”App 中操作。")
        case .updatePlaylist:
            return preparation.mode == .replace
                ? String(localized: "将用 \(impact.totalCount) 首歌曲替换歌单“\(preparation.playlistName)”的内容（新增 \(impact.addedCount) 首，移除 \(impact.removedCount) 首）。")
                : String(localized: "将向歌单“\(preparation.playlistName)”加入 \(impact.addedCount) 首歌曲，原有歌曲保留。")
        case .upToDate, .nothingMatched, .ruleNeedsChanges:
            return ""
        }
    }

    static func resultTitle(_ result: SmartSyncResult) -> String {
        switch result.status {
        case .succeeded: String(localized: "同步完成")
        case .upToDate: String(localized: "已是最新")
        case .failed: String(localized: "同步未完成")
        case .rejected: String(localized: "无法同步")
        }
    }

    /// 一批的结果，如"第 2 批（50 首）：失败，已写入 20 首。网络连接出现问题，请稍后重试。"
    static func batchLine(_ batch: PlaylistWriteBatch) -> String {
        let number = batch.index + 1
        let count = batch.tracks.count
        switch batch.status {
        case .notAttempted:
            return String(localized: "第 \(number) 批（\(count) 首）：未执行")
        case .succeeded:
            return batch.skipped.isEmpty
                ? String(localized: "第 \(number) 批（\(count) 首）：成功")
                : String(localized: "第 \(number) 批（\(count) 首）：成功，\(batch.skipped.count) 首在资料库中找不到，已跳过")
        case let .failed(error):
            return String(localized: "第 \(number) 批（\(count) 首）：失败，已写入 \(batch.written.count) 首。\(error.errorDescription ?? "")")
        }
    }
}

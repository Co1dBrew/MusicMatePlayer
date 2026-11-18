import Foundation
import MusicMateCore
import Observation

// MARK: - 准备与结果

/// 一次规则歌单同步的准备结果（流程 E：预览影响范围 → 二次确认 → `execute`）。
/// 由 `SmartPlaylistSyncService.prepare` / `saveAsNewPlaylist` 生成，原样交回 `execute(_:)`。
nonisolated struct SyncPreparation: Sendable, Hashable, Identifiable {
    nonisolated enum Kind: Sendable, Hashable {
        /// 新建歌单：首次同步、另存为新歌单、原歌单已不存在。
        case createPlaylist
        /// 写入已有的歌单。
        case updatePlaylist(id: String)
        /// 已是最新（同一快照或没有要增删的），不要提交。
        case upToDate(playlistID: String)
        /// 规则没有命中任何歌曲：不新建空歌单。
        case nothingMatched
        /// 规则有阻断警告（没有条件、条件无效或无法识别）：先修改规则。
        case ruleNeedsChanges
    }

    let id: UUID
    let ruleID: UUID
    let kind: Kind
    let mode: PlaylistSyncMode
    /// 是否"另存为新歌单"（分支 B 的干净快照）。
    let isSaveAsNew: Bool
    /// 新建歌单用的名称（默认取规则标题，另存为新歌单时带时间；界面可在确认前修改）。
    var playlistName: String
    /// 本次命中（写入顺序）。
    let matched: [TrackRef]
    let plan: SyncPlan
    /// 规则字段未知、没有计入命中的歌曲数（界面提示，不写入）。
    let unknownCount: Int
    let preparedAt: Date

    /// 是否需要写入（需二次确认后 `execute`）。
    var requiresWrite: Bool {
        switch kind {
        case .createPlaylist, .updatePlaylist: true
        case .upToDate, .nothingMatched, .ruleNeedsChanges: false
        }
    }

    /// 影响范围（二次确认用）：新增、移除（只有分支 A）、同步后的曲目数。
    var impact: SyncImpact { plan.impact }

    /// 目标歌单（新建前为 nil）。
    var destinationPlaylistID: String? {
        switch kind {
        case let .updatePlaylist(id), let .upToDate(id): id
        case .createPlaylist, .nothingMatched, .ruleNeedsChanges: nil
        }
    }
}

/// 同步没有完成的原因。
nonisolated enum SmartSyncFailure: Error, Sendable, Hashable, LocalizedError {
    /// 这条规则正在同步（防重复提交）。
    case alreadyInProgress
    /// 规则没有命中任何歌曲。
    case nothingToSync
    /// 规则需要先修改。
    case ruleNeedsChanges
    /// 准备结果已过期（目标歌单的记录已不在，或规则已删除）：重新 `prepare`。
    case preparationOutdated
    /// 写入失败（`PlaylistWriteGateway` 归类）。
    case write(LibraryWriteError)

    /// 界面是否提供"重试"（重试 = 重新 `prepare` 再 `execute`）。
    var allowsRetry: Bool {
        switch self {
        case .write(.network), .write(.unknown), .write(.playlistNotFound): true
        default: false
        }
    }

    var logCode: String {
        switch self {
        case .alreadyInProgress: "alreadyInProgress"
        case .nothingToSync: "nothingToSync"
        case .ruleNeedsChanges: "ruleNeedsChanges"
        case .preparationOutdated: "preparationOutdated"
        case let .write(error): error.logCode
        }
    }

    var errorDescription: String? {
        switch self {
        case .alreadyInProgress: String(localized: "这条规则正在同步，请等它完成。")
        case .nothingToSync: String(localized: "规则当前没有命中任何歌曲，没有创建歌单。")
        case .ruleNeedsChanges: String(localized: "规则没有条件，或有无效、无法识别的条件，请先修改规则再同步。")
        case .preparationOutdated: String(localized: "同步信息已过期，请重新同步。")
        case .write(.playlistNotFound): String(localized: "目标歌单已不存在（可能已在“音乐”App 中删除）。再次同步会新建歌单。")
        case let .write(error): error.errorDescription
        }
    }
}

/// 一次同步的结果明细。
nonisolated struct SmartSyncResult: Sendable, Hashable {
    nonisolated enum Status: String, Sendable, Hashable {
        /// 全部写入成功。
        case succeeded
        /// 已是最新，没有写入。
        case upToDate
        /// 写入失败；已写入的部分已记录，重试只补写剩下的。
        case failed
        /// 没有执行（见 `failure`）。
        case rejected
    }

    let ruleID: UUID
    let preparationID: UUID
    let status: Status
    let mode: PlaylistSyncMode
    let playlistID: String?
    /// 每批结果（未执行写入时为空）。
    let batches: [PlaylistWriteBatch]
    let failure: SmartSyncFailure?
    let writtenCount: Int
    /// 在资料库里找不到而跳过的曲目数。
    let skippedCount: Int
    /// 没写入的曲目数。
    let pendingCount: Int
    /// 写入成功但同步记录没能保存（磁盘问题）：再次同步可能重复追加。
    let recordSaveFailed: Bool

    init(
        preparation: SyncPreparation,
        status: Status,
        playlistID: String? = nil,
        report: PlaylistWriteReport? = nil,
        failure: SmartSyncFailure? = nil,
        recordSaveFailed: Bool = false
    ) {
        ruleID = preparation.ruleID
        preparationID = preparation.id
        self.status = status
        mode = preparation.mode
        self.playlistID = playlistID
        batches = report?.batches ?? []
        self.failure = failure
        writtenCount = report?.writtenTracks.count ?? 0
        skippedCount = report?.skippedTracks.count ?? 0
        pendingCount = report?.pendingTracks.count ?? 0
        self.recordSaveFailed = recordSaveFailed
    }

    var canRetry: Bool { status == .failed && (failure?.allowsRetry ?? false) }

    /// 失败的那一批的序号（从 0 开始）。
    var failedBatchIndex: Int? {
        batches.first { batch in
            if case .failed = batch.status { true } else { false }
        }?.index
    }

    /// 一句话结果（中文）。
    var summary: String {
        switch status {
        case .succeeded:
            skippedCount > 0
                ? String(localized: "已同步 \(writtenCount) 首，另有 \(skippedCount) 首在资料库中找不到，已跳过。")
                : String(localized: "已同步 \(writtenCount) 首。")
        case .upToDate:
            String(localized: "歌单已是最新。")
        case .failed:
            String(localized: "已写入 \(writtenCount) 首，\(pendingCount) 首未写入。") + (failure?.errorDescription ?? "")
        case .rejected:
            failure?.errorDescription ?? ""
        }
    }
}

// MARK: - 服务

/// 规则歌单同步（PRD FR-LIB-02、流程 E、E2E-09），经 `PlaylistWriteGateway` 写入：
/// 1. `prepare(rule:evaluation:)`：按同步记录与当前分支（`SyncBranchPolicy`）规划，给出影响范围供二次确认；同一快照 → 已是最新。
/// 2. `execute(_:)`：执行前以最新记录重新规划；**每批成功后立即**保存 `PlaylistSyncRecord`（没写完时快照哈希带
///    `partialSnapshotPrefix`），失败后再同步只补写剩下的，不重复追加。
/// 3. 写入失败、权限受限时不碰规则，已有记录只会前进到已写入的部分；歌单被用户删除 → 清掉该记录，下次准备为新建。
/// 同一规则执行中再次调用直接拒绝；重复提交同一准备得到"已是最新"。
@Observable
final class SmartPlaylistSyncService {
    /// 没写完的同步记录在快照哈希前加的前缀：与任何真实快照都不同，重试时按已写入的部分重新规划。
    nonisolated static let partialSnapshotPrefix = "partial:"

    let branchPolicy: SyncBranchPolicy
    /// 正在同步的规则。
    private(set) var activeRuleIDs: Set<UUID> = []
    /// 各规则最近一次执行的结果（重复提交被拒绝的不记）。
    private(set) var lastResults: [UUID: SmartSyncResult] = [:]

    @ObservationIgnored private let gateway: PlaylistWriteGateway
    @ObservationIgnored private let records: PlaylistSyncRecordStore
    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private let now: () -> Date
    /// 准备 ID → 它新建的歌单（重复提交同一准备时改为写入这个歌单）。
    @ObservationIgnored private var createdPlaylists: [UUID: String] = [:]
    /// 已删除的规则（之后不再同步，进行中的同步也不再保存记录）。
    @ObservationIgnored private var removedRuleIDs: Set<UUID> = []

    init(
        gateway: PlaylistWriteGateway,
        records: PlaylistSyncRecordStore,
        branchPolicy: SyncBranchPolicy,
        log: AppLog,
        now: @escaping () -> Date = { .now }
    ) {
        self.gateway = gateway
        self.records = records
        self.branchPolicy = branchPolicy
        self.log = log
        self.now = now
    }

    /// 当前同步方式（A 替换 / B 只增不减）。
    var mode: PlaylistSyncMode { branchPolicy.mode }

    func isSyncing(ruleID: UUID) -> Bool {
        activeRuleIDs.contains(ruleID)
    }

    /// 规则当前的同步记录（最近同步、且目标仍登记为本 App 创建的那条）。
    func currentRecord(forRule ruleID: UUID) -> PlaylistSyncRecord? {
        records.records(forRule: ruleID).first { gateway.isAppCreated($0.destinationPlaylistID) }
    }

    /// 规则当前的目标歌单。
    func destinationPlaylist(forRule ruleID: UUID) -> AppCreatedPlaylist? {
        currentRecord(forRule: ruleID).flatMap { gateway.appCreatedPlaylist(id: $0.destinationPlaylistID) }
    }

    /// 准备同步：无记录 → 新建歌单；有记录 → `SyncPlanner.plan`，不需写入即"已是最新"。不写入、不改任何状态。
    func prepare(rule: SmartRule, evaluation: RuleEvaluation) -> SyncPreparation {
        branchPolicy.reload()
        return makePreparation(rule: rule, evaluation: evaluation, record: currentRecord(forRule: rule.id), saveAsNew: false)
    }

    /// 另存为新歌单（分支 B 的干净快照）：新建一个只含当前命中的歌单；执行成功后它成为该规则的同步目标，
    /// 旧歌单留在资料库（App 无法删除），旧记录清除。
    func saveAsNewPlaylist(rule: SmartRule, evaluation: RuleEvaluation) -> SyncPreparation {
        branchPolicy.reload()
        return makePreparation(rule: rule, evaluation: evaluation, record: nil, saveAsNew: true)
    }

    /// 执行（用户二次确认之后）。
    func execute(_ preparation: SyncPreparation) async -> SmartSyncResult {
        let ruleID = preparation.ruleID
        if activeRuleIDs.contains(ruleID) {
            log.info(.music, "smartSync rejected: alreadyInProgress")
            return SmartSyncResult(preparation: preparation, status: .rejected, failure: .alreadyInProgress)
        }
        switch preparation.kind {
        case .ruleNeedsChanges:
            return finish(SmartSyncResult(preparation: preparation, status: .rejected, failure: .ruleNeedsChanges))
        case .nothingMatched:
            return finish(SmartSyncResult(preparation: preparation, status: .rejected, failure: .nothingToSync))
        case let .upToDate(playlistID):
            return finish(SmartSyncResult(preparation: preparation, status: .upToDate, playlistID: playlistID))
        case .createPlaylist, .updatePlaylist:
            break
        }
        guard !removedRuleIDs.contains(ruleID) else {
            return finish(SmartSyncResult(preparation: preparation, status: .rejected, failure: .preparationOutdated))
        }

        // 以最新记录重新规划：接续写到一半的同步；重复提交同一快照得到"已是最新"。
        let record: PlaylistSyncRecord?
        if let created = createdPlaylists[preparation.id] {
            record = records.record(ruleID: ruleID, destinationPlaylistID: created)
            guard record != nil else {
                return finish(SmartSyncResult(preparation: preparation, status: .rejected, failure: .preparationOutdated))
            }
        } else if case let .updatePlaylist(playlistID) = preparation.kind {
            record = records.record(ruleID: ruleID, destinationPlaylistID: playlistID)
            guard record != nil else {
                return finish(SmartSyncResult(preparation: preparation, status: .rejected, failure: .preparationOutdated))
            }
        } else if preparation.isSaveAsNew {
            record = nil
        } else {
            // 准备之后已经有了目标歌单（例如上一次提交已建好）：写入它，不再新建。
            record = currentRecord(forRule: ruleID)
        }
        let plan = SyncPlanner.plan(record: record, matched: preparation.matched, mode: preparation.mode)
        guard plan.requiresWrite else {
            return finish(SmartSyncResult(preparation: preparation, status: .upToDate, playlistID: record?.destinationPlaylistID))
        }
        let tracks: [TrackRef]
        switch plan.operation {
        case let .append(refs), let .replaceAll(refs): tracks = refs
        case .noChange: tracks = []
        }

        activeRuleIDs.insert(ruleID)
        defer { activeRuleIDs.remove(ruleID) }
        log.info(.music, "smartSync start: \(plan.mode.rawValue), \(record == nil ? "create" : "update"), \(tracks.count) tracks")

        // 追加：记录 = 旧记录 + 本次已写入；替换：第一批已替换掉旧内容，记录 = 本次已写入。
        let base: [TrackRef] = plan.mode == .append ? (record?.syncedTrackKeys ?? []) : []
        let createsPlaylist = record == nil
        var recordSaveFailed = false
        let commit: (PlaylistWriteProgress) -> Void = { [self] progress in
            guard !removedRuleIDs.contains(ruleID) else { return }
            var committed = plan.committedRecord(ruleID: ruleID, destinationPlaylistID: progress.playlistID, syncedAt: now())
            committed.syncedTrackKeys = base + progress.writtenTracks
            if !progress.isFinished {
                committed.snapshotHash = Self.partialSnapshotPrefix + plan.snapshotHash
            }
            do {
                try records.save(committed)
            } catch {
                recordSaveFailed = true
                log.error(.music, "smartSync record not saved: \(AppLog.code(of: error))")
            }
            if createsPlaylist, createdPlaylists[preparation.id] == nil {
                createdPlaylists[preparation.id] = progress.playlistID
                removeRecords(ofRule: ruleID, except: progress.playlistID)
            }
        }

        let report: PlaylistWriteReport
        if let record {
            if case .replaceAll = plan.operation {
                report = await gateway.replaceAll(tracks, in: record.destinationPlaylistID, onProgress: commit)
            } else {
                report = await gateway.append(tracks, to: record.destinationPlaylistID, onProgress: commit)
            }
        } else {
            report = await gateway.createPlaylist(
                name: preparation.playlistName,
                tracks: tracks,
                description: Self.playlistDescription,
                sourceRuleID: ruleID,
                onProgress: commit
            )
        }

        if report.failure == .playlistNotFound, let playlistID = report.playlistID {
            _ = try? records.remove(ruleID: ruleID, destinationPlaylistID: playlistID)
        }
        if removedRuleIDs.contains(ruleID) {
            _ = try? records.removeAll(forRule: ruleID)
        }
        return finish(SmartSyncResult(
            preparation: preparation,
            status: report.succeeded ? .succeeded : .failed,
            playlistID: report.playlistID,
            report: report,
            failure: report.failure.map(SmartSyncFailure.write),
            recordSaveFailed: recordSaveFailed
        ))
    }

    /// 删除规则后调用（规则本身由调用方删除）：清掉该规则的全部同步记录，之后不再为它同步。
    /// 歌单留在资料库里（App 无法删除），仍登记为本 App 创建。返回删除的记录数。
    @discardableResult
    func removeSyncRecords(forRule ruleID: UUID) -> Int {
        removedRuleIDs.insert(ruleID)
        lastResults[ruleID] = nil
        do {
            return try records.removeAll(forRule: ruleID)
        } catch {
            log.error(.music, "smartSync records not removed: \(AppLog.code(of: error))")
            return 0
        }
    }

    // MARK: 内部

    private static let playlistDescription = String(localized: "由 MusicMate 智能规则创建")

    private func makePreparation(
        rule: SmartRule,
        evaluation: RuleEvaluation,
        record: PlaylistSyncRecord?,
        saveAsNew: Bool
    ) -> SyncPreparation {
        let mode = branchPolicy.mode
        let matched = evaluation.matchedRefs
        let plan = SyncPlanner.plan(record: record, matched: matched, mode: mode)
        let kind: SyncPreparation.Kind
        if rule.hasBlockingWarnings || evaluation.warnings.contains(where: \.isBlocking) {
            kind = .ruleNeedsChanges
        } else if let record {
            kind = plan.requiresWrite
                ? .updatePlaylist(id: record.destinationPlaylistID)
                : .upToDate(playlistID: record.destinationPlaylistID)
        } else if matched.isEmpty {
            kind = .nothingMatched
        } else {
            kind = .createPlaylist
        }
        let trimmed = rule.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? String(localized: "智能歌单") : trimmed
        let date = now()
        return SyncPreparation(
            id: UUID(),
            ruleID: rule.id,
            kind: kind,
            mode: mode,
            isSaveAsNew: saveAsNew,
            playlistName: saveAsNew ? "\(title)（\(date.formatted(date: .numeric, time: .shortened))）" : title,
            matched: matched,
            plan: plan,
            unknownCount: evaluation.unknownCount,
            preparedAt: date
        )
    }

    private func finish(_ result: SmartSyncResult) -> SmartSyncResult {
        lastResults[result.ruleID] = result
        let failure = result.failure.map { ", \($0.logCode)" } ?? ""
        log.info(.music, "smartSync \(result.status.rawValue): \(result.writtenCount) written, \(result.pendingCount) pending\(failure)")
        return result
    }

    /// 新建歌单成功后：该规则只保留指向新歌单的记录。只清本机登记为本 App 创建的歌单的记录：别的设备写入的歌单
    /// （iCloud 同步来的记录，FR-SYNC-01）本机不当作目标，也不清掉，否则会经同步删掉那台设备的记录，让它下次再新建一个歌单。
    private func removeRecords(ofRule ruleID: UUID, except playlistID: String) {
        for record in records.records(forRule: ruleID)
        where record.destinationPlaylistID != playlistID && gateway.isAppCreated(record.destinationPlaylistID) {
            _ = try? records.remove(ruleID: ruleID, destinationPlaylistID: record.destinationPlaylistID)
        }
    }
}

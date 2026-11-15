import Foundation
import MusicMateCore
import Observation

// MARK: - 结果

/// 一批的写入结果。
nonisolated struct PlaylistWriteBatch: Sendable, Hashable, Identifiable {
    nonisolated enum Status: Sendable, Hashable {
        case notAttempted
        case succeeded
        case failed(LibraryWriteError)
    }

    /// 批次序号（从 0 开始）。
    let index: Int
    /// 本批计划写入的曲目。
    let tracks: [TrackRef]
    var status: Status = .notAttempted
    /// 已写入的曲目（失败的批次可能写入了一部分）。
    var written: [TrackRef] = []
    /// 在资料库里解析不到而跳过的曲目。
    var skipped: [TrackRef] = []
    /// 尝试次数（含网络重试）。
    var attempts = 0

    var id: Int { index }
}

/// 一次写入操作（新建 / 追加 / 替换）的结果。写入方法不抛错：失败原因在 `failure`，已完成的批次照常列出。
nonisolated struct PlaylistWriteReport: Sendable, Hashable {
    nonisolated enum Operation: String, Sendable, Hashable {
        case create, append, replace
    }

    let operation: Operation
    /// 目标歌单 ID；新建时为新歌单的 ID（建歌单那一步就失败时为 nil）。
    var playlistID: String?
    var batches: [PlaylistWriteBatch]
    /// 失败原因；nil 表示全部成功。
    var failure: LibraryWriteError?

    var succeeded: Bool { failure == nil }
    /// 已写入的曲目（按写入顺序）。
    var writtenTracks: [TrackRef] { batches.flatMap(\.written) }
    /// 解析不到而跳过的曲目。
    var skippedTracks: [TrackRef] { batches.flatMap(\.skipped) }
    /// 没写入的曲目：失败批次里没写成的与之后各批（不含跳过的）。
    var pendingTracks: [TrackRef] {
        batches.flatMap { batch -> [TrackRef] in
            guard batch.status != .succeeded else { return [] }
            var handled = batch.written + batch.skipped
            return batch.tracks.filter { ref in
                guard let index = handled.firstIndex(of: ref) else { return true }
                handled.remove(at: index)
                return false
            }
        }
    }

    /// 失败的那一批。
    var failedBatch: PlaylistWriteBatch? {
        batches.first { batch in
            if case .failed = batch.status { true } else { false }
        }
    }
}

/// 写入进度：每批成功后（以及失败的批次写入了一部分时）回调，同步服务据此立即保存同步记录。
nonisolated struct PlaylistWriteProgress: Sendable, Hashable {
    let playlistID: String
    /// 本次操作至今已写入的曲目（累计，按写入顺序）。
    let writtenTracks: [TrackRef]
    let completedBatches: Int
    let totalBatches: Int

    /// 全部批次都已成功。
    var isFinished: Bool { completedBatches == totalBatches }
}

// MARK: - 网关

/// 资料库写入的唯一入口（PRD 12.1"资料库写操作由 PlaylistWriteGateway 统一处理权限、节流与错误恢复"；FR-LIB-03 / 04）。
///
/// - 写前检查授权；只对本 App 创建并登记在 `AppCreatedPlaylistStore` 的歌单追加 / 替换，其他 ID 直接拒绝、不发请求；
///   新建成功立即登记，发现歌单已不存在（用户删了）时注销。
/// - 所有写入先来先写、一次一个；按 `batchSize` 分批；两次写入调用之间至少间隔 `minimumWriteInterval`。
/// - 错误归类为 `LibraryWriteError`；网络类按退避重试（共 `maxAttempts` 次），追加只补没写成的部分；
///   新建歌单的调用不自动重试（可能已建成却没收到结果，重试会重复建歌单）。
/// - 没有删除歌单、移除条目（SDK 不提供）；替换只在分支 A（`SyncBranchPolicy.allowsReplace`）可用。
@Observable
final class PlaylistWriteGateway {
    nonisolated struct Configuration: Sendable, Hashable {
        /// 每批曲目数。
        var batchSize = 50
        /// 两次写入调用之间的最小间隔（节流）。
        var minimumWriteInterval: Duration = .milliseconds(300)
        /// 网络类错误的最多尝试次数（含第一次）。
        var maxAttempts = 3
        /// 第一次重试前的等待，之后每次翻倍。
        var initialBackoff: Duration = .seconds(1)

        static let standard = Configuration()
    }

    let configuration: Configuration
    /// 进行中与排队的写入操作数。
    private(set) var pendingOperationCount = 0
    /// 是否有写入在进行或排队。
    var isWriting: Bool { pendingOperationCount > 0 }
    /// 每次写入操作改动了资料库（建了歌单，或写入、替换了曲目）就加 1；资料库页观察它来刷新歌单列表。
    private(set) var libraryChangeCount = 0

    @ObservationIgnored private var client: any LibraryWriteClient
    @ObservationIgnored private let playlists: AppCreatedPlaylistStore
    @ObservationIgnored private let branchPolicy: SyncBranchPolicy
    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let isAuthorized: () -> Bool
    @ObservationIgnored private let queue = SerialWriteQueue()
    @ObservationIgnored private var lastWriteFinishedAt: ContinuousClock.Instant?

    init(
        client: any LibraryWriteClient,
        playlists: AppCreatedPlaylistStore,
        branchPolicy: SyncBranchPolicy,
        log: AppLog,
        configuration: Configuration = .standard,
        now: @escaping () -> Date = { .now },
        isAuthorized: @escaping () -> Bool
    ) {
        self.client = client
        self.playlists = playlists
        self.branchPolicy = branchPolicy
        self.log = log
        self.configuration = configuration
        self.now = now
        self.isAuthorized = isAuthorized
    }

    // MARK: 查询

    /// 本 App 创建的歌单，最近创建的在前。
    func appCreatedPlaylists() -> [AppCreatedPlaylist] {
        playlists.all()
    }

    func appCreatedPlaylist(id: String) -> AppCreatedPlaylist? {
        playlists.playlist(id: id)
    }

    func isAppCreated(_ playlistID: String) -> Bool {
        playlists.contains(playlistID)
    }

    /// 当前是否可以替换歌单内容（分支 A）。
    var allowsReplace: Bool { branchPolicy.allowsReplace }

    /// 读回本 App 创建的歌单的条目（只抛 `LibraryWriteError`；歌单已不存在时注销）。
    func entries(ofPlaylist playlistID: String) async throws -> [TrackRef] {
        guard isAuthorized() else { throw LibraryWriteError.notAuthorized }
        guard playlists.contains(playlistID) else { throw LibraryWriteError.notAppCreated }
        do {
            return try await client.playlistEntries(id: playlistID)
        } catch {
            let failure = LibraryWriteError.classify(error)
            if failure == .playlistNotFound { unregister(playlistID) }
            throw failure
        }
    }

    // MARK: 写入

    /// 新建歌单并写入 `tracks`（第一批随建歌单写入，其余逐批追加）；成功建好即登记为本 App 创建。
    func createPlaylist(
        name: String,
        tracks: [TrackRef],
        description: String? = nil,
        sourceRuleID: UUID? = nil,
        onProgress: ((PlaylistWriteProgress) -> Void)? = nil
    ) async -> PlaylistWriteReport {
        let creation = Creation(name: name, description: description, sourceRuleID: sourceRuleID)
        return await perform(.create, playlistID: nil, creation: creation, tracks: tracks, onProgress: onProgress)
    }

    /// 向本 App 创建的歌单追加 `tracks`（FR-LIB-04 批量加歌、分支 B 同步）。不去重，调用方先去重。
    func append(
        _ tracks: [TrackRef],
        to playlistID: String,
        onProgress: ((PlaylistWriteProgress) -> Void)? = nil
    ) async -> PlaylistWriteReport {
        await perform(.append, playlistID: playlistID, creation: nil, tracks: tracks, onProgress: onProgress)
    }

    /// 用 `tracks` 替换本 App 创建的歌单内容（第一批 `edit(_:items:)`，其余追加）。只在分支 A 可用，否则 `.replaceUnavailable`。
    func replaceAll(
        _ tracks: [TrackRef],
        in playlistID: String,
        onProgress: ((PlaylistWriteProgress) -> Void)? = nil
    ) async -> PlaylistWriteReport {
        await perform(.replace, playlistID: playlistID, creation: nil, tracks: tracks, onProgress: onProgress)
    }

    #if DEBUG_PANEL
    /// 调试面板切换假数据 / 真实数据时换底层写入客户端（进行中的写入继续用旧客户端）。
    func replaceClient(_ client: any LibraryWriteClient) {
        self.client = client
    }
    #endif

    /// 分批：追加的空列表不分批；新建、替换至少一批（空批 = 建空歌单 / 清空）。
    nonisolated static func batches(of tracks: [TrackRef], size: Int, keepsEmptyBatch: Bool) -> [[TrackRef]] {
        guard !tracks.isEmpty else { return keepsEmptyBatch ? [[]] : [] }
        let size = max(1, size)
        return stride(from: 0, to: tracks.count, by: size).map { start in
            Array(tracks[start ..< min(start + size, tracks.count)])
        }
    }

    // MARK: 内部

    private struct Creation {
        var name: String
        var description: String?
        var sourceRuleID: UUID?
    }

    private enum BatchStep {
        case create(name: String, description: String?)
        case append(String)
        case replace(String)
    }

    private struct BatchOutcome {
        var written: [TrackRef] = []
        var skipped: [TrackRef] = []
        var attempts = 0
        var createdPlaylistID: String?
        var error: LibraryWriteError?
    }

    private func perform(
        _ operation: PlaylistWriteReport.Operation,
        playlistID: String?,
        creation: Creation?,
        tracks: [TrackRef],
        onProgress: ((PlaylistWriteProgress) -> Void)?
    ) async -> PlaylistWriteReport {
        let chunks = Self.batches(of: tracks, size: configuration.batchSize, keepsEmptyBatch: operation != .append)
        var report = PlaylistWriteReport(
            operation: operation,
            playlistID: playlistID,
            batches: chunks.enumerated().map { PlaylistWriteBatch(index: $0.offset, tracks: $0.element) }
        )
        pendingOperationCount += 1
        defer {
            pendingOperationCount -= 1
            if report.playlistID != nil, operation == .create || report.succeeded || !report.writtenTracks.isEmpty {
                libraryChangeCount += 1
            }
        }
        await queue.acquire()
        defer { queue.release() }

        if let rejection = rejection(for: operation, playlistID: playlistID, creation: creation) {
            log.error(.music, "libraryWrite \(operation.rawValue) rejected: \(rejection.logCode)")
            report.failure = rejection
            return report
        }
        log.info(.music, "libraryWrite \(operation.rawValue): \(tracks.count) tracks in \(report.batches.count) batches")
        let client = self.client
        for index in report.batches.indices {
            let step: BatchStep
            if let id = report.playlistID {
                step = operation == .replace && index == 0 ? .replace(id) : .append(id)
            } else if let creation {
                step = .create(name: creation.name, description: creation.description)
            } else {
                break
            }
            let outcome = await writeBatch(report.batches[index].tracks, step: step, client: client)
            report.batches[index].attempts = outcome.attempts
            report.batches[index].written = outcome.written
            report.batches[index].skipped = outcome.skipped
            if let id = outcome.createdPlaylistID {
                report.playlistID = id
                register(id, creation: creation)
            }
            if let error = outcome.error {
                report.batches[index].status = .failed(error)
                report.failure = error
                log.error(
                    .music,
                    "libraryWrite \(operation.rawValue) failed at batch \(index + 1)/\(report.batches.count) after \(outcome.attempts) attempts: \(error.logCode)"
                )
                if error == .playlistNotFound, let id = report.playlistID { unregister(id) }
                if !outcome.written.isEmpty, let id = report.playlistID {
                    onProgress?(progress(of: report, playlistID: id))
                }
                return report
            }
            report.batches[index].status = .succeeded
            if let id = report.playlistID {
                onProgress?(progress(of: report, playlistID: id))
            }
        }
        log.info(
            .music,
            "libraryWrite \(operation.rawValue) done: \(report.writtenTracks.count) written, \(report.skippedTracks.count) skipped"
        )
        return report
    }

    /// 发请求前的检查：名称、授权、歌单归属、分支。
    private func rejection(
        for operation: PlaylistWriteReport.Operation,
        playlistID: String?,
        creation: Creation?
    ) -> LibraryWriteError? {
        if let creation, creation.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .invalidName }
        guard isAuthorized() else { return .notAuthorized }
        if let playlistID, !playlists.contains(playlistID) { return .notAppCreated }
        if operation == .replace, !branchPolicy.allowsReplace { return .replaceUnavailable }
        return nil
    }

    /// 写一批：解析 → 写入。网络类错误退避重试，只重试没写成的部分；新建歌单的调用不重试。
    private func writeBatch(_ refs: [TrackRef], step: BatchStep, client: any LibraryWriteClient) async -> BatchOutcome {
        var outcome = BatchOutcome()
        var items: [LibraryWriteItem]?
        while true {
            outcome.attempts += 1
            var retryable = true
            var pending: [LibraryWriteItem] = []
            do {
                try Task.checkCancellation()
                if items == nil {
                    let resolved = try await client.resolve(refs)
                    guard resolved.count == refs.count else { throw LibraryWriteError.unknown("resolveCount") }
                    items = resolved.compactMap(\.self)
                    outcome.skipped = zip(refs, resolved).compactMap { ref, item in item == nil ? ref : nil }
                }
                pending = Array((items ?? []).dropFirst(outcome.written.count))
                switch step {
                case let .create(name, description):
                    retryable = false
                    outcome.createdPlaylistID = try await throttled {
                        try await client.createPlaylist(name: name, description: description, items: pending)
                    }
                case let .replace(id):
                    try await throttled { try await client.replaceItems(pending, inPlaylist: id) }
                case let .append(id):
                    if !pending.isEmpty {
                        try await throttled { try await client.add(pending, toPlaylist: id) }
                    }
                }
                outcome.written += pending.map(\.ref)
                return outcome
            } catch {
                let failure: LibraryWriteError
                if let partial = error as? LibraryPartialWriteError {
                    outcome.written += pending.prefix(partial.writtenCount).map(\.ref)
                    failure = partial.error
                } else {
                    failure = LibraryWriteError.classify(error)
                }
                guard retryable, failure.isRetryable, outcome.attempts < configuration.maxAttempts else {
                    outcome.error = failure
                    return outcome
                }
                log.info(.music, "libraryWrite retry \(outcome.attempts + 1)/\(configuration.maxAttempts) after \(failure.logCode)")
                do {
                    try await Task.sleep(for: configuration.initialBackoff * (1 << (outcome.attempts - 1)))
                } catch {
                    outcome.error = .cancelled
                    return outcome
                }
            }
        }
    }

    /// 节流：距上一次写入调用结束不足 `minimumWriteInterval` 时先等够。
    private func throttled<T>(_ write: () async throws -> T) async throws -> T {
        if let last = lastWriteFinishedAt {
            let wait = configuration.minimumWriteInterval - (ContinuousClock.now - last)
            if wait > .zero { try await Task.sleep(for: wait) }
        }
        defer { lastWriteFinishedAt = ContinuousClock.now }
        return try await write()
    }

    private func progress(of report: PlaylistWriteReport, playlistID: String) -> PlaylistWriteProgress {
        PlaylistWriteProgress(
            playlistID: playlistID,
            writtenTracks: report.writtenTracks,
            completedBatches: report.batches.count(where: { $0.status == .succeeded }),
            totalBatches: report.batches.count
        )
    }

    private func register(_ playlistID: String, creation: Creation?) {
        guard let creation else { return }
        let entry = AppCreatedPlaylist(id: playlistID, name: creation.name, createdAt: now(), sourceRuleID: creation.sourceRuleID)
        do {
            try playlists.register(entry)
        } catch {
            log.error(.music, "libraryWrite: created playlist not registered: \(AppLog.code(of: error))")
        }
    }

    private func unregister(_ playlistID: String) {
        do {
            try playlists.remove(id: playlistID)
        } catch {
            log.error(.music, "libraryWrite: missing playlist not unregistered: \(AppLog.code(of: error))")
        }
    }
}

/// 先来先写的异步互斥（主线程上用）。
private final class SerialWriteQueue {
    private var isLocked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        guard isLocked else {
            isLocked = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            isLocked = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

import Foundation
import MusicMateCore
import Observation

/// 收听日志采集（PRD FR-REC-01）：把 `PlayerCoordinator` 发出的 `PlaybackActivity` 折算为收听会话
/// （Core `ListeningSessionTracker`），会话结束时写入本机的 `ListeningLogStore`。
///
/// - **默认关闭**（`AppPreferences.listeningLogEnabled`）：关闭时完全不碰会话状态与磁盘；关闭的同时丢弃进行中的会话，
///   开启后从下一次开始 / 继续播放算起。
/// - 只记本 App 播放器里观察到的播放，不代表其他客户端；引擎认不出来源的占位条目不记。
/// - 后台：进入后台时正在播放就不结束会话（后台音频继续记录），没在播放就结束；后台期间暂停也立即结束
///   （之后可能被系统挂起或结束，观察不到）。之后再继续播放算新会话。
/// - 当时有天气数据时，每条记录附加开始时刻的天气情境、昼夜、温度带（PRD FR-WX-10，见 `init` 的 `weatherAt`）；
///   不记坐标、城市名。清除收听日志时随记录一起清除。
/// - 写入在任务里串行进行，不阻塞主线程；失败只用 `AppLog` 记错误码（不记曲目信息）。
/// - 日志目录不可用时（`isAvailable == false`）什么也不记，读取为空。
@MainActor
@Observable
final class ListeningRecorder {
    /// 是否记录收听日志（偏好 `listeningLogEnabled`，创建时读取）。
    private(set) var isEnabled: Bool
    /// 最近一次写入或清除失败的错误码；之后成功时清空。
    private(set) var lastErrorCode: String?
    /// 日志内容或开关变了就加 1：`clearAll()` 成功、`setEnabled` 改变开关、（DEBUG_PANEL）`appendSampleEvents` 写完、iCloud 同步写回（`applySynced` 写入了、`applySyncedClear`）；平常播放的写入不计。
    /// 依赖日志的界面（推荐页的本地推荐）观察它，变了就重读日志重算。
    private(set) var changeToken = 0

    /// 日志目录是否可用。
    var isAvailable: Bool { logStore != nil }

    @ObservationIgnored private let logStore: ListeningLogStore?
    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private let now: @MainActor () -> Date
    /// 某一时刻的天气（PRD FR-WX-10，App 里接 `WeatherStore.listeningWeather(at:)`）；没有天气数据时为 nil。
    @ObservationIgnored private let weatherAt: @MainActor (Date) -> ListeningWeather?
    @ObservationIgnored private var tracker = ListeningSessionTracker()
    @ObservationIgnored private var isInBackground = false
    /// 最后排队的写入；新的写入等它完成再做，保证顺序。
    @ObservationIgnored private var lastWrite: Task<Void, Never>?
    /// iCloud 同步（FR-SYNC-01，`ListeningSyncAdapter` 设置）：本机新记下的事件（写入成功后）与本机清除（`clearAll()` 成功后，
    /// 附清除时间），在主线程上调用。写回别的设备的记录（`applySynced` / `applySyncedClear`）不通知。
    @ObservationIgnored var onSyncChange: (@MainActor (ListeningLogChange) -> Void)?
    /// 开关（`isEnabled`）变了时调用（含同步写回）。由 `SettingsSyncAdapter` 设置（FR-SYNC-01）。
    @ObservationIgnored var onEnabledChange: (@MainActor () -> Void)?

    /// - Parameter weatherAt: 写入前按记录的开始时间取天气（情境、昼夜、温度带），附加到记录上；默认不附加。
    init(
        logStore: ListeningLogStore?,
        store: JSONFileStore,
        log: AppLog,
        now: @escaping @MainActor () -> Date = { Date() },
        weatherAt: @escaping @MainActor (Date) -> ListeningWeather? = { _ in nil }
    ) {
        self.logStore = logStore
        self.store = store
        self.log = log
        self.now = now
        self.weatherAt = weatherAt
        isEnabled = store.load(AppPreferences.self, forKey: .preferences)?.listeningLogEnabled ?? false
    }

    // MARK: 开关

    /// 打开 / 关闭收听日志并写入偏好（保留其他偏好）。关闭时丢弃进行中的会话（不写入）；已有日志不删（见 `clearAll()`）。
    /// 偏好保存失败时只记日志，本次运行仍按新设置。
    func setEnabled(_ enabled: Bool) {
        var preferences = store.load(AppPreferences.self, forKey: .preferences) ?? .default
        preferences.listeningLogEnabled = enabled
        do {
            try store.save(preferences, forKey: .preferences)
        } catch {
            log.error(.listening, "save preferences failed: \(AppLog.code(of: error))")
        }
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        changeToken &+= 1
        if !enabled { tracker = ListeningSessionTracker() }
        log.info(.listening, enabled ? "enabled" : "disabled")
        onEnabledChange?()
    }

    // MARK: 播放活动

    /// 处理协调器发出的播放活动（`player.onPlaybackActivity`）。未开启或日志不可用时忽略。
    func handle(_ activity: PlaybackActivity) {
        guard isEnabled, logStore != nil else { return }
        let time = now()
        switch activity {
        case let .started(track, duration):
            feed(.started(track.ref, duration: duration), at: time)
        case let .resumed(track, duration):
            // 会话已结束（如后台暂停时）或不是这首：按新会话开始。
            if tracker.currentTrack == track.ref {
                feed(.resumed, at: time)
            } else {
                feed(.started(track.ref, duration: duration), at: time)
            }
        case .paused:
            feed(.paused, at: time)
            if isInBackground { feed(.enteredBackground, at: time) }
        case .skippedToNext:
            feed(.skippedToNext, at: time)
        case .skippedToPrevious:
            feed(.skippedToPrevious, at: time)
        case let .advanced(track, duration):
            // 非本 App 命令的换曲（自然播完或锁屏 / 控制中心）：前一首按播完结束。
            feed(.finished, at: time)
            feed(.started(track.ref, duration: duration), at: time)
        case .stopped:
            feed(.finished, at: time)
        case .interrupted:
            // 同暂停：在后台时立即结束，免得随后被系统挂起丢掉这一条；恢复播放时按新会话开始。
            feed(.interrupted, at: time)
            if isInBackground { feed(.enteredBackground, at: time) }
        }
    }

    // MARK: 生命周期

    /// 进入后台时调用：正在播放时不结束会话（后台音频继续记录），否则结束当前会话。
    func sceneDidEnterBackground(isPlaying: Bool) {
        isInBackground = true
        guard isEnabled, logStore != nil, !isPlaying else { return }
        feed(.enteredBackground, at: now())
    }

    /// 回到前台时调用。
    func sceneDidBecomeActive() {
        isInBackground = false
    }

    // MARK: 读取与清除（设置页用）

    /// 开始时间不早于 `start` 的事件（保留期限内），按开始时间升序；先等已排队的写入完成。
    func events(since start: Date) async -> [ListeningEvent] {
        guard let logStore else { return [] }
        await waitForPendingWrites()
        return await logStore.events(since: start)
    }

    /// 保留期限内的事件条数；先等已排队的写入完成。
    func eventCount() async -> Int {
        guard let logStore else { return 0 }
        await waitForPendingWrites()
        return await logStore.count
    }

    /// 删除全部收听日志，并丢弃进行中的会话（清除后不会再写入它）；成功后一并删除每日推荐缓存与“猜你喜欢”的跨会话记忆。
    /// 失败时记错误码并抛出。
    func clearAll() async throws {
        tracker = ListeningSessionTracker()
        guard let logStore else { return }
        await waitForPendingWrites()
        do {
            try await logStore.clearAll()
            // 每日推荐由收听日志等记录算出，一并删除（下次进入每日推荐重新生成）。
            DailyRecommendationsCache.discard(in: store, log: log)
            // “猜你喜欢”与各天气情境连续播放记下的最近几次会话也是收听记录，清除收听日志时一起清除（PRD FR-REC-05 第 4 条，全部作用域）；清除搜索 / 识曲记录不清它。
            GuessYouLikeMemoryStore.discard(in: store, log: log)
            if lastErrorCode != nil { lastErrorCode = nil }
            changeToken &+= 1
            log.info(.listening, "cleared")
            onSyncChange?(.cleared(at: now()))
        } catch {
            let code = AppLog.code(of: error)
            lastErrorCode = code
            log.error(.listening, "clear failed: \(code)")
            throw error
        }
    }

    /// 等待已排队的写入完成（读取前调用；单测也用）。
    func waitForPendingWrites() async {
        await lastWrite?.value
    }

    // MARK: iCloud 同步写回（FR-SYNC-01：不看开关，不通知 `onSyncChange`）

    /// 写入别的设备的事件（排在已排队的写入之后）：本机已有的跳过，保留期限与条数上限照本机规则；写入了就加 `changeToken`。
    func applySynced(_ events: [ListeningEvent]) {
        guard let logStore, !events.isEmpty else { return }
        enqueueSyncWrite("apply synced") { try await logStore.appendSynced(events) > 0 }
    }

    /// 别的设备清除了收听日志：删掉开始时间早于 `date` 的事件（排在已排队的写入之后），加 `changeToken`；
    /// 与本机清除一样，成功后一并删除每日推荐缓存与“猜你喜欢”的跨会话记忆（带上清除时间，iCloud 同步据此只删早于它的记忆）。
    func applySyncedClear(before date: Date) {
        guard let logStore else { return }
        enqueueSyncWrite("apply synced clear", afterSuccess: { [store, log] in
            DailyRecommendationsCache.discard(in: store, log: log)
            GuessYouLikeMemoryStore.discard(in: store, log: log, before: date)
        }) {
            try await logStore.removeEvents(before: date)
            return true
        }
    }

    private func enqueueSyncWrite(
        _ label: String,
        afterSuccess: (@MainActor () -> Void)? = nil,
        _ body: @escaping @Sendable () async throws -> Bool
    ) {
        let previous = lastWrite
        lastWrite = Task { [weak self, log = self.log] in
            await previous?.value
            do {
                if try await body() { self?.changeToken &+= 1 }
                afterSuccess?()
            } catch {
                log.error(.listening, "\(label) failed: \(AppLog.code(of: error))")
            }
        }
    }

    #if DEBUG_PANEL
    // MARK: 示例数据（调试面板“写入示例收听日志”、截图钩子）

    /// 按给定顺序把事件直接追加到日志（不经会话折算、不看开关）：排在已排队的写入之后，之后的写入也排在它后面。
    /// 全部写完才返回；日志不可用时抛 `ListeningSampleWriteError.unavailable`，写入失败时记错误码并抛出（已写入的保留）。
    func appendSampleEvents(_ events: [ListeningEvent]) async throws {
        guard let logStore else { throw ListeningSampleWriteError.unavailable }
        let previous = lastWrite
        let task = Task { () async throws -> Void in
            await previous?.value
            for event in events {
                try await logStore.append(event)
            }
        }
        lastWrite = Task { _ = try? await task.value }
        do {
            try await task.value
            if lastErrorCode != nil { lastErrorCode = nil }
            changeToken &+= 1
            log.info(.listening, "sample events appended: \(events.count)")
            onSyncChange?(.appended(events))
        } catch {
            let code = AppLog.code(of: error)
            lastErrorCode = code
            changeToken &+= 1  // 已写入的保留，也算变化
            log.error(.listening, "append sample events failed: \(code)")
            throw error
        }
    }
    #endif

    // MARK: 内部

    private func feed(_ input: ListeningSessionTracker.Input, at time: Date) {
        guard var event = tracker.handle(input, at: time), !Self.isPlaceholder(event.track) else { return }
        // 当时有天气数据就附加情境、昼夜、温度带（不含坐标、城市名）；没有时不带，视为未知。
        if event.weather == nil { event.weather = weatherAt(event.startAt) }
        write(event)
    }

    private func write(_ event: ListeningEvent) {
        guard let logStore else { return }
        let previous = lastWrite
        lastWrite = Task { [weak self, log = self.log] in
            await previous?.value
            do {
                try await logStore.append(event)
                if self?.lastErrorCode != nil { self?.lastErrorCode = nil }
                self?.onSyncChange?(.appended([event]))
            } catch {
                let code = AppLog.code(of: error)
                log.error(.listening, "append failed: \(code)")
                self?.lastErrorCode = code
            }
        }
    }

    /// 引擎认不出来源的条目（id 前缀 `PlayerCoordinator.unknownTrackPrefix`）只有占位引用，不记。
    private nonisolated static func isPlaceholder(_ ref: TrackRef) -> Bool {
        ref.isrc == nil && ref.catalogId == nil
            && ref.libraryId?.hasPrefix(PlayerCoordinator.unknownTrackPrefix) == true
    }
}

/// 收听日志的本机变化（iCloud 同步用，见 `ListeningRecorder.onSyncChange`）。
enum ListeningLogChange {
    /// 新记下的事件（已写入）。
    case appended([ListeningEvent])
    /// 用户清除了收听日志，附清除时间。
    case cleared(at: Date)
}

#if DEBUG_PANEL
/// `ListeningRecorder.appendSampleEvents(_:)` 的错误。
nonisolated enum ListeningSampleWriteError: Error {
    /// 日志目录不可用（`isAvailable == false`）。
    case unavailable
}
#endif

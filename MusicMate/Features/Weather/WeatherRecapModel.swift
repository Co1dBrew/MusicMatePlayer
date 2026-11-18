import Foundation
import MusicMateCore
import Observation

/// 天气回顾里一个情境的一行：Core 的统计 + 最常听那首在资料库里的条目（有就能点播放；对应不到时只显示歌名与艺人）。
nonisolated struct WeatherRecapSceneRow: Equatable, Identifiable, Sendable {
    let stats: WeatherRecapScene
    let topItem: TrackItem?

    var id: WeatherScene { stats.scene }
}

/// 天气回顾页“够了”时显示的内容。
nonisolated struct WeatherRecapContent: Equatable, Sendable {
    let recap: WeatherRecap
    /// 有收听的情境（顺序同 Core）。
    let rows: [WeatherRecapSceneRow]

    init(recap: WeatherRecap, snapshot: LibrarySnapshot) {
        self.recap = recap
        rows = recap.scenes.filter { $0.days > 0 }.map { scene in
            WeatherRecapSceneRow(stats: scene, topItem: scene.topTrack.flatMap { snapshot.item(for: $0.ref) })
        }
    }
}

/// 在主线程外调 Core 的 `WeatherRecap.make`（纯函数）。
nonisolated enum WeatherRecapComputation {
    @concurrent
    static func make(
        events: [ListeningEvent], library: [RuleTrack], month: WeatherRecapMonth, calendar: Calendar
    ) async -> WeatherRecapResult {
        WeatherRecap.make(events: events, library: library, month: month, calendar: calendar)
    }
}

/// 天气回顾页的文字与图标。
nonisolated enum WeatherRecapText {
    /// “2026 年 11 月”（年份不加千位分隔）。
    static func monthTitle(_ month: WeatherRecapMonth) -> String {
        String(localized: "\(String(month.year)) 年 \(month.month) 月")
    }

    static func symbolName(for kind: WeatherRecapHighlight.Kind) -> String {
        switch kind {
        case .hottestDay: "thermometer.sun"
        case .coldestDay: "thermometer.snowflake"
        case .rainyDayArtist: "cloud.rain"
        }
    }
}

/// 天气回顾页的状态（1.4 FR-WX-12，只在 App 内）。
/// - 收听日志不可用 / 没开时不读取、不计算，页面只显示说明（没开时有“收听日志设置”入口）；
/// - 数据流：读本月（`WeatherRecapMonth(containing: now, calendar:)`，App 里为 `Calendar.current`）月初起的收听日志 →
///   主线程外先不带资料库算一次（门槛只看本月有天气记录的天数），不足 `WeatherRecapConfig.minimumDays` 天时直接给出
///   `.insufficient`，不读资料库；够了再取资料库快照（`LibrarySnapshotProvider`，与智能歌单、本地推荐共用缓存）重算，
///   最常听的歌对应回资料库条目，页面上可以点了播放；
/// - 日志变了（`recorder.changeToken`：开关、清空、写入）、换了数据仓库或跨了月份时作废旧结果重新统计；
///   读资料库失败或被取消时为 `.failed`（可重试）。下拉刷新期间保留已显示的结果，直到新结果出来。
@Observable
final class WeatherRecapModel {
    nonisolated enum Status: Equatable {
        /// 收听日志存储不可用。
        case logUnavailable
        /// 收听日志没开：说明 + 去设置。
        case logDisabled
        /// 正在读收听日志、统计。
        case computing
        /// 正在读资料库（最常听的歌与艺人要对照资料库）。
        case loadingLibrary
        /// 读资料库失败或被取消。
        case failed
        /// 本月有天气记录的天数不够。
        case insufficient(daysWithWeather: Int, required: Int)
        case ready(WeatherRecapContent)
    }

    /// 最近一次统计结果（只会是 `.insufficient` / `.ready`）。
    private(set) var outcome: Status?
    private(set) var isLoading = false
    /// 开始过统计（区分“还没开始”与“读资料库失败”）。
    private(set) var hasStarted = false

    let provider: LibrarySnapshotProvider
    let recorder: ListeningRecorder
    @ObservationIgnored let calendar: Calendar
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var generation = 0
    /// 最近一次统计用的数据仓库、月份与记录器的 `changeToken`；与现在的不同就作废结果重新统计。
    @ObservationIgnored private var loadSource: ObjectIdentifier?
    @ObservationIgnored private var loadMonth: WeatherRecapMonth?
    @ObservationIgnored private var logToken: Int?

    init(
        provider: LibrarySnapshotProvider,
        recorder: ListeningRecorder,
        calendar: Calendar = .current,
        now: @escaping () -> Date = { .now }
    ) {
        self.provider = provider
        self.recorder = recorder
        self.calendar = calendar
        self.now = now
    }

    convenience init(environment: AppEnvironment) {
        self.init(provider: environment.librarySnapshot, recorder: environment.listening)
    }

    /// 本月（按 `now` 与 `calendar`）。
    var month: WeatherRecapMonth { WeatherRecapMonth(containing: now(), calendar: calendar) }

    var status: Status {
        guard recorder.isAvailable else { return .logUnavailable }
        guard recorder.isEnabled else { return .logDisabled }
        if let outcome { return outcome }
        if isLoading {
            if case .loading = provider.phase { return .loadingLibrary }
            return .computing
        }
        return hasStarted ? .failed : .computing
    }

    /// 页面出现、日志开关或内容变化、换数据仓库时调用：日志没开 / 不可用时不读取并丢掉旧结果；旧结果属于别的仓库、
    /// 旧的日志或上个月时作废重算；否则已有结果或正在统计时什么也不做。
    func loadIfNeeded(from repository: any MusicRepository) async {
        guard canCompute else { return discardOutcome() }
        if isStale(for: repository) { discardOutcome() }
        guard !isLoading, outcome == nil else { return }
        await load(from: repository, refreshingSnapshot: false)
    }

    /// 下拉刷新：重读收听日志并重算（资料库快照在有效期内沿用缓存）；已显示的结果保留到新结果出来。
    func refresh(from repository: any MusicRepository) async {
        guard canCompute else { return discardOutcome() }
        if let loadSource, loadSource != ObjectIdentifier(repository) { discardOutcome() }
        guard !isLoading else { return }
        await load(from: repository, refreshingSnapshot: false)
    }

    /// 读资料库失败或被取消后的“重试”：重新拉取快照再统计。
    func retry(from repository: any MusicRepository) async {
        guard canCompute, !isLoading else { return }
        await load(from: repository, refreshingSnapshot: true)
    }

    private var canCompute: Bool { recorder.isAvailable && recorder.isEnabled }

    private func isStale(for repository: any MusicRepository) -> Bool {
        guard let loadSource else { return false }
        return loadSource != ObjectIdentifier(repository) || logToken != recorder.changeToken || loadMonth != month
    }

    private func load(from repository: any MusicRepository, refreshingSnapshot: Bool) async {
        generation += 1
        let generation = generation
        let calendar = calendar
        let month = month
        hasStarted = true
        isLoading = true
        loadSource = ObjectIdentifier(repository)
        loadMonth = month
        logToken = recorder.changeToken
        defer {
            if generation == self.generation { isLoading = false }
        }
        let events = await recorder.events(since: month.dateInterval(in: calendar)?.start ?? .distantPast)
        guard generation == self.generation else { return }
        // 门槛只看本月有天气记录的天数：先不带资料库算一次，不够时不必读资料库。
        let gate = await WeatherRecapComputation.make(events: events, library: [], month: month, calendar: calendar)
        guard generation == self.generation else { return }
        if case let .insufficient(days, required) = gate {
            outcome = .insufficient(daysWithWeather: days, required: required)
            return
        }
        let snapshot = refreshingSnapshot
            ? await provider.refresh(from: repository)
            : await provider.load(from: repository)
        // 失败或取消：没有结果时显示 `.failed`；已有结果（下拉刷新）时照常显示旧结果。
        guard let snapshot, generation == self.generation else { return }
        let result = await WeatherRecapComputation.make(
            events: events, library: snapshot.ruleTracks, month: month, calendar: calendar
        )
        guard generation == self.generation else { return }
        switch result {
        case let .insufficient(days, required):
            outcome = .insufficient(daysWithWeather: days, required: required)
        case let .ready(recap):
            outcome = .ready(WeatherRecapContent(recap: recap, snapshot: snapshot))
        }
    }

    private func discardOutcome() {
        generation += 1
        outcome = nil
        isLoading = false
        hasStarted = false
        loadSource = nil
        loadMonth = nil
        logToken = nil
    }
}

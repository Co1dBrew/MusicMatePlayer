import Foundation
import MusicMateCore
import Observation

// MARK: - 最近播放

/// 首页“最近播放”的加载状态。
enum HomeRecentPhase: Equatable {
    /// 还没加载（或上次加载被取消、换了数据仓库）：视图出现时加载。
    case idle
    case loading
    /// 新的在前，最多 `HomeModel.recentLimit` 首。
    case loaded([TrackItem])
    /// 没有播放记录。
    case empty
    /// 加载失败（中文原因），可重试。
    case failed(String)

    /// 已有可显示的结果（列表或空态）：下拉刷新时保留它，直到新结果回来。
    var hasResult: Bool {
        switch self {
        case .loaded, .empty: true
        case .idle, .loading, .failed: false
        }
    }
}

/// 首页的状态（可单测）：最近播放的加载（首次进入、下拉刷新、失败重试）与“继续播放”。
///
/// 加载只读数据仓库，不碰播放器；唯一的播放命令在 `continuePlaying(with:)`，只在用户点“继续播放”时调用——
/// 进入首页、刷新都不会开播（冷启动恢复的队列保持暂停）。
@MainActor
@Observable
final class HomeModel {
    /// 读取最近播放（参数为最多几首）。视图经 `setRepository(_:)` 设置；单测可直接注入。
    typealias RecentlyPlayedLoader = @MainActor (_ limit: Int) async throws -> [TrackItem]

    /// 最近播放最多显示几首（`MusicRepository.recentlyPlayed(limit:)` 的上限）。
    static let recentLimit = 30

    private(set) var recentPhase: HomeRecentPhase = .idle

    @ObservationIgnored private var loader: RecentlyPlayedLoader?
    @ObservationIgnored private var repositoryID: ObjectIdentifier?
    /// 每次加载加一；结果回来时对不上（被更新的加载取代、换了仓库）就丢弃。
    @ObservationIgnored private var generation = 0

    init(loader: RecentlyPlayedLoader? = nil) {
        self.loader = loader
    }

    /// 视图出现、数据仓库更换（调试面板切换假数据 / 真实数据）时调用。换了仓库就丢掉旧结果，回到 idle 等待重新加载。
    func setRepository(_ repository: any MusicRepository) {
        let id = ObjectIdentifier(repository)
        guard id != repositoryID else { return }
        repositoryID = id
        loader = { limit in try await repository.recentlyPlayed(limit: limit) }
        generation += 1
        recentPhase = .idle
    }

    /// 首次显示（或上次被取消、换了仓库）时加载；已有结果、正在加载、失败待重试时什么也不做。
    func loadIfNeeded() async {
        guard recentPhase == .idle else { return }
        await load(keepingResult: false)
    }

    /// 下拉刷新：已显示的列表保留到新结果回来。
    func refresh() async {
        await load(keepingResult: true)
    }

    /// 失败后的“重试”。
    func retry() async {
        await load(keepingResult: false)
    }

    /// “继续播放”卡片的按钮（只在用户点按时调用）：继续播放当前队列。
    /// 没有卡片（没有队列、正在播放）或正在开播时什么也不做——不会把播放切成暂停，也不会打断进行中的开播。
    func continuePlaying(with player: PlayerCoordinator) async {
        guard let card = ContinuePlayingCardState(player: player), !card.isStarting else { return }
        await player.togglePlayPause()
    }

    private func load(keepingResult: Bool) async {
        guard let loader else { return }
        generation += 1
        let current = generation
        if !(keepingResult && recentPhase.hasResult) {
            recentPhase = .loading
        }
        do {
            let tracks = try await loader(Self.recentLimit)
            guard current == generation else { return }
            recentPhase = tracks.isEmpty ? .empty : .loaded(Array(tracks.prefix(Self.recentLimit)))
        } catch {
            guard current == generation else { return }
            if Self.isCancellation(error) {
                // 视图消失取消了请求：没有可显示的结果时回到 idle，下次出现再加载。
                if recentPhase == .loading { recentPhase = .idle }
                return
            }
            recentPhase = .failed(Self.failureMessage(for: error))
        }
    }

    /// 失败原因（中文）：数据层错误自带说明，其余给通用提示。
    static func failureMessage(for error: any Error) -> String {
        if let description = (error as? any LocalizedError)?.errorDescription, !description.isEmpty {
            return description
        }
        return String(localized: "请稍后再试。")
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? MusicDataError) == .cancelled
    }
}

// MARK: - 继续播放

/// 首页“继续播放”卡片的内容（纯数据，可单测）。
///
/// 有当前曲目、而且没在播放时显示：冷启动恢复的上次队列（`isRestoredSnapshot`）、暂停、被打断、开播失败。
/// 没有队列、正在播放时不显示；正在开播时只有恢复的队列保留卡片（按钮显示进行中），
/// 点某首歌开始的新播放不会让卡片闪一下。
struct ContinuePlayingCardState: Equatable {
    let track: TrackItem
    let position: TimeInterval
    let duration: TimeInterval?
    /// 冷启动恢复的上次队列，用户还没操作过。
    let isRestored: Bool
    /// 正在开播（按钮显示进行中，不重复发命令）。
    let isStarting: Bool
    /// 卡片上的状态说明。
    let statusText: String

    init?(
        nowPlaying: TrackItem?,
        queueCount: Int,
        status: PlayerStatus,
        isRestoredSnapshot: Bool,
        position: TimeInterval,
        duration: TimeInterval?
    ) {
        guard let nowPlaying, queueCount > 0 else { return nil }
        let statusText: String
        switch status {
        case .playing, .idle:
            return nil
        case .loading:
            guard isRestoredSnapshot else { return nil }
            statusText = String(localized: "正在开始播放…")
        case .paused:
            statusText = isRestoredSnapshot ? String(localized: "上次播放") : String(localized: "已暂停")
        case .interrupted:
            statusText = String(localized: "播放被打断")
        case .failed:
            statusText = String(localized: "没能开始播放")
        }
        track = nowPlaying
        self.position = position
        self.duration = duration
        isRestored = isRestoredSnapshot
        isStarting = status == .loading
        self.statusText = statusText
    }

    init?(player: PlayerCoordinator) {
        self.init(
            nowPlaying: player.nowPlaying,
            queueCount: player.queue.count,
            status: player.status,
            isRestoredSnapshot: player.isRestoredSnapshot,
            position: player.position,
            duration: player.duration
        )
    }

    /// 播放进度 0…1；时长未知时为 nil（不画进度条）。
    var progress: Double? {
        guard let duration, duration > 0 else { return nil }
        return min(max(position / duration, 0), 1)
    }

    /// “1:05 / 3:20”；时长未知时后半为 `--:--`。
    var progressText: String {
        "\(NowPlayingTimeFormatter.string(from: position)) / \(NowPlayingTimeFormatter.string(from: duration))"
    }

    /// VoiceOver 朗读的进度。
    var spokenProgress: String {
        String(localized: "已播放 \(NowPlayingTimeFormatter.spoken(position))，共 \(NowPlayingTimeFormatter.spoken(duration))")
    }
}

// MARK: - 主题推荐

/// 首页主题推荐位：从内置主题里按日期确定性轮换，选一套与当前主题不同的（纯函数，可单测）。
nonisolated enum HomeThemeRecommendation {
    /// `date` 当天推荐的主题；除当前主题外没有可选的时为 nil。
    /// 同一天结果相同；相邻两天轮到相邻的候选，候选数天后循环。
    static func pick(
        from themes: [ThemeDefinition],
        activeThemeID: String,
        on date: Date,
        calendar: Calendar = recommendationCalendar
    ) -> ThemeDefinition? {
        let candidates = themes.filter { $0.id != activeThemeID }
        guard !candidates.isEmpty else { return nil }
        let day = dayNumber(of: date, in: calendar)
        let index = ((day % candidates.count) + candidates.count) % candidates.count
        return candidates[index]
    }

    /// `date` 在 `calendar`（公历）时区里的本地日期，换算成连续的日序号（1970-01-01 为 0）。
    /// 不用 `ordinality(of: .day, in: .era)`：它不按日历的时区切日（同一天的 0 点与 23 点会得到不同序号）。
    static func dayNumber(of date: Date, in calendar: Calendar) -> Int {
        let local = calendar.dateComponents([.year, .month, .day], from: date)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        guard let midnight = utc.date(from: DateComponents(year: local.year, month: local.month, day: local.day)) else { return 0 }
        return Int((midnight.timeIntervalSince1970 / 86_400).rounded(.down))
    }

    /// 公历 + 当前时区：按本地日期轮换，不受用户所选历法影响。
    static var recommendationCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }
}

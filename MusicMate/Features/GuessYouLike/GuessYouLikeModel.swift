import Foundation
import MusicMateCore
import Observation

/// “猜你喜欢”的一首：资料库快照里可播放的 `TrackItem` + 推荐理由（Core `RecommendationReason.message`，中文）。
nonisolated struct GuessYouLikeEntry: Sendable, Hashable, Identifiable {
    var track: TrackItem
    var reason: String
    var id: String { track.id }
}

/// “猜你喜欢”的状态。下拉刷新、信号变化时已显示的内容保留到新结果回来（不回到 loading）。
nonisolated enum GuessYouLikePhase: Sendable, Equatable {
    case idle
    case loading
    /// 排好序、已换成 `TrackItem` 的推荐（非空）。
    case loaded([GuessYouLikeEntry])
    /// 没有可显示的推荐（资料库为空、信号太少、推荐的歌在资料库里都找不到）：一句中文说明。
    case unavailable(String)
    /// 读取资料库失败：中文原因（可重试）。
    case failed(String)
}

/// 偏好摘要（详情页顶部）：各来源信号数、前 3 位艺人、前 3 个流派。纯数据，可单测。
nonisolated struct GuessYouLikeSummary: Sendable, Equatable {
    /// 摘要显示几位艺人、几个流派。
    static let topLimit = 3

    var signalCounts: [PreferenceSource: Int]
    var topArtists: [String]
    var topGenres: [String]

    init(signalCounts: [PreferenceSource: Int], topArtists: [String], topGenres: [String]) {
        self.signalCounts = signalCounts
        self.topArtists = topArtists
        self.topGenres = topGenres
    }

    init(profile: PreferenceProfile) {
        self.init(
            signalCounts: profile.signalCounts,
            topArtists: profile.topArtists(limit: Self.topLimit).map(\.name),
            topGenres: profile.topGenres(limit: Self.topLimit).map(\.name)
        )
    }

    /// 摘要里列出的来源与顺序（资料库统计是弱信号，不列出）。
    private static let listedSources: [PreferenceSource] = [.listening, .favorite, .playlist, .search, .recognition]

    /// “根据你的收听 12 次、收藏 8 首、搜索 5 次、识曲 2 次”：没有的来源不写；只有资料库统计时说明按资料库推荐；什么都没有为 nil。
    var sourcesLine: String? {
        let parts = Self.listedSources.compactMap { source -> String? in
            guard let count = signalCounts[source], count > 0 else { return nil }
            switch source {
            case .favorite, .playlist: return String(localized: "\(source.label) \(count) 首")
            default: return String(localized: "\(source.label) \(count) 次")
            }
        }
        if !parts.isEmpty {
            return String(localized: "根据你的\(parts.joined(separator: "、"))")
        }
        if (signalCounts[.libraryStats] ?? 0) > 0 {
            return String(localized: "根据你资料库里的播放次数与最近加入的歌")
        }
        return nil
    }

    /// “常听：X、Y · 流派：G”；艺人、流派都没有时为 nil。
    var tasteLine: String? {
        var parts: [String] = []
        if !topArtists.isEmpty { parts.append(String(localized: "常听：\(topArtists.joined(separator: "、"))")) }
        if !topGenres.isEmpty { parts.append(String(localized: "流派：\(topGenres.joined(separator: "、"))")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// 一次计算的结果（主线程外算好再交回）。
nonisolated struct GuessYouLikeComputation: Sendable {
    var summary: GuessYouLikeSummary
    var result: GuessYouLikeResult

    /// 画像 + 排序（两个同步纯函数，资料库可能上万首，放在主线程外）。
    @concurrent
    static func compute(signals: PreferenceSignals, now: Date, limit: Int) async -> GuessYouLikeComputation {
        let profile = PreferenceProfileBuilder().build(from: signals, now: now)
        let result = GuessYouLikeRanker().rank(profile: profile, library: signals.library, now: now, limit: limit)
        return GuessYouLikeComputation(summary: GuessYouLikeSummary(profile: profile), result: result)
    }
}

/// “猜你喜欢”（首页区块与详情页）：收集本机偏好信号（`PreferenceSignalsCollector.collect()`）→ 主线程外建画像并排序（最多 50 首）
/// → 用资料库快照把 `TrackRef` 换回可播放的 `TrackItem`（换不到的丢掉）。
///
/// - 首页与详情页各持一个实例：详情页可从首页、“为你推荐”页与截图钩子推入，各自进入时重新计算（同“为你推荐”整页的做法）；
///   输入相同时结果相同，首页的前 8 首就是详情页的前 8 首。
/// - `loadIfNeeded(repository:)`：没算过、信号变了（`changeToken`）、换了数据仓库、上次失败或被取消时才算；`refresh()` 总是重算。
///   已显示的内容保留到新结果回来；generation 丢弃过期结果（后发起的读取先完成时，先发起的那次结果不再写入）。
/// - 读取被取消（页面消失）时不写结果：没有内容就回到 idle，下次出现再算。
@MainActor
@Observable
final class GuessYouLikeModel {
    /// 各项输入（注入，便于单测）。
    struct Sources {
        var collect: @MainActor () async -> PreferenceSignals
        /// 排序结果里的曲目 → 资料库快照里的 `TrackItem`；找不到为 nil。
        var resolve: @MainActor (TrackRef) -> TrackItem?
        /// 资料库读取失败的说明（快照取不到时）；没失败为 nil。
        var libraryFailure: @MainActor () -> String?
        var isListeningLogEnabled: @MainActor () -> Bool
        var areRecommendationSignalsEnabled: @MainActor () -> Bool
        /// 信号或开关的变化计数（`PreferenceSignalsCollector.changeToken`）。
        var changeToken: @MainActor () -> Int
    }

    /// 最多推荐几首。
    nonisolated static let limit = 50

    private(set) var phase: GuessYouLikePhase = .idle
    /// 最近一次计算的偏好摘要（资料库为空、信号不足时也有）。
    private(set) var summary: GuessYouLikeSummary?

    @ObservationIgnored private let sources: Sources
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var generation = 0
    /// 当前结果对应的输入（信号计数 + 数据仓库）；与新的不同就要重算。
    @ObservationIgnored private var resultKey: ResultKey?
    /// 进行中的（最新一次）读取对应的输入；没有为 nil。
    @ObservationIgnored private var pendingKey: ResultKey?

    private struct ResultKey: Equatable {
        var changeToken: Int
        var repository: ObjectIdentifier?
    }

    init(sources: Sources, now: @escaping @MainActor () -> Date = { .now }) {
        self.sources = sources
        self.now = now
    }

    /// App 用：信号来自 `env.signalsCollector`，曲目从 `env.librarySnapshot` 换回（收集时已按当前数据仓库读好快照）。
    convenience init(environment: AppEnvironment) {
        let collector = environment.signalsCollector
        let snapshots = environment.librarySnapshot
        let listening = environment.listening
        let personalization = environment.personalization
        self.init(sources: Sources(
            collect: { await collector.collect() },
            resolve: { snapshots.snapshot?.item(for: $0) },
            libraryFailure: { snapshots.failure?.errorDescription },
            isListeningLogEnabled: { listening.isEnabled },
            areRecommendationSignalsEnabled: { personalization.recommendationSignalsEnabled },
            changeToken: { collector.changeToken }
        ))
    }

    /// 收听日志与“记录搜索与识曲记录”两个开关是否都开着（没全开时详情页提示去设置）。
    var areSignalsFullyEnabled: Bool {
        sources.isListeningLogEnabled() && sources.areRecommendationSignalsEnabled()
    }

    /// 已加载的推荐；没有时为空。
    var entries: [GuessYouLikeEntry] {
        if case let .loaded(entries) = phase { entries } else { [] }
    }

    /// 有结果了（内容、不可用或失败）：详情页据此再开始“按主题”的计算，不和首屏争抢。
    var isSettled: Bool {
        switch phase {
        case .loaded, .unavailable, .failed: true
        case .idle, .loading: false
        }
    }

    /// 页面出现、信号或数据仓库变化时调用：结果仍对应当前输入就什么也不做。
    func loadIfNeeded(repository: ObjectIdentifier? = nil) async {
        let key = ResultKey(changeToken: sources.changeToken(), repository: repository)
        // 同一输入的读取正在进行：不重复发起。
        guard key != pendingKey else { return }
        if hasContent, key == resultKey { return }
        await load(key: key)
    }

    /// 下拉刷新 / 重试：总是重算（资料库快照在有效期内沿用缓存），已显示的内容保留到新结果回来。
    func refresh(repository: ObjectIdentifier? = nil) async {
        await load(key: ResultKey(changeToken: sources.changeToken(), repository: repository))
    }

    private func load(key: ResultKey) async {
        generation += 1
        let current = generation
        pendingKey = key
        let hadContent = hasContent
        if !hadContent { phase = .loading }

        let signals = await sources.collect()
        guard current == generation else { return }
        guard !Task.isCancelled else { return finishCancelled(hadContent: hadContent) }
        if signals.library.isEmpty, let failure = sources.libraryFailure() {
            pendingKey = nil
            // 刷新失败时保留已显示的内容；没有内容才显示失败。
            if !hadContent { phase = .failed(failure) }
            return
        }

        let computed = await GuessYouLikeComputation.compute(signals: signals, now: now(), limit: Self.limit)
        guard current == generation else { return }
        let entries = computed.result.items.compactMap { item in
            sources.resolve(item.track.ref).map { GuessYouLikeEntry(track: $0, reason: item.reason.message) }
        }
        summary = computed.summary
        if !entries.isEmpty {
            phase = .loaded(entries)
        } else if let reason = computed.result.unavailableReason {
            phase = .unavailable(reason.message)
        } else {
            phase = .unavailable(Self.unresolvedMessage)
        }
        resultKey = key
        pendingKey = nil
    }

    private var hasContent: Bool {
        switch phase {
        case .loaded, .unavailable: true
        case .idle, .loading, .failed: false
        }
    }

    /// 读取被取消（页面消失）：不写结果；没有内容就回到 idle，下次出现再算。
    private func finishCancelled(hadContent: Bool) {
        pendingKey = nil
        if !hadContent { phase = .idle }
    }

    /// 排出了推荐、但在资料库快照里一首也找不到（快照刚换过等）。
    nonisolated static var unresolvedMessage: String {
        String(localized: "推荐的歌暂时在资料库里找不到，下拉刷新再试试。")
    }
}

#if DEBUG_PANEL
import Foundation
import MusicMateCore

/// 示例收听日志：调试面板“写入示例收听日志”、截图钩子 `-MMDemoScreen listeningLogList`，以及 1.2 本地推荐演示用。
///
/// 纯函数：同样的资料库、`now` 与种子得到同样的结果。用给定资料库歌曲生成 `count` 条（30–500，默认 40）
/// 分布在 `now` 之前 30 天内的事件，按开始时间升序；引用全部取自给定资料库。分布按 `LocalRecommender` 的默认门槛设计：
/// - 主打艺人（带具体流派、在资料库里歌最多的艺人）约一半，十条里七条播完、一条跳过
///   → 「最近常听的艺人」（30 天内 ≥ 3 次）与「完成率较高的流派」（≥ 5 次、完成率 ≥ 50%）；
/// - 第二位艺人约四分之一，一半播完；其余散在别的艺人，每位最多 2 条 → 这些艺人仍算“很少听”，出「探索」；
///   散落的记录即使与主打艺人同流派，该流派的完成率仍不低于 50%；
/// - 「收藏但最近没播放」只看资料库的播放次数与上次播放时间，示例不影响它。
/// 时长按曲长（未知按 4 分钟）与结束方式生成：播完 93–100%、跳过 4–25 秒、切歌 35–85%、中断 10–60%；
/// 每 2–5 条连成一段收听，段与段不重叠，最近一段在 `now` 前 10–90 分钟结束。
nonisolated enum ListeningLogSampleGenerator {
    static let minimumEventCount = 30
    static let maximumEventCount = 500
    static let defaultEventCount = 40
    /// 事件都落在 `now` 之前这么多天内。
    static let windowDays = 30
    /// 截图钩子用的固定种子。
    static let defaultSeed: UInt64 = 20_261_113
    /// 调试面板取资料库（按标题排序）的前多少首。
    static let librarySampleSize = 100

    static func events(
        library: [TrackItem], now: Date, seed: UInt64, count: Int = defaultEventCount
    ) -> [ListeningEvent] {
        guard !library.isEmpty else { return [] }
        var rng = SplitMix64(seed: seed)
        let total = min(max(count, minimumEventCount), maximumEventCount)
        var slots = assign(library, total: total, rng: &rng)
        shuffle(&slots, rng: &rng)
        return timeline(slots, now: now, rng: &rng)
    }

    /// 示例天气的轮换（最近一天起，一天一种）：雨天约占一半的天数，够“雨天常听”卡片的门槛（≥ 10 次）。
    static let sampleDayScenes: [WeatherScene] = [.rainy, .sunny, .overcast, .rainy, .sunny, .rainy]

    /// 给示例记录配上天气（`-MMDemoScreen listeningLogList:weather` / `recommendations:weather`）：按开始时间所在的日期，
    /// 最近一天起按 ``sampleDayScenes`` 轮流，同一天的记录同一种天气；晴天里 6 点前、19 点起的记录记为夜晚。温度带都记为舒适。
    static func addingWeather(to events: [ListeningEvent], calendar: Calendar = .current) -> [ListeningEvent] {
        let days = Set(events.map { calendar.startOfDay(for: $0.startAt) }).sorted(by: >)
        let dayIndex = Dictionary(uniqueKeysWithValues: days.enumerated().map { ($1, $0) })
        return events.map { event in
            var event = event
            let index = dayIndex[calendar.startOfDay(for: event.startAt)] ?? 0
            let isDaylight = (6 ..< 19).contains(calendar.component(.hour, from: event.startAt))
            var scene = sampleDayScenes[index % sampleDayScenes.count]
            if scene == .sunny, !isDaylight { scene = .night }
            event.weather = ListeningWeather(scene: scene, isDaylight: isDaylight, temperatureBand: .comfortable)
            return event
        }
    }

    // MARK: 分配

    private nonisolated struct Slot {
        var track: TrackItem
        var reason: ListeningEndReason
    }

    /// 主打艺人：十条里七条播完。
    private static let focusPattern: [ListeningEndReason] = [
        .completed, .completed, .skipped, .completed, .completed, .switched, .completed, .completed, .interrupted, .completed,
    ]
    /// 第二位艺人：一半播完。
    private static let secondPattern: [ListeningEndReason] = [
        .completed, .skipped, .completed, .switched, .completed, .interrupted, .completed, .skipped, .completed, .switched,
    ]
    /// 散落在其他艺人的记录。
    private static let scatterPattern: [ListeningEndReason] = [.skipped, .completed, .interrupted, .completed, .switched]

    /// 与 `LocalRecommender` 相同的名字归并：去首尾空白、忽略大小写与全半角。
    private static func normalizedKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }

    private static let ignoredGenreKeys = Set(LocalRecommendationConfig().ignoredGenreNames.map(normalizedKey))

    /// 带具体流派（不是“音乐”之类的泛化流派）。
    private static func hasSpecificGenre(_ track: TrackItem) -> Bool {
        track.genreNames.contains { name in
            let key = normalizedKey(name)
            return !key.isEmpty && !ignoredGenreKeys.contains(key)
        }
    }

    private static func assign(_ library: [TrackItem], total: Int, rng: inout SplitMix64) -> [Slot] {
        var order: [String] = []
        var byArtist: [String: [TrackItem]] = [:]
        var unnamed: [TrackItem] = []
        for track in library {
            let key = normalizedKey(track.artistName)
            guard !key.isEmpty else {
                unnamed.append(track)
                continue
            }
            if byArtist[key] == nil { order.append(key) }
            byArtist[key, default: []].append(track)
        }
        // 主打与第二位：带具体流派的优先，再按歌多、在资料库里出现得早。
        let ranked = order.enumerated().sorted { a, b in
            let tracksA = byArtist[a.element] ?? [], tracksB = byArtist[b.element] ?? []
            let genreA = tracksA.contains(where: hasSpecificGenre), genreB = tracksB.contains(where: hasSpecificGenre)
            if genreA != genreB { return genreA }
            if tracksA.count != tracksB.count { return tracksA.count > tracksB.count }
            return a.offset < b.offset
        }.map(\.element)

        func pool(_ tracks: [TrackItem]) -> [TrackItem] {
            let specific = tracks.filter(hasSpecificGenre)
            return specific.isEmpty ? tracks : specific
        }
        let focusTracks = shuffled(ranked.first.map { pool(byArtist[$0] ?? []) } ?? library, rng: &rng)
        let secondTracks = shuffled(ranked.dropFirst().first.map { pool(byArtist[$0] ?? []) } ?? [], rng: &rng)
        var others = ranked.dropFirst(2).map { byArtist[$0] ?? [] }
        if !ranked.isEmpty, !unnamed.isEmpty { others.append(unnamed) }

        var focusCount = total / 2
        let secondCount = secondTracks.isEmpty ? 0 : total / 4
        // 散落：其他艺人轮流分，每位最多 2 条；放不下的归主打艺人。
        let scatterTarget = total - focusCount - secondCount
        var scatter: [Slot] = []
        for _ in 0 ..< 2 {
            for tracks in others where scatter.count < scatterTarget {
                let track = tracks[rng.int(in: 0 ... tracks.count - 1)]
                scatter.append(Slot(track: track, reason: scatterPattern[scatter.count % scatterPattern.count]))
            }
        }
        focusCount += scatterTarget - scatter.count

        var slots: [Slot] = []
        for index in 0 ..< focusCount {
            slots.append(Slot(track: focusTracks[index % focusTracks.count], reason: focusPattern[index % focusPattern.count]))
        }
        for index in 0 ..< secondCount {
            slots.append(Slot(track: secondTracks[index % secondTracks.count], reason: secondPattern[index % secondPattern.count]))
        }
        return slots + scatter
    }

    // MARK: 时间线

    private static func timeline(_ slots: [Slot], now: Date, rng: inout SplitMix64) -> [ListeningEvent] {
        var sessions: [[Slot]] = []
        var index = 0
        while index < slots.count {
            let size = min(rng.int(in: 2 ... 5), slots.count - index)
            sessions.append(Array(slots[index ..< index + size]))
            index += size
        }
        let day: TimeInterval = 86_400
        // 各段大致均匀地分布在最近 28 天（留出余量），每段在网格点之前随机提前不超过间隔的一半。
        let spacing = 28 * day / Double(max(sessions.count, 1))
        var events: [ListeningEvent] = []
        var laterStart = now
        for (offset, session) in sessions.enumerated() {
            let jitter = offset == 0
                ? Double(rng.int(in: 600 ... 5_400))
                : Double(rng.int(in: 0 ... Int(min(36_000, spacing / 2))))
            var end = min(now - Double(offset) * spacing - jitter, laterStart - 600)
            for slot in session.reversed() {
                let observed = observedSeconds(slot, rng: &rng)
                let start = end - observed
                events.append(ListeningEvent(track: slot.track.ref, startAt: start, observedSeconds: observed, endReason: slot.reason))
                laterStart = start
                end = start - Double(rng.int(in: 2 ... 40))
            }
        }
        return events.sorted { $0.startAt < $1.startAt }
    }

    private static func observedSeconds(_ slot: Slot, rng: inout SplitMix64) -> TimeInterval {
        let duration = min(max(slot.track.duration ?? 240, 60), 1_200)
        let seconds: TimeInterval = switch slot.reason {
        case .completed: duration * (0.93 + 0.07 * rng.unit())
        case .skipped: Double(rng.int(in: 4 ... 25))
        case .switched: duration * (0.35 + 0.5 * rng.unit())
        case .interrupted: duration * (0.1 + 0.5 * rng.unit())
        }
        return seconds.rounded()
    }

    // MARK: 随机

    private static func shuffled<T>(_ items: [T], rng: inout SplitMix64) -> [T] {
        var items = items
        shuffle(&items, rng: &rng)
        return items
    }

    /// Fisher–Yates（自己实现，不依赖标准库 shuffle 的算法细节，保证同种子结果稳定）。
    private static func shuffle<T>(_ items: inout [T], rng: inout SplitMix64) {
        guard items.count > 1 else { return }
        for index in stride(from: items.count - 1, to: 0, by: -1) {
            items.swapAt(index, rng.int(in: 0 ... index))
        }
    }
}

extension AppEnvironment {
    /// 写入示例收听日志（调试面板、`-MMDemoScreen listeningLogList`）：取当前数据仓库资料库按标题排序的前 100 首，
    /// 用 `ListeningLogSampleGenerator` 生成事件；记录未开启时一并开启，再经 `listening.appendSampleEvents` 依次写入
    /// （排在已排队的写入之后）。返回写入条数；资料库为空时返回 0（不写入、不改开关）。
    /// `withWeather` 为 true 时按天配上示例天气（``ListeningLogSampleGenerator/addingWeather(to:calendar:)``）。
    func writeSampleListeningLog(now: Date = Date(), seed: UInt64, withWeather: Bool = false) async throws -> Int {
        guard listening.isAvailable else { throw ListeningSampleWriteError.unavailable }
        let page = try await repository.librarySongs(LibraryQuery(limit: ListeningLogSampleGenerator.librarySampleSize))
        var events = ListeningLogSampleGenerator.events(library: page.items, now: now, seed: seed)
        guard !events.isEmpty else { return 0 }
        if withWeather { events = ListeningLogSampleGenerator.addingWeather(to: events) }
        if !listening.isEnabled { listening.setEnabled(true) }
        try await listening.appendSampleEvents(events)
        return events.count
    }
}
#endif

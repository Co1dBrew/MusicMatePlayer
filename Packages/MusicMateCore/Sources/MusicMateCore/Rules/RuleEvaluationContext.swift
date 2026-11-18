import Foundation

/// 规则求值时用到的收听记录（FR-WX-07"收听时天气"条件）：每首资料库曲目在各情境下的播放次数，
/// 以及没有天气的播放次数。由收听日志与资料库建好后传给 ``RuleEvaluator``。
///
/// - 记录按 ``TrackRef/match(_:)``（ISRC → catalogId → libraryId）对应到资料库曲目，对应不到的不计；
///   对应方式与 ``WeatherHabitBuilder``、``LocalRecommender`` 相同（资料库里有重复时记到下标最小的一首）。
/// - 每条记录算一次播放，含中途跳过的（与 FR-WX-11 的次数口径一致）。
/// - 没有天气的记录（1.4 之前的、当时没有天气数据的）可能属于任何情境：求值时用来区分"不匹配"与"未知"，不当作 0。
/// - ``empty``（收听日志关着、没有记录）：任何曲目在任何情境下都是 0 次，"收听时天气"条件都不匹配。
public struct RuleEvaluationContext: Sendable, Hashable {
    /// 一首资料库曲目的播放次数。
    private struct Plays: Sendable, Hashable {
        var byScene: [WeatherScene: Int] = [:]
        var withoutWeather = 0
    }

    private var plays: [TrackRef: Plays]

    /// 没有收听记录。
    public static let empty = RuleEvaluationContext(plays: [:])

    private init(plays: [TrackRef: Plays]) {
        self.plays = plays
    }

    /// 用收听记录建上下文。`library` 为参与求值的资料库曲目（与传给 ``RuleEvaluator`` 的是同一批）。
    /// 线性复杂度（记录数 + 曲目数）；App 应放到主线程外。
    public init(events: some Sequence<ListeningEvent>, library: [RuleTrack]) {
        var index = LibraryRefIndex(library)
        var plays: [TrackRef: Plays] = [:]
        for event in events {
            guard let hit = index.index(of: event.track) else { continue }
            let ref = library[hit].ref
            if let scene = event.weather?.scene {
                plays[ref, default: Plays()].byScene[scene, default: 0] += 1
            } else {
                plays[ref, default: Plays()].withoutWeather += 1
            }
        }
        self.plays = plays
    }

    /// 没有任何对应到资料库的记录。
    public var isEmpty: Bool { plays.isEmpty }

    /// `ref` 在 `scene` 情境下的播放次数（只算带天气的记录）。
    public func playCount(of ref: TrackRef, in scene: WeatherScene) -> Int {
        plays[ref]?.byScene[scene] ?? 0
    }

    /// `ref` 没有天气的播放次数（可能属于任何情境）。
    public func playCountWithoutWeather(of ref: TrackRef) -> Int {
        plays[ref]?.withoutWeather ?? 0
    }

    /// "在 `scene` 下播放过不少于 `minimum` 次"：该情境的次数已够 → 匹配；加上没有天气的次数才可能够 → 未知；
    /// 否则不匹配。
    func outcome(for ref: TrackRef, playedIn scene: WeatherScene, atLeast minimum: Int) -> RuleOutcome {
        let entry = plays[ref]
        let known = entry?.byScene[scene] ?? 0
        if known >= minimum { return .match }
        if known + (entry?.withoutWeather ?? 0) >= minimum { return .unknown }
        return .noMatch
    }
}

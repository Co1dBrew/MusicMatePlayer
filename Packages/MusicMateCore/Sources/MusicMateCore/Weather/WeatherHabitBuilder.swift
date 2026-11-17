import Foundation

/// 从收听日志构建用户自己的天气习惯（PRD FR-WX-10、FR-WX-02），给
/// ``WeatherMapping/affinity(scene:genreNames:artistName:habit:config:)`` 用。纯函数，只在端上计算。
///
/// - ``WeatherHabit/totalRecords``：这个情境（在时间窗内）的收听记录条数，含跳过的、对应不到资料库的。
/// - 流派、艺人的播放次数只算没被跳过（`endReason != .skipped`）、且能对应到资料库曲目的记录
///   （对应规则同 ``LocalRecommender``）。名字按 ``PreferenceProfile/nameKey(_:)`` 归并，
///   一首歌的同一流派只计一次，名字为空的不计；笼统流派在 ``WeatherMapping`` 读取习惯时再排除。
/// - 没带天气的记录（旧记录、当时没有天气数据）不属于任何情境。
public enum WeatherHabitBuilder {
    /// `scene` 的习惯；这个情境（在 `interval` 内）没有任何记录时为 `nil`。
    /// `interval` 为 `nil` 时用全部记录，否则只用 `startAt` 在其中（含两端）的记录。
    public static func habit(
        for scene: WeatherScene,
        events: [ListeningEvent],
        library: [RuleTrack],
        within interval: DateInterval? = nil
    ) -> WeatherHabit? {
        habits(events: events.filter { $0.weather?.scene == scene }, library: library, within: interval)[scene]
    }

    /// 每个有记录的情境的习惯（没有记录的情境不在结果里）。`interval` 同 ``habit(for:events:library:within:)``。
    public static func habits(
        events: [ListeningEvent],
        library: [RuleTrack],
        within interval: DateInterval? = nil
    ) -> [WeatherScene: WeatherHabit] {
        struct Tally {
            var total = 0
            var genres: [String: Int] = [:]
            var artists: [String: Int] = [:]
        }
        var tallies: [WeatherScene: Tally] = [:]
        var refIndex = LibraryRefIndex(library)
        var trackKeys: [Int: (artist: String, genres: [String])] = [:]
        func keys(_ index: Int) -> (artist: String, genres: [String]) {
            if let hit = trackKeys[index] { return hit }
            let track = library[index]
            var genres: [String] = []
            for name in track.genreNames {
                let key = PreferenceProfile.nameKey(name)
                if !key.isEmpty, !genres.contains(key) { genres.append(key) }
            }
            let entry = (artist: PreferenceProfile.nameKey(track.artistName), genres: genres)
            trackKeys[index] = entry
            return entry
        }

        for event in events {
            guard let scene = event.weather?.scene else { continue }
            if let interval, !interval.contains(event.startAt) { continue }
            var tally = tallies[scene] ?? Tally()
            tally.total += 1
            if event.endReason != .skipped, let index = refIndex.index(of: event.track) {
                let (artist, genres) = keys(index)
                if !artist.isEmpty { tally.artists[artist, default: 0] += 1 }
                for genre in genres { tally.genres[genre, default: 0] += 1 }
            }
            tallies[scene] = tally
        }
        return tallies.reduce(into: [:]) { result, entry in
            result[entry.key] = WeatherHabit(
                scene: entry.key,
                genrePlayCounts: entry.value.genres,
                artistPlayCounts: entry.value.artists,
                totalRecords: entry.value.total
            )
        }
    }
}

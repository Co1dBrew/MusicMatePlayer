import Foundation
import MusicMateCore

/// 曲库取歌（每日推荐用：`MusicRepository` 的 `catalogTopSongs`、`catalogChartSongs`、`catalogSongs(matching:)`、
/// `songs(in:)`）两种仓库实现共用的规则。
nonisolated enum CatalogSongFetch {
    /// 四个方法 `limit` 的上限；小于 1 按 1 算。
    static let maxLimit = 100

    static func clampedLimit(_ limit: Int) -> Int {
        min(max(1, limit), maxLimit)
    }

    /// 艺人名的比对键：兼容字符折叠（全半角）、不区分大小写、去掉首尾空白、连续空白压成一个空格；
    /// 保留变音符号（与 Core 规则文本的标准化一致，"é" 与 "e" 不同）。
    static func artistKey(_ name: String) -> String {
        name.precomposedStringWithCompatibilityMapping
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// 在按名字搜到的艺人里挑一个：标准化后与 `name` 完全相同的优先（取第一个），否则取第一个结果；没有候选返回 nil。
    static func bestArtist<Candidate>(in candidates: [Candidate], named name: String, nameOf: (Candidate) -> String) -> Candidate? {
        let key = artistKey(name)
        return candidates.first { artistKey(nameOf($0)) == key } ?? candidates.first
    }
}

nonisolated extension TrackItem {
    /// 转成 Core 规则 / 推荐用的 `RuleTrack`：ref 原样（资料库歌曲带 libraryId；曲库歌曲为 catalogId + isrc，libraryId 为 nil），
    /// 可空字段（播放次数、上次播放、加入时间、时长、专辑）保持 nil，即"未知"，不填 0。
    var ruleTrack: RuleTrack {
        RuleTrack(
            ref: ref,
            title: title,
            artistName: artistName,
            albumTitle: albumTitle,
            genreNames: genreNames,
            libraryAddedDate: libraryAddedDate,
            lastPlayedDate: lastPlayedDate,
            playCount: playCount,
            duration: duration
        )
    }
}

nonisolated extension Sequence where Element == TrackItem {
    /// 按 `id` 去重：保留先出现的，顺序不变。
    func uniquedByID() -> [TrackItem] {
        var seen = Set<String>()
        return filter { seen.insert($0.id).inserted }
    }
}

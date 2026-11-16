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

    // MARK: 曲目 → 专辑 / 艺人（`MusicRepository.album(containing:)` / `artists(of:)`，两种实现共用）

    /// 按名字挑**同名**艺人（`artistKey` 标准化后完全相同，取第一个）；没有同名的返回 nil（不像 `bestArtist` 退回第一个结果）。
    static func sameNamedArtist<Candidate>(in candidates: [Candidate], named name: String, nameOf: (Candidate) -> String) -> Candidate? {
        let key = artistKey(name)
        guard !key.isEmpty else { return nil }
        return candidates.first { artistKey(nameOf($0)) == key }
    }

    /// 按“专辑名 + 艺人名”兜底找曲目所在的专辑时挑结果：专辑名（`artistKey` 标准化）必须相同；其中专辑艺人与署名相同的优先，
    /// 其次专辑艺人与署名互相包含的（“A” 与 “A feat. B”）。都对不上返回 nil——宁可说找不到，也不打开另一张同名专辑。
    static func bestAlbum<Candidate>(
        in candidates: [Candidate],
        titled title: String,
        artistNamed artist: String,
        titleOf: (Candidate) -> String,
        artistOf: (Candidate) -> String
    ) -> Candidate? {
        let titleKey = artistKey(title)
        guard !titleKey.isEmpty else { return nil }
        let credit = artistKey(artist)
        let sameTitle = candidates.filter { artistKey(titleOf($0)) == titleKey }
        if let exact = sameTitle.first(where: { artistKey(artistOf($0)) == credit }) { return exact }
        guard !credit.isEmpty else { return nil }
        return sameTitle.first { candidate in
            let key = artistKey(artistOf(candidate))
            return !key.isEmpty && (credit.contains(key) || key.contains(credit))
        }
    }

    /// 一行署名拆成各位艺人：“A & B”“A, B”“A，B”“A、B”“A / B”“A; B”“A feat. B”“A ft. B”“A featuring B”（不区分大小写），
    /// 去首尾空白、丢空项、按 `artistKey` 去重，顺序不变；拆不开时只有它自己（空白署名为空数组）。
    /// 调用方先按整串找同名艺人（“Simon & Garfunkel” 本身就是一位），找不到再用拆开的结果。
    static func artistCredits(_ credit: String) -> [String] {
        let separator = #/\s*(?:&|,|，|、|/|;|；|\s(?:feat\.?|ft\.?|featuring)\s)\s*/#.ignoresCase()
        var seen = Set<String>()
        return credit.split(separator: separator)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert(artistKey($0)).inserted }
    }
}

nonisolated extension TrackItem {
    /// 引擎认不出来源、只按显示信息构造的占位条目（id 前缀 `PlayerCoordinator.unknownTrackPrefix`）：没有可查的专辑、艺人。
    var isPlaybackPlaceholder: Bool {
        id.hasPrefix(PlayerCoordinator.unknownTrackPrefix)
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

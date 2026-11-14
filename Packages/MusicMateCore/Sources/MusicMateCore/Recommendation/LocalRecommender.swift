import Foundation

/// 可解释的本地推荐（PRD FR-REC-03）：只用传入的收听日志与资料库元数据在端上计算，不联网、不上传。
///
/// - 不编造：日志关闭、资料库为空、日志不足 ``LocalRecommendationConfig/minimumEventCount`` 条时不生成任何卡片，
///   只给出 ``LocalRecommendationResult/unavailableReason``；某类卡片条件不满足时记入
///   ``LocalRecommendationResult/skipped``。可空字段（播放次数、上次播放时间）未知时不当作 0 或"没播放"。
/// - 结果确定：同样的输入得到同样的输出；所有排序都有完整的次序键（最后按标题、`preferredKey`），
///   不依赖字典遍历顺序，也不随收听记录的先后顺序变化。
/// - 收听记录按 ``TrackRef/match(_:)``（ISRC → catalogId → libraryId）对应到资料库曲目：
///   先用三种 ID 的索引取候选再确认，整体为线性复杂度（排序除外）。一条记录对应到多首资料库曲目时
///   （资料库里有重复），取下标最小的一首。对应不到的记录只计入总条数，不参与按艺人、流派的统计。
/// - 艺人、流派按名字归并：去首尾空白、忽略大小写与全半角；名字为空的不参与。
public enum LocalRecommender {
    public static func recommend(
        events: [ListeningEvent],
        library: [RuleTrack],
        now: Date,
        config: LocalRecommendationConfig = LocalRecommendationConfig()
    ) -> LocalRecommendationResult {
        guard config.isListeningLogEnabled else {
            let summary = LocalRecommendationSummary(eventCount: 0, matchedEventCount: 0, libraryTrackCount: library.count)
            return LocalRecommendationResult(unavailable: .listeningLogDisabled, summary: summary)
        }
        let analysis = Analysis(events: events, library: library, now: now, config: config)
        let summary = analysis.summary
        if library.isEmpty {
            return LocalRecommendationResult(unavailable: .emptyLibrary, summary: summary)
        }
        let required = max(1, config.minimumEventCount)
        guard summary.eventCount >= required else {
            return LocalRecommendationResult(
                unavailable: .insufficientEvents(count: summary.eventCount, required: required), summary: summary
            )
        }

        var cards: [LocalRecommendationCard] = []
        var skipped: [LocalRecommendationSkip] = []
        for kind in LocalRecommendationKind.allCases {
            switch analysis.outcome(for: kind) {
            case .card(let card): cards.append(card)
            case .skipped(let reason): skipped.append(LocalRecommendationSkip(kind: kind, reason: reason))
            }
        }
        return LocalRecommendationResult(
            cards: cards, unavailableReason: cards.isEmpty ? .noQualifiedCard : nil, skipped: skipped, summary: summary
        )
    }
}

extension LocalRecommendationResult {
    fileprivate init(unavailable reason: LocalRecommendationUnavailableReason, summary: LocalRecommendationSummary) {
        self.init(cards: [], unavailableReason: reason, skipped: [], summary: summary)
    }
}

// MARK: - 计算

extension LocalRecommender {
    fileprivate enum CardOutcome {
        case card(LocalRecommendationCard)
        case skipped(String)
    }

    /// 一条对应到资料库曲目的收听记录。
    fileprivate struct MatchedEvent {
        let startAt: Date
        let endReason: ListeningEndReason
        /// 资料库曲目下标。
        let index: Int
    }

    fileprivate struct GenreScore {
        let key: String
        let sessions: Int
        let completed: Int
    }

    /// 窗口起点：`now − days×86400 秒`。
    fileprivate static func cutoff(days: Int, now: Date) -> Date {
        now.addingTimeInterval(-Double(days) * 86_400)
    }

    /// 可空值降序：都有值时大者在前，有值的排在 `nil` 前；相等（含都为 `nil`）返回 `nil`，交给下一个排序键。
    fileprivate static func descending<T: Comparable>(_ a: T?, _ b: T?) -> Bool? {
        switch (a, b) {
        case let (a?, b?): return a == b ? nil : a > b
        case (.some, .none): return true
        case (.none, .some): return false
        case (.none, .none): return nil
        }
    }

    fileprivate static func percent(_ rate: Double) -> String {
        "\(Int((rate * 100).rounded()))%"
    }

    /// 预处理后的输入：艺人 / 流派归并键、记录与资料库曲目的对应。
    fileprivate struct Analysis {
        let library: [RuleTrack]
        let now: Date
        let config: LocalRecommendationConfig
        /// 每张卡片的曲目上限。
        let cap: Int
        /// 每首资料库曲目的艺人键；艺人名为空时为 `nil`。
        let artistKeys: [String?]
        /// 艺人键 → 展示名（资料库中第一次出现的写法）。
        let artistNames: [String: String]
        /// 每首资料库曲目的流派键（已去重、已排除泛化流派）。
        let genreKeys: [[String]]
        /// 流派键 → 展示名（资料库中第一次出现的写法）。
        let genreNames: [String: String]
        /// 不晚于 `now`、且对应到资料库曲目的记录。
        let matched: [MatchedEvent]
        let summary: LocalRecommendationSummary

        init(events: [ListeningEvent], library: [RuleTrack], now: Date, config: LocalRecommendationConfig) {
            self.library = library
            self.now = now
            self.config = config
            cap = max(1, config.maxTracksPerCard)

            // 名字归并：同一个原始字符串只折叠一次。
            var normalized: [String: (key: String, display: String)] = [:]
            func normalize(_ raw: String) -> (key: String, display: String)? {
                if let hit = normalized[raw] { return hit.key.isEmpty ? nil : hit }
                let display = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let entry = (key: display.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil), display: display)
                normalized[raw] = entry
                return entry.key.isEmpty ? nil : entry
            }
            let ignoredGenres = Set(config.ignoredGenreNames.compactMap { normalize($0)?.key })

            var artistKeys: [String?] = []
            var artistNames: [String: String] = [:]
            var genreKeys: [[String]] = []
            var genreNames: [String: String] = [:]
            var byISRC: [String: [Int]] = [:]
            var byCatalog: [String: [Int]] = [:]
            var byLibraryId: [String: [Int]] = [:]
            artistKeys.reserveCapacity(library.count)
            genreKeys.reserveCapacity(library.count)
            for (index, track) in library.enumerated() {
                let artist = normalize(track.artistName)
                artistKeys.append(artist?.key)
                if let artist, artistNames[artist.key] == nil { artistNames[artist.key] = artist.display }

                var keys: [String] = []
                for name in track.genreNames {
                    guard let genre = normalize(name), !ignoredGenres.contains(genre.key), !keys.contains(genre.key) else {
                        continue
                    }
                    keys.append(genre.key)
                    if genreNames[genre.key] == nil { genreNames[genre.key] = genre.display }
                }
                genreKeys.append(keys)

                if let isrc = track.ref.isrc { byISRC[isrc, default: []].append(index) }
                if let id = track.ref.catalogId { byCatalog[id, default: []].append(index) }
                if let id = track.ref.libraryId { byLibraryId[id, default: []].append(index) }
            }

            // 与 `ref` 为同一首歌（match == .same）的曲目必与之共享某种 ID，必在三个桶之一；
            // 桶内下标递增，各桶第一个确认的即该桶最小，再取三桶最小。
            func firstMatch(_ ref: TrackRef) -> Int? {
                let buckets = [
                    ref.isrc.flatMap { byISRC[$0] },
                    ref.catalogId.flatMap { byCatalog[$0] },
                    ref.libraryId.flatMap { byLibraryId[$0] },
                ]
                var best: Int?
                for case let bucket? in buckets {
                    guard let hit = bucket.first(where: { ref.match(library[$0].ref) == .same }) else { continue }
                    if best.map({ hit < $0 }) ?? true { best = hit }
                }
                return best
            }

            var cache: [TrackRef: Int?] = [:]
            var matched: [MatchedEvent] = []
            var eventCount = 0
            for event in events where event.startAt <= now {
                eventCount += 1
                let index: Int?
                if let cached = cache[event.track] {
                    index = cached
                } else {
                    index = firstMatch(event.track)
                    cache[event.track] = .some(index)
                }
                if let index {
                    matched.append(MatchedEvent(startAt: event.startAt, endReason: event.endReason, index: index))
                }
            }

            self.artistKeys = artistKeys
            self.artistNames = artistNames
            self.genreKeys = genreKeys
            self.genreNames = genreNames
            self.matched = matched
            summary = LocalRecommendationSummary(
                eventCount: eventCount, matchedEventCount: matched.count, libraryTrackCount: library.count
            )
        }

        func outcome(for kind: LocalRecommendationKind) -> CardOutcome {
            switch kind {
            case .recentArtist: recentArtist()
            case .dormantFavorites: dormantFavorites()
            case .highCompletionGenres: highCompletionGenres()
            case .exploration: exploration()
            }
        }

        /// 最后的排序键：标题、`preferredKey`、下标。
        private func tieBreak(_ i: Int, _ j: Int) -> Bool {
            let a = library[i], b = library[j]
            if a.title != b.title { return a.title < b.title }
            let keyA = a.ref.preferredKey, keyB = b.ref.preferredKey
            if keyA != keyB { return keyA < keyB }
            return i < j
        }

        // MARK: 最近常听的艺人

        private func recentArtist() -> CardOutcome {
            let days = max(1, config.recentArtistWindowDays)
            let cutoff = LocalRecommender.cutoff(days: days, now: now)
            var plays: [String: Int] = [:]
            var latest: [String: Date] = [:]
            var trackPlays: [Int: Int] = [:]
            for event in matched where event.startAt >= cutoff && event.endReason != .skipped {
                guard let artist = artistKeys[event.index] else { continue }
                plays[artist, default: 0] += 1
                trackPlays[event.index, default: 0] += 1
                if latest[artist].map({ event.startAt > $0 }) ?? true { latest[artist] = event.startAt }
            }
            // 次数多者优先；同次数时最近一次播放较晚者优先；再按艺人键。比较是全序，结果与遍历顺序无关。
            let top = plays.max { a, b in
                if a.value != b.value { return a.value < b.value }
                let latestA = latest[a.key] ?? .distantPast, latestB = latest[b.key] ?? .distantPast
                if latestA != latestB { return latestA < latestB }
                return a.key > b.key
            }
            guard let top else {
                return .skipped("过去 \(days) 天的收听日志里没有能对应到资料库歌曲的播放记录（跳过的不算）。")
            }
            let minimum = max(1, config.recentArtistMinimumPlays)
            guard top.value >= minimum else {
                return .skipped("过去 \(days) 天没有哪位资料库艺人的播放次数达到 \(minimum) 次（最多 \(top.value) 次）。")
            }

            let indices = library.indices.filter { artistKeys[$0] == top.key }.sorted { i, j in
                let playsI = trackPlays[i] ?? 0, playsJ = trackPlays[j] ?? 0
                if playsI != playsJ { return playsI > playsJ }
                if let order = LocalRecommender.descending(library[i].playCount, library[j].playCount) { return order }
                if let order = LocalRecommender.descending(library[i].libraryAddedDate, library[j].libraryAddedDate) {
                    return order
                }
                return tieBreak(i, j)
            }
            let distinct = indices.count(where: { (trackPlays[$0] ?? 0) > 0 })
            let name = artistNames[top.key] ?? top.key
            let stats = LocalRecommendationStats.RecentArtist(
                artistName: name, windowDays: days, playCount: top.value,
                distinctTrackCount: distinct, libraryTrackCount: indices.count
            )
            return .card(LocalRecommendationCard(
                title: "最近常听的艺人：\(name)",
                reason: "过去 \(days) 天你在本 App 里播放资料库中 \(name) 的歌 \(top.value) 次（\(distinct) 首不同的歌），在资料库艺人里最多。",
                tracks: indices.prefix(cap).map { library[$0].ref },
                stats: .recentArtist(stats)
            ))
        }

        // MARK: 收藏但最近没播放

        private func dormantFavorites() -> CardOutcome {
            let days = max(1, config.dormantDays)
            let minimumPlays = max(1, config.dormantMinimumPlayCount)
            let cutoff = LocalRecommender.cutoff(days: days, now: now)
            // 本 App 日志在窗口内有记录（含跳过）的曲目：确定最近碰过，不推荐。
            var seenRecently = Set<Int>()
            for event in matched where event.startAt >= cutoff { seenRecently.insert(event.index) }

            var picked: [Int] = []
            var unknown = 0, missingLastPlayed = 0, missingPlayCount = 0
            for (index, track) in library.enumerated() {
                let lastPlayed: RuleOutcome
                if seenRecently.contains(index) {
                    lastPlayed = .noMatch
                } else if let date = track.lastPlayedDate {
                    lastPlayed = date < cutoff ? .match : .noMatch
                } else {
                    lastPlayed = .unknown
                }
                let playCount: RuleOutcome = track.playCount.map { $0 >= minimumPlays ? .match : .noMatch } ?? .unknown
                // 三值 AND：已确定不满足的不算"未知"；只有可能满足但缺字段的才单独计数。
                switch lastPlayed.and(playCount) {
                case .match:
                    picked.append(index)
                case .unknown:
                    unknown += 1
                    if lastPlayed == .unknown { missingLastPlayed += 1 }
                    if playCount == .unknown { missingPlayCount += 1 }
                case .noMatch:
                    break
                }
            }
            let unknownNote = unknown > 0 ? "另有 \(unknown) 首缺少播放次数或上次播放时间，无法判断，未纳入。" : ""
            guard !picked.isEmpty else {
                return .skipped("资料库里没有播放过至少 \(minimumPlays) 次、且超过 \(days) 天没有播放的歌。" + unknownNote)
            }
            // 播放次数多的在前；同次数时更久没播放的在前。
            picked.sort { i, j in
                if let order = LocalRecommender.descending(library[i].playCount, library[j].playCount) { return order }
                if let order = LocalRecommender.descending(library[j].lastPlayedDate, library[i].lastPlayedDate) {
                    return order
                }
                return tieBreak(i, j)
            }
            let stats = LocalRecommendationStats.DormantFavorites(
                days: days, minimumPlayCount: minimumPlays, matchedCount: picked.count,
                unknownCount: unknown, missingLastPlayedCount: missingLastPlayed, missingPlayCountCount: missingPlayCount
            )
            return .card(LocalRecommendationCard(
                title: "收藏但最近 \(days) 天没播放",
                reason: "资料库里有 \(picked.count) 首歌你播放过至少 \(minimumPlays) 次，但已超过 \(days) 天没有播放。" + unknownNote,
                tracks: picked.prefix(cap).map { library[$0].ref },
                stats: .dormantFavorites(stats)
            ))
        }

        // MARK: 完成率较高的流派

        private func highCompletionGenres() -> CardOutcome {
            let days = max(1, config.genreWindowDays)
            let cutoff = LocalRecommender.cutoff(days: days, now: now)
            var sessions: [String: Int] = [:]
            var completed: [String: Int] = [:]
            for event in matched where event.startAt >= cutoff {
                for genre in genreKeys[event.index] {
                    sessions[genre, default: 0] += 1
                    if event.endReason == .completed { completed[genre, default: 0] += 1 }
                }
            }
            guard !sessions.isEmpty else {
                return .skipped("过去 \(days) 天的收听日志里没有能对应到带流派信息的资料库歌曲的记录。")
            }
            let minimumSessions = max(1, config.genreMinimumSessions)
            let minimumRate = min(max(config.genreMinimumCompletionRate, 0), 1)
            let ranked = sessions.compactMap { entry -> GenreScore? in
                let genre = entry.key, count = entry.value
                let done = completed[genre] ?? 0
                guard count >= minimumSessions, Double(done) / Double(count) >= minimumRate - 1e-9 else { return nil }
                return GenreScore(key: genre, sessions: count, completed: done)
            }.sorted { a, b in
                // 完成率降序（整数交叉相乘，避免浮点误差），再按收听次数降序、流派键升序。
                let lhs = a.completed * b.sessions, rhs = b.completed * a.sessions
                if lhs != rhs { return lhs > rhs }
                if a.sessions != b.sessions { return a.sessions > b.sessions }
                return a.key < b.key
            }
            let top = Array(ranked.prefix(max(1, config.genreTopCount)))
            guard !top.isEmpty else {
                return .skipped(
                    "过去 \(days) 天没有流派同时达到至少 \(minimumSessions) 次收听、完成率不低于 \(LocalRecommender.percent(minimumRate)) 的门槛。"
                )
            }

            // 各入选流派的资料库歌曲：已知播放次数多的在前，再按加入时间新到旧。
            let rank = Dictionary(uniqueKeysWithValues: top.enumerated().map { ($1.key, $0) })
            var lists = Array(repeating: [Int](), count: top.count)
            for (index, keys) in genreKeys.enumerated() {
                for key in keys { if let r = rank[key] { lists[r].append(index) } }
            }
            for r in lists.indices {
                lists[r].sort { i, j in
                    if let order = LocalRecommender.descending(library[i].playCount, library[j].playCount) { return order }
                    if let order = LocalRecommender.descending(library[i].libraryAddedDate, library[j].libraryAddedDate) {
                        return order
                    }
                    return tieBreak(i, j)
                }
            }
            // 按流派名次轮流取歌，同一首只取一次，避免第一名流派占满整张卡片。
            var picked: [Int] = []
            var used = Set<Int>()
            var cursors = Array(repeating: 0, count: lists.count)
            var progressed = true
            while picked.count < cap, progressed {
                progressed = false
                for r in lists.indices where picked.count < cap {
                    while cursors[r] < lists[r].count, used.contains(lists[r][cursors[r]]) { cursors[r] += 1 }
                    guard cursors[r] < lists[r].count else { continue }
                    let index = lists[r][cursors[r]]
                    cursors[r] += 1
                    used.insert(index)
                    picked.append(index)
                    progressed = true
                }
            }

            let genres = top.map {
                LocalRecommendationStats.GenreCompletion.Genre(
                    name: genreNames[$0.key] ?? $0.key, sessionCount: $0.sessions, completedCount: $0.completed
                )
            }
            let details = genres.map {
                "\($0.name) 听了 \($0.sessionCount) 次、听完 \($0.completedCount) 次（\(LocalRecommender.percent($0.completionRate))）"
            }
            let stats = LocalRecommendationStats.GenreCompletion(
                windowDays: days, minimumSessions: minimumSessions, genres: genres
            )
            return .card(LocalRecommendationCard(
                title: "完成率较高的流派：" + genres.map(\.name).joined(separator: "、"),
                reason: "过去 \(days) 天你在本 App 里播放资料库歌曲时，" + details.joined(separator: "；")
                    + "。这些流派的歌你通常会听完。",
                tracks: picked.map { library[$0].ref },
                stats: .highCompletionGenres(stats)
            ))
        }

        // MARK: 探索

        private func exploration() -> CardOutcome {
            let maximumEvents = max(0, config.explorationMaximumEvents)
            let perArtist = max(1, config.explorationMaxTracksPerArtist)
            // 整份日志（不晚于 now）里各艺人资料库歌曲的记录条数，含跳过。
            var eventCounts: [String: Int] = [:]
            for event in matched {
                if let artist = artistKeys[event.index] { eventCounts[artist, default: 0] += 1 }
            }
            var libraryCounts: [String: Int] = [:]
            for case let artist? in artistKeys { libraryCounts[artist, default: 0] += 1 }
            let rareArtists = Set(libraryCounts.keys.filter { (eventCounts[$0] ?? 0) <= maximumEvents })
            guard !rareArtists.isEmpty else {
                return .skipped("资料库里每位艺人的歌在收听日志里都有超过 \(maximumEvents) 条记录，暂时没有可探索的艺人。")
            }

            // 加入资料库较新的在前（加入时间未知的排最后），再按艺人键、标题。
            let candidates = library.indices.filter { artistKeys[$0].map { rareArtists.contains($0) } ?? false }.sorted { i, j in
                if let order = LocalRecommender.descending(library[i].libraryAddedDate, library[j].libraryAddedDate) {
                    return order
                }
                let artistI = artistKeys[i] ?? "", artistJ = artistKeys[j] ?? ""
                if artistI != artistJ { return artistI < artistJ }
                return tieBreak(i, j)
            }
            var picked: [Int] = []
            var takenByArtist: [String: Int] = [:]
            var artistOrder: [String] = []
            for index in candidates {
                if picked.count >= cap { break }
                guard let artist = artistKeys[index] else { continue }
                let taken = takenByArtist[artist, default: 0]
                guard taken < perArtist else { continue }
                if taken == 0 { artistOrder.append(artist) }
                takenByArtist[artist] = taken + 1
                picked.append(index)
            }

            let artists = artistOrder.map {
                LocalRecommendationStats.Exploration.Artist(
                    name: artistNames[$0] ?? $0, eventCount: eventCounts[$0] ?? 0, libraryTrackCount: libraryCounts[$0] ?? 0
                )
            }
            let maxObserved = rareArtists.map { eventCounts[$0] ?? 0 }.max() ?? 0
            let shownNames = artists.prefix(3).map(\.name)
            let who: String
            if rareArtists.count == 1 {
                who = "\(shownNames.joined()) 的"
            } else {
                let joiner = rareArtists.count > shownNames.count ? "等" : "共"
                who = "\(shownNames.joined(separator: "、")) \(joiner) \(rareArtists.count) 位艺人的"
            }
            let records = maxObserved == 0
                ? "这些歌在本 App 的收听日志里还没有记录"
                : "这些艺人的收藏歌曲在本 App 的收听日志里每位最多只有 \(maxObserved) 条记录"
            let stats = LocalRecommendationStats.Exploration(
                maximumEvents: maximumEvents, artistCount: rareArtists.count,
                candidateTrackCount: candidates.count, artists: artists
            )
            return .card(LocalRecommendationCard(
                title: "探索：收藏了但很少听",
                reason: "你收藏了 \(who) \(candidates.count) 首歌，但\(records)。按加入资料库的时间从新到旧推荐。",
                tracks: picked.map { library[$0].ref },
                stats: .exploration(stats)
            ))
        }
    }
}

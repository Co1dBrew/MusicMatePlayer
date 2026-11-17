import Foundation

/// 可解释的本地推荐（PRD FR-REC-03）：只用传入的收听日志与资料库元数据在端上计算，不联网、不上传。
///
/// - 不编造：日志关闭、资料库为空、日志不足 ``LocalRecommendationConfig/minimumEventCount`` 条时不生成任何卡片，
///   只给出 ``LocalRecommendationResult/unavailableReason``；某类卡片条件不满足时记入
///   ``LocalRecommendationResult/skipped``。可空字段（播放次数、上次播放时间）未知时不当作 0 或"没播放"。
/// - 结果确定：同样的输入得到同样的输出；所有排序都有完整的次序键（最后按标题、`preferredKey`），
///   不依赖字典遍历顺序，也不随收听记录的先后顺序变化。
/// - 收听记录按 ``TrackRef/match(_:)``（ISRC → catalogId → libraryId）对应到资料库曲目（``LibraryRefIndex``）：
///   先用三种 ID 的索引取候选再确认，整体为线性复杂度（排序除外）。一条记录对应到多首资料库曲目时
///   （资料库里有重复），取下标最小的一首。对应不到的记录只计入总条数，不参与按艺人、流派的统计。
/// - 艺人、流派按名字归并：去首尾空白、忽略大小写与全半角；名字为空的不参与。
/// - 卡片顺序：与当前天气情境一致的天气情境卡片（FR-WX-11）排在最前面；然后是
///   ``LocalRecommendationKind/ruleKinds`` 四类；其余天气情境卡片按这个情境下的收听次数从多到少排在最后。
///   有记录、但没出卡（记录不够、没有完成率较高的歌、超过张数上限）的情境记入跳过；没有记录的情境不记。
public enum LocalRecommender {
    /// - Parameter currentScene: 当前天气情境（没有天气数据时为 `nil`）。只决定天气情境卡片的取舍与先后：
    ///   这个情境有卡片时一定入选并排在最前面；不参与任何统计。
    public static func recommend(
        events: [ListeningEvent],
        library: [RuleTrack],
        now: Date,
        currentScene: WeatherScene? = nil,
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
        for kind in LocalRecommendationKind.ruleKinds {
            switch analysis.outcome(for: kind) {
            case .card(let card): cards.append(card)
            case .skipped(let reason): skipped.append(LocalRecommendationSkip(kind: kind, reason: reason))
            }
        }
        let scenes = analysis.weatherSceneCards(currentScene: currentScene)
        cards = scenes.leading + cards + scenes.trailing
        skipped += scenes.skipped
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
        /// 收听时的天气情境；没有天气数据（含旧记录）时为 `nil`。
        let scene: WeatherScene?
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

    /// 按名次轮流从各列表取下标追加到 `picked`，同一个下标只取一次（`picked` 里已有的不再取），取满 `cap` 为止。
    /// 避免第一名（流派、艺人）占满整张卡片。
    fileprivate static func interleave(_ lists: [[Int]], into picked: inout [Int], cap: Int) {
        var used = Set(picked)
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
        /// 不晚于 `now` 的记录里各天气情境的条数（含跳过、对应不到资料库的）。
        let scenePlays: [WeatherScene: Int]
        /// 同上，其中播完的条数。
        let sceneCompleted: [WeatherScene: Int]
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
            artistKeys.reserveCapacity(library.count)
            genreKeys.reserveCapacity(library.count)
            for track in library {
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
            }

            var refIndex = LibraryRefIndex(library)
            var matched: [MatchedEvent] = []
            var scenePlays: [WeatherScene: Int] = [:]
            var sceneCompleted: [WeatherScene: Int] = [:]
            var eventCount = 0
            for event in events where event.startAt <= now {
                eventCount += 1
                let scene = event.weather?.scene
                if let scene {
                    scenePlays[scene, default: 0] += 1
                    if event.endReason == .completed { sceneCompleted[scene, default: 0] += 1 }
                }
                if let index = refIndex.index(of: event.track) {
                    matched.append(MatchedEvent(startAt: event.startAt, endReason: event.endReason, index: index, scene: scene))
                }
            }

            self.artistKeys = artistKeys
            self.artistNames = artistNames
            self.genreKeys = genreKeys
            self.genreNames = genreNames
            self.matched = matched
            self.scenePlays = scenePlays
            self.sceneCompleted = sceneCompleted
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
            case let .weatherScene(scene): sceneCard(scene)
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

        /// 资料库歌曲的默认次序：已知播放次数多的在前，再按加入时间新到旧，最后按 ``tieBreak(_:_:)``。
        private func libraryOrder(_ i: Int, _ j: Int) -> Bool {
            if let order = LocalRecommender.descending(library[i].playCount, library[j].playCount) { return order }
            if let order = LocalRecommender.descending(library[i].libraryAddedDate, library[j].libraryAddedDate) {
                return order
            }
            return tieBreak(i, j)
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
                return libraryOrder(i, j)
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
            for r in lists.indices { lists[r].sort { libraryOrder($0, $1) } }
            // 按流派名次轮流取歌，同一首只取一次，避免第一名流派占满整张卡片。
            var picked: [Int] = []
            LocalRecommender.interleave(lists, into: &picked, cap: cap)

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

        // MARK: 天气情境（FR-WX-11）

        /// 天气情境卡片：有记录的情境按收听次数从多到少（再按情境声明顺序）逐个判断，`currentScene` 有卡片时优先入选；
        /// 最多 ``LocalRecommendationConfig/weatherSceneMaxCards`` 张，其余记入跳过。
        /// `leading` 是与 `currentScene` 一致的那张（排在所有卡片最前面），`trailing` 是其余入选的（排在规则卡片之后）。
        func weatherSceneCards(currentScene: WeatherScene?) -> (
            leading: [LocalRecommendationCard], trailing: [LocalRecommendationCard], skipped: [LocalRecommendationSkip]
        ) {
            let maxCards = max(0, config.weatherSceneMaxCards)
            let ranked = WeatherScene.allCases.enumerated()
                .compactMap { pair in scenePlays[pair.element].map { (scene: pair.element, plays: $0, order: pair.offset) } }
                .sorted { $0.plays != $1.plays ? $0.plays > $1.plays : $0.order < $1.order }
                .map { $0.scene }
            let ordered = ranked.filter { $0 == currentScene } + ranked.filter { $0 != currentScene }
            var leading: [LocalRecommendationCard] = []
            var trailing: [LocalRecommendationCard] = []
            var skipped: [LocalRecommendationSkip] = []
            for scene in ordered {
                let kind = LocalRecommendationKind.weatherScene(scene)
                switch sceneCard(scene) {
                case .skipped(let reason):
                    skipped.append(LocalRecommendationSkip(kind: kind, reason: reason))
                case .card where leading.count + trailing.count >= maxCards:
                    skipped.append(LocalRecommendationSkip(
                        kind: kind,
                        reason: "天气情境卡片最多 \(maxCards) 张，已由当前天气或收听次数更多的情境占满（你在\(scene.phraseName)听过 \(scenePlays[scene] ?? 0) 次）。"
                    ))
                case .card(let card):
                    if scene == currentScene { leading.append(card) } else { trailing.append(card) }
                }
            }
            return (leading, trailing, skipped)
        }

        /// 一个情境的卡片：这个情境下的收听记录不少于门槛时，推荐这个情境下完成率较高的资料库歌曲
        /// （收听次数多的在前，再按完成率）；不足上限时用这个情境下完成率较高的艺人的其他资料库歌曲补足
        /// （按艺人名次轮流取）。这个情境下完成率低的歌不进卡片；一首都没有时不出卡。
        private func sceneCard(_ scene: WeatherScene) -> CardOutcome {
            let name = scene.phraseName
            let plays = scenePlays[scene] ?? 0
            let minimumPlays = max(1, config.weatherSceneMinimumPlays)
            guard plays >= minimumPlays else {
                return .skipped("你在\(name)听过 \(plays) 次，不足 \(minimumPlays) 次。")
            }
            let minimumRate = min(max(config.weatherSceneMinimumCompletionRate, 0), 1)
            func isHigh(_ done: Int, of total: Int) -> Bool {
                done > 0 && Double(done) / Double(total) >= minimumRate - 1e-9
            }

            var trackPlays: [Int: Int] = [:], trackDone: [Int: Int] = [:]
            var artistPlays: [String: Int] = [:], artistDone: [String: Int] = [:]
            for event in matched where event.scene == scene {
                let done = event.endReason == .completed ? 1 : 0
                trackPlays[event.index, default: 0] += 1
                trackDone[event.index, default: 0] += done
                if let artist = artistKeys[event.index] {
                    artistPlays[artist, default: 0] += 1
                    artistDone[artist, default: 0] += done
                }
            }
            // 歌：这个情境下收听次数多的在前，再按完成率（整数交叉相乘，避免浮点误差）。
            let tracks = trackPlays.keys.filter { isHigh(trackDone[$0] ?? 0, of: trackPlays[$0] ?? 0) }.sorted { i, j in
                let playsI = trackPlays[i] ?? 0, playsJ = trackPlays[j] ?? 0
                if playsI != playsJ { return playsI > playsJ }
                let lhs = (trackDone[i] ?? 0) * playsJ, rhs = (trackDone[j] ?? 0) * playsI
                if lhs != rhs { return lhs > rhs }
                return tieBreak(i, j)
            }
            // 艺人：同样按收听次数、完成率，再按艺人键。
            let artists = artistPlays.keys.filter { isHigh(artistDone[$0] ?? 0, of: artistPlays[$0] ?? 0) }.sorted { a, b in
                let playsA = artistPlays[a] ?? 0, playsB = artistPlays[b] ?? 0
                if playsA != playsB { return playsA > playsB }
                let lhs = (artistDone[a] ?? 0) * playsB, rhs = (artistDone[b] ?? 0) * playsA
                if lhs != rhs { return lhs > rhs }
                return a < b
            }

            var picked = Array(tracks.prefix(cap))
            if picked.count < cap, !artists.isEmpty {
                // 补足：这些艺人在这个情境下没听过的资料库歌（听过的要么已入选，要么完成率低、不进）。
                let rank = Dictionary(uniqueKeysWithValues: artists.enumerated().map { ($1, $0) })
                var lists = Array(repeating: [Int](), count: artists.count)
                for (index, artist) in artistKeys.enumerated() {
                    guard let artist, let r = rank[artist], trackPlays[index] == nil else { continue }
                    lists[r].append(index)
                }
                for r in lists.indices { lists[r].sort { libraryOrder($0, $1) } }
                LocalRecommender.interleave(lists, into: &picked, cap: cap)
            }
            guard !picked.isEmpty else {
                return .skipped(
                    "你在\(name)听过 \(plays) 次，但这些记录里没有能对应到资料库、完成率不低于 \(LocalRecommender.percent(minimumRate)) 的歌或艺人。"
                )
            }
            let stats = LocalRecommendationStats.SceneHabit(
                scene: scene, playCount: plays, completedCount: sceneCompleted[scene] ?? 0,
                trackCount: tracks.count, artistCount: artists.count
            )
            return .card(LocalRecommendationCard(
                title: "\(name)常听",
                reason: "你在\(name)听过 \(plays) 次",
                tracks: picked.map { library[$0].ref },
                stats: .weatherScene(stats)
            ))
        }
    }
}

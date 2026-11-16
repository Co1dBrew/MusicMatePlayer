import Foundation

/// "猜你喜欢"的偏好计算：把资料库统计、收听日志、收藏 / 本机歌单、搜索与识曲记录合成一份 ``PreferenceProfile``。
///
/// - 同步纯函数：只用传入的数据在端上计算，不联网、不上传；同样的输入得到同样的输出。
/// - 权重与时间衰减见 ``PreferenceProfileConfig``。
/// - 曲目按 ``TrackRef/match(_:)``（ISRC → catalogId → libraryId）对应到资料库：先按三种 ID 建索引取候选再确认，
///   整体线性复杂度。对上时用资料库曲目的艺人、流派、专辑与 `preferredKey`（有重复时取下标最小的一首）；
///   对不上时只记信号自带的艺人（收听记录没有艺人）与曲目。
/// - 艺人、流派、专辑按名字归并（``PreferenceProfile/nameKey(_:)``），名字为空的不参与；
///   展示名取第一次出现的写法，资料库优先。
public struct PreferenceProfileBuilder: Sendable {
    public var config: PreferenceProfileConfig

    public init(config: PreferenceProfileConfig = PreferenceProfileConfig()) {
        self.config = config
    }

    public func build(from signals: PreferenceSignals, now: Date) -> PreferenceProfile {
        var accumulator = Accumulator(library: signals.library, now: now, config: config)
        accumulator.addLibraryStats()
        accumulator.addListening(signals.listeningEvents)
        accumulator.addSavedTracks(signals.savedTracks)
        accumulator.addSearches(signals.searches)
        accumulator.addRecognitions(signals.recognitions)
        return accumulator.makeProfile()
    }
}

// MARK: - 计算

/// 带时间的值：同一个键保留时间最晚的（同一时间保留先出现的）。
fileprivate struct Dated {
    var date: Date
    var value: String
}

fileprivate extension Dictionary where Key == String, Value == Dated {
    mutating func keepLatest(_ key: String, date: Date, value: String) {
        if let existing = self[key], existing.date >= date { return }
        self[key] = Dated(date: date, value: value)
    }
}

/// 搜索词匹配用的文本：规范化后的 UTF-8 字节（按字节找子串）与字符数。
fileprivate struct MatchText {
    let key: String
    let bytes: [UInt8]
    let length: Int

    init(_ key: String) {
        self.key = key
        bytes = Array(key.utf8)
        length = key.count
    }

    /// 互相包含：一方是另一方的子串。完全相同总算；否则被包含的一方至少 `minimumLength` 个字符。
    func mutuallyContains(_ other: MatchText, minimumLength: Int) -> Bool {
        if bytes == other.bytes { return true }
        let (short, long) = bytes.count < other.bytes.count ? (self, other) : (other, self)
        guard short.length >= minimumLength, short.bytes.count < long.bytes.count else { return false }
        return Self.contains(long.bytes, short.bytes)
    }

    private static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard let first = needle.first else { return true }
        var start = 0
        let last = haystack.count - needle.count
        while start <= last {
            if haystack[start] == first {
                var offset = 1
                while offset < needle.count, haystack[start + offset] == needle[offset] { offset += 1 }
                if offset == needle.count { return true }
            }
            start += 1
        }
        return false
    }
}

extension PreferenceProfileBuilder {
    fileprivate struct Accumulator {
        let library: [RuleTrack]
        let now: Date
        let config: PreferenceProfileConfig
        /// 已规范化的泛化流派。
        let ignoredGenres: Set<String>
        var names = PreferenceNames()
        /// 每首资料库曲目的键（下标同 `library`）。
        var trackKeys: [PreferenceTrackKeys] = []
        var byISRC: [String: [Int]] = [:]
        var byCatalog: [String: [Int]] = [:]
        var byLibraryId: [String: [Int]] = [:]

        var artists: [String: SourceWeights] = [:]
        var albums: [String: SourceWeights] = [:]
        var tracks: [String: SourceWeights] = [:]
        var genres: [String: Double] = [:]
        var skipped: [String: Double] = [:]
        var recentlyPlayed: [String: Date] = [:]
        var counts: [PreferenceSource: Int] = [:]
        var artistNames: [String: String] = [:]
        var genreNames: [String: String] = [:]
        var albumNames: [String: String] = [:]
        var searchQueryByArtist: [String: Dated] = [:]
        var searchQueryByTrack: [String: Dated] = [:]
        var recognitionByArtist: [String: Dated] = [:]
        var recognitionByTrack: [String: Dated] = [:]
        var recentQueries: [String: Dated] = [:]
        var recentRecognizedArtists: [String: Dated] = [:]

        init(library: [RuleTrack], now: Date, config: PreferenceProfileConfig) {
            self.library = library
            self.now = now
            self.config = config
            var names = PreferenceNames()
            var ignored = Set<String>()
            for name in config.ignoredGenreNames {
                if let key = names.key(name) { ignored.insert(key) }
            }
            ignoredGenres = ignored
            self.names = names

            trackKeys.reserveCapacity(library.count)
            for (index, track) in library.enumerated() {
                let keys = self.names.keys(for: track, ignoredGenres: ignored)
                trackKeys.append(keys)
                if let artist = keys.artist { registerArtistName(artist, track.artistName) }
                for raw in track.genreNames { _ = genreKey(raw) }
                if let album = keys.album, let title = track.albumTitle, albumNames[album] == nil {
                    albumNames[album] = PreferenceNames.display(title)
                }
                if let isrc = track.ref.isrc { byISRC[isrc, default: []].append(index) }
                if let id = track.ref.catalogId { byCatalog[id, default: []].append(index) }
                if let id = track.ref.libraryId { byLibraryId[id, default: []].append(index) }
            }
        }

        // MARK: 工具

        /// 0.5^(距 `now` 的天数 / 半衰期)；没有日期、晚于 `now` 或半衰期不大于 0 时为 1。
        func decay(_ date: Date?) -> Double {
            guard let date, config.halfLifeDays > 0 else { return 1 }
            let days = max(0, now.timeIntervalSince(date) / 86_400)
            return pow(0.5, days / config.halfLifeDays)
        }

        /// 与 `ref` 为同一首歌的资料库曲目中下标最小的一首。
        /// 同一首歌（match == .same）必与之共享某种 ID，必在三个桶之一；桶内下标递增。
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

        /// 曲目键与资料库下标：对上资料库时取资料库曲目的 `preferredKey`，否则取 `ref` 自身的。
        func resolve(_ ref: TrackRef) -> (key: String, index: Int?) {
            if let index = firstMatch(ref) { return (trackKeys[index].track, index) }
            return (ref.preferredKey, nil)
        }

        mutating func add(
            _ source: PreferenceSource, _ weight: Double,
            artist: String?, genres genreKeys: [String] = [], album: String? = nil, track: String? = nil
        ) {
            if let artist { artists[artist, default: SourceWeights()][source] += weight }
            for genre in genreKeys { genres[genre, default: 0] += weight }
            if let album { albums[album, default: SourceWeights()][source] += weight }
            if let track { tracks[track, default: SourceWeights()][source] += weight }
        }

        mutating func markPlayed(_ key: String, at date: Date) {
            if let existing = recentlyPlayed[key], existing >= date { return }
            recentlyPlayed[key] = date
        }

        mutating func registerArtistName(_ key: String, _ raw: String) {
            if artistNames[key] == nil { artistNames[key] = PreferenceNames.display(raw) }
        }

        /// 信号自带的艺人名 → 键（并记下展示名）；为空返回 `nil`。
        mutating func artistKey(_ raw: String?) -> String? {
            guard let raw, let key = names.key(raw) else { return nil }
            registerArtistName(key, raw)
            return key
        }

        /// 流派名 → 键（并记下展示名）；为空或是泛化流派返回 `nil`。
        mutating func genreKey(_ raw: String) -> String? {
            guard let key = names.key(raw), !ignoredGenres.contains(key) else { return nil }
            if genreNames[key] == nil { genreNames[key] = PreferenceNames.display(raw) }
            return key
        }

        /// 信号自带的专辑名 → 键（并记下展示名）；为空返回 `nil`。
        mutating func albumKey(artist: String?, title raw: String?) -> String? {
            guard let raw, let album = names.key(raw) else { return nil }
            let key = PreferenceNames.albumKey(artist: artist, album: album)
            if albumNames[key] == nil { albumNames[key] = PreferenceNames.display(raw) }
            return key
        }

        // MARK: 各类信号

        /// 资料库统计：播放次数（按上次播放时间衰减）与最近加入；同时记下上次播放时间。
        mutating func addLibraryStats() {
            let recentWindow = Double(config.recentlyAddedDays) * 86_400
            for (index, track) in library.enumerated() {
                let keys = trackKeys[index]
                if let last = track.lastPlayedDate { markPlayed(keys.track, at: last) }
                var used = false
                if let artist = keys.artist, let playCount = track.playCount, playCount > 0 {
                    let weight = config.playCountWeight * log1p(Double(playCount)) * decay(track.lastPlayedDate)
                    add(.libraryStats, weight, artist: artist)
                    used = true
                }
                if let added = track.libraryAddedDate, now.timeIntervalSince(added) <= recentWindow,
                   keys.artist != nil || keys.album != nil {
                    add(.libraryStats, config.recentlyAddedWeight * decay(added), artist: keys.artist, album: keys.album)
                    used = true
                }
                if used { counts[.libraryStats, default: 0] += 1 }
            }
        }

        mutating func addListening(_ events: [ListeningEvent]) {
            for event in events {
                let (key, index) = resolve(event.track)
                markPlayed(key, at: event.startAt)
                let keys = index.map { trackKeys[$0] }
                let weight = decay(event.startAt)
                switch event.endReason {
                case .completed:
                    add(
                        .listening, config.completedWeight * weight,
                        artist: keys?.artist, genres: keys?.genres ?? [], album: keys?.album, track: key
                    )
                case .switched, .interrupted:
                    let duration = index.flatMap { library[$0].duration }
                    let longEnough = event.observedSeconds >= config.partialListenMinimumSeconds
                        || duration.map { $0 > 0 && event.observedSeconds >= $0 * config.partialListenMinimumFraction } == true
                    guard longEnough else { continue }
                    add(
                        .listening, config.partialListenWeight * weight,
                        artist: keys?.artist, genres: keys?.genres ?? [], album: keys?.album, track: key
                    )
                case .skipped:
                    guard event.observedSeconds < config.skipMaximumSeconds else { continue }
                    skipped[key, default: 0] += config.skipTrackPenalty * weight
                    if let artist = keys?.artist {
                        artists[artist, default: SourceWeights()][.listening] -= config.skipArtistPenalty * weight
                    }
                }
                counts[.listening, default: 0] += 1
            }
        }

        mutating func addSavedTracks(_ saved: [SavedTrackSignal]) {
            for signal in saved {
                let source: PreferenceSource = signal.isFavorite ? .favorite : .playlist
                let base = signal.isFavorite ? config.favoriteWeight : config.playlistWeight
                let (key, index) = resolve(signal.track)
                let keys = index.map { trackKeys[$0] }
                var artist = keys?.artist
                if artist == nil { artist = artistKey(signal.artistName) }
                var album = keys?.album
                if album == nil { album = albumKey(artist: artist, title: signal.albumTitle) }
                add(source, base * decay(signal.addedAt), artist: artist, genres: keys?.genres ?? [], album: album, track: key)
                counts[source, default: 0] += 1
            }
        }

        mutating func addSearches(_ searches: [SearchHistoryEntry]) {
            var queryOrder: [String] = []
            var queryWeights: [String: Double] = [:]
            for entry in searches {
                let weight = decay(entry.date)
                let display = PreferenceNames.display(entry.query)
                let query = names.key(entry.query)
                var used = false
                if let query {
                    if queryWeights[query] == nil { queryOrder.append(query) }
                    queryWeights[query, default: 0] += weight
                    recentQueries.keepLatest(query, date: entry.date, value: display)
                    used = true
                }
                if let selection = entry.selection {
                    let term = query == nil ? PreferenceNames.display(selection.title) : display
                    let artistName: String? = switch selection.kind {
                    case .artist: selection.artistName ?? selection.title
                    case .song, .album: selection.artistName
                    case .playlist: nil
                    }
                    var artist: String?
                    var track: String?
                    if selection.kind == .song, let ref = selection.track {
                        let (key, index) = resolve(ref)
                        track = key
                        artist = index.flatMap { trackKeys[$0].artist }
                    }
                    if artist == nil { artist = artistKey(artistName) }
                    if artist != nil || track != nil {
                        add(.search, config.searchSelectionWeight * weight, artist: artist, track: track)
                        if let artist { searchQueryByArtist.keepLatest(artist, date: entry.date, value: term) }
                        if let track { searchQueryByTrack.keepLatest(track, date: entry.date, value: term) }
                        used = true
                    }
                }
                if used { counts[.search, default: 0] += 1 }
            }
            guard !queryOrder.isEmpty else { return }

            // 搜索词与资料库艺人、流派名互相包含：同一个搜索词只比一次，权重为各条记录衰减后之和。
            var seenArtists = Set<String>()
            var seenGenres = Set<String>()
            var artistTargets: [MatchText] = []
            var genreTargets: [MatchText] = []
            for keys in trackKeys {
                if let artist = keys.artist, seenArtists.insert(artist).inserted { artistTargets.append(MatchText(artist)) }
                for genre in keys.genres where seenGenres.insert(genre).inserted { genreTargets.append(MatchText(genre)) }
            }
            let minimumLength = max(1, config.searchQueryMinimumMatchLength)
            for query in queryOrder {
                guard let latest = recentQueries[query], let total = queryWeights[query] else { continue }
                let text = MatchText(query)
                let weight = config.searchQueryWeight * total
                for target in artistTargets where text.mutuallyContains(target, minimumLength: minimumLength) {
                    artists[target.key, default: SourceWeights()][.search] += weight
                    searchQueryByArtist.keepLatest(target.key, date: latest.date, value: latest.value)
                }
                for target in genreTargets where text.mutuallyContains(target, minimumLength: minimumLength) {
                    genres[target.key, default: 0] += weight
                }
            }
        }

        mutating func addRecognitions(_ recognitions: [RecognitionHistoryEntry]) {
            for entry in recognitions {
                var keys: PreferenceTrackKeys?
                if let ref = entry.track, let index = firstMatch(ref) { keys = trackKeys[index] }
                var artist = keys?.artist
                if artist == nil { artist = artistKey(entry.artistName) }
                var genreKeys = keys?.genres ?? []
                for raw in entry.genreNames {
                    if let genre = genreKey(raw), !genreKeys.contains(genre) { genreKeys.append(genre) }
                }
                let track = keys?.track
                guard artist != nil || !genreKeys.isEmpty || track != nil else { continue }
                add(
                    .recognition, config.recognitionWeight * decay(entry.date),
                    artist: artist, genres: genreKeys, album: keys?.album, track: track
                )
                let title = PreferenceNames.display(entry.title)
                if let artist {
                    let name = artistNames[artist] ?? PreferenceNames.display(entry.artistName)
                    recognitionByArtist.keepLatest(artist, date: entry.date, value: title)
                    recentRecognizedArtists.keepLatest(artist, date: entry.date, value: name)
                }
                if let track { recognitionByTrack.keepLatest(track, date: entry.date, value: title) }
                counts[.recognition, default: 0] += 1
            }
        }

        // MARK: 输出

        func makeProfile() -> PreferenceProfile {
            var trackAffinity = tracks.mapValues(\.total)
            for (key, penalty) in skipped { trackAffinity[key, default: 0] -= penalty }
            /// 新的在前，同一时间按键排序。
            func latest(_ entries: [String: Dated], limit: Int) -> [String] {
                entries.sorted { $0.value.date != $1.value.date ? $0.value.date > $1.value.date : $0.key < $1.key }
                    .prefix(max(0, limit))
                    .map { $0.value.value }
            }
            return PreferenceProfile(
                artistAffinity: artists.mapValues(\.total),
                genreAffinity: genres,
                albumAffinity: albums.mapValues(\.total),
                trackAffinity: trackAffinity,
                artistNames: artistNames,
                genreNames: genreNames,
                albumNames: albumNames,
                skippedTracks: skipped,
                recentlyPlayed: recentlyPlayed,
                searchTerms: latest(recentQueries, limit: config.maxSearchTerms),
                recognizedArtists: latest(recentRecognizedArtists, limit: config.maxRecognizedArtists),
                signalCounts: counts,
                artistSources: artists,
                albumSources: albums,
                trackSources: tracks,
                searchQueryByArtist: searchQueryByArtist.mapValues(\.value),
                searchQueryByTrack: searchQueryByTrack.mapValues(\.value),
                recognitionByArtist: recognitionByArtist.mapValues(\.value),
                recognitionByTrack: recognitionByTrack.mapValues(\.value)
            )
        }
    }
}

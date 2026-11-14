import Foundation

/// 资料库重复曲目检测（PRD FR-LIB-04）。
///
/// - **优先比对 ISRC**：ISRC 相同即同一录音（``DuplicateKind/sameRecording``，高置信）。
/// - **ISRC 缺失时**用标准化标题 + 艺人 + 时长作为候选规则：标题、艺人标准化后相同且时长差不超过
///   ``durationTolerance``（默认 2 秒），标注为"可能重复"（``DuplicateKind/possibleDuplicate``）。
///   双方都有 ISRC 且不同时已确定是不同录音，不再按元数据比对。
/// - **保守**：标准化只折叠空白、大小写、全半角与标点，不去掉 "Live"、"Remix"、"Acoustic" 等版本标记
///   （它们通常是不同录音）；时长未知、标题或艺人标准化后为空的曲目不参与元数据比对。
/// - 结果**只用于展示**，由用户自行判断；本类型不会、调用方也不得据此自动删除任何曲目。
///
/// 按（标题, 艺人）分桶后只在桶内按时长排序比对，整体 O(n log n)。
public struct DuplicateDetector: Sendable {
    /// 元数据候选默认允许的时长差（秒）。
    public static let defaultDurationTolerance: TimeInterval = 2

    /// 元数据候选允许的时长差（秒），含边界。
    public var durationTolerance: TimeInterval

    public init(durationTolerance: TimeInterval = DuplicateDetector.defaultDurationTolerance) {
        self.durationTolerance = durationTolerance
    }

    /// 找出重复组（每组至少 2 首）。
    ///
    /// - 同一资料库条目（`libraryId` 相同）重复传入只算一次。
    /// - 每首歌至多属于一个组；组按首个成员在输入中的位置排序，组内保持输入顺序；相同输入总得到相同结果。
    /// - 元数据候选在桶内按时长排序，相邻两首差不超过容差即连到同一组；一组内至多出现一个 ISRC
    ///   （不同 ISRC 不会经由缺 ISRC 的曲目连到一起）。
    public func groups(in tracks: [RuleTrack]) -> [DuplicateGroup] {
        var seenLibraryIds = Set<String>()
        let entries = tracks.filter { track in
            guard let libraryId = track.ref.libraryId else { return true }
            return seenLibraryIds.insert(libraryId).inserted
        }

        var sets = DisjointSets(count: entries.count)
        // 以分量的根下标索引：该分量内的 ISRC（至多一个）。
        var componentISRC = entries.map(\.ref.isrc)

        // 1. ISRC 相同 → 同一录音。
        var firstIndexByISRC: [String: Int] = [:]
        for (index, track) in entries.enumerated() {
            guard let isrc = track.ref.isrc else { continue }
            if let first = firstIndexByISRC[isrc] {
                sets.union(first, index)
            } else {
                firstIndexByISRC[isrc] = index
            }
        }

        // 2. 按标准化（标题, 艺人）分桶，桶内按时长连接候选。
        var buckets: [MetadataKey: [Candidate]] = [:]
        for (index, track) in entries.enumerated() {
            guard let duration = track.duration, duration.isFinite, duration > 0 else { continue }
            let title = DuplicateText.normalized(track.title)
            guard !title.isEmpty else { continue }
            let artist = DuplicateText.normalized(track.artistName)
            guard !artist.isEmpty else { continue }
            buckets[MetadataKey(title: title, artist: artist), default: []]
                .append(Candidate(index: index, duration: duration))
        }
        // 按桶内首个下标排序：合并顺序（从而结果）与字典遍历顺序无关。
        let orderedBuckets = buckets.values
            .filter { $0.count > 1 }
            .sorted { $0[0].index < $1[0].index }
        let tolerance = durationTolerance + 1e-9 // 吸收浮点误差
        for bucket in orderedBuckets {
            let sorted = bucket.sorted { ($0.duration, $0.index) < ($1.duration, $1.index) }
            for (previous, current) in zip(sorted, sorted.dropFirst())
            where current.duration - previous.duration <= tolerance {
                let rootA = sets.find(previous.index)
                let rootB = sets.find(current.index)
                // 已在同一组，或两边各有 ISRC（不同分量的 ISRC 必然不同 → 不同录音）：不连接。
                guard rootA != rootB, componentISRC[rootA] == nil || componentISRC[rootB] == nil else { continue }
                let isrc = componentISRC[rootA] ?? componentISRC[rootB]
                componentISRC[sets.union(rootA, rootB)] = isrc
            }
        }

        // 3. 收集分量：按首个成员的输入位置排序，组内保持输入顺序。
        var positionByRoot: [Int: Int] = [:]
        var memberIndices: [[Int]] = []
        for index in entries.indices {
            let root = sets.find(index)
            if let position = positionByRoot[root] {
                memberIndices[position].append(index)
            } else {
                positionByRoot[root] = memberIndices.count
                memberIndices.append([index])
            }
        }

        var usedIDs = Set<String>()
        return memberIndices.compactMap { indices -> DuplicateGroup? in
            guard indices.count > 1 else { return nil }
            let members = indices.map { entries[$0] }
            let kind: DuplicateKind = members.allSatisfy { $0.ref.isrc != nil } ? .sameRecording : .possibleDuplicate
            let first = members[0].ref
            let base = switch kind {
            case .sameRecording: "isrc:" + (first.isrc ?? "")
            case .possibleDuplicate: "possible:" + (first.libraryId.map { "library:" + $0 } ?? first.preferredKey)
            }
            var id = base
            var suffix = 2
            while !usedIDs.insert(id).inserted {
                id = "\(base)#\(suffix)"
                suffix += 1
            }
            return DuplicateGroup(id: id, kind: kind, tracks: members)
        }
    }
}

/// 一组疑似重复的曲目。只用于展示，不代表应删除其中任何一首。
public struct DuplicateGroup: Sendable, Hashable, Identifiable {
    /// 稳定标识：同一录音组为 `isrc:<ISRC>`，可能重复组由首个成员的 ID 派生；相同输入得到相同标识。
    public let id: String
    public let kind: DuplicateKind
    /// 组内曲目（至少 2 首），保持输入顺序。可能重复组内带 ISRC 的曲目，ISRC 都相同。
    public let tracks: [RuleTrack]

    public init(id: String, kind: DuplicateKind, tracks: [RuleTrack]) {
        self.id = id
        self.kind = kind
        self.tracks = tracks
    }
}

/// 重复判断的置信程度。
public enum DuplicateKind: String, Sendable, Hashable, Codable {
    /// ISRC 相同：同一录音（高置信）。
    case sameRecording
    /// 缺 ISRC，按标准化标题 + 艺人 + 时长匹配的候选："可能重复"，需用户自行确认。
    case possibleDuplicate
}

/// 重复检测用的文本标准化：兼容分解（NFKC，全角 → 半角、半角片假名 → 全角）、折叠大小写与全半角，
/// 删除撇号（"Don't" 与 "Dont" 相同），其余标点与符号当作分隔符，再合并空白、去首尾空白。
///
/// 保留变音符号与括号里的文字：版本标记（Live、Remix、Acoustic……）仍是标题的一部分。
enum DuplicateText {
    static func normalized(_ text: String) -> String {
        let folded = text.precomposedStringWithCompatibilityMapping
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        var scalars = String.UnicodeScalarView()
        for scalar in folded.unicodeScalars {
            if apostrophes.contains(scalar) || scalar.properties.isVariationSelector { continue }
            switch scalar.properties.generalCategory {
            case .format:
                continue
            case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
                 .initialPunctuation, .finalPunctuation, .otherPunctuation,
                 .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
                scalars.append(" ")
            default:
                scalars.append(scalar)
            }
        }
        return String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// 撇号类字符直接删除（连接单词，不当作分隔符）。
    private static let apostrophes: Set<Unicode.Scalar> = ["'", "\u{2019}", "\u{2018}", "`", "\u{02BC}"]
}

private struct MetadataKey: Hashable {
    let title: String
    let artist: String
}

private struct Candidate {
    let index: Int
    let duration: TimeInterval
}

/// 并查集（路径压缩 + 按大小合并）。
private struct DisjointSets {
    private var parent: [Int]
    private var size: [Int]

    init(count: Int) {
        parent = Array(0..<count)
        size = Array(repeating: 1, count: count)
    }

    mutating func find(_ element: Int) -> Int {
        var root = element
        while parent[root] != root { root = parent[root] }
        var node = element
        while parent[node] != root {
            let next = parent[node]
            parent[node] = root
            node = next
        }
        return root
    }

    /// 合并两个元素所在的集合，返回合并后的根。
    @discardableResult
    mutating func union(_ a: Int, _ b: Int) -> Int {
        var rootA = find(a)
        var rootB = find(b)
        guard rootA != rootB else { return rootA }
        if size[rootA] < size[rootB] { swap(&rootA, &rootB) }
        parent[rootB] = rootA
        size[rootA] += size[rootB]
        return rootA
    }
}

import Foundation

/// 把收听记录对应到资料库曲目：按 ``TrackRef/match(_:)``（ISRC → catalogId → libraryId）确认，
/// 先用三种 ID 的索引取候选再确认，整体为线性复杂度。一条记录对应到多首资料库曲目时（资料库里有重复），
/// 取下标最小的一首。同一个 `TrackRef` 只查一次。
///
/// ``LocalRecommender`` 与 ``WeatherHabitBuilder`` 共用，保证两处对应结果一致。
struct LibraryRefIndex {
    private let library: [RuleTrack]
    private let byISRC: [String: [Int]]
    private let byCatalog: [String: [Int]]
    private let byLibraryId: [String: [Int]]
    private var cache: [TrackRef: Int?] = [:]

    init(_ library: [RuleTrack]) {
        var byISRC: [String: [Int]] = [:]
        var byCatalog: [String: [Int]] = [:]
        var byLibraryId: [String: [Int]] = [:]
        for (index, track) in library.enumerated() {
            if let isrc = track.ref.isrc { byISRC[isrc, default: []].append(index) }
            if let id = track.ref.catalogId { byCatalog[id, default: []].append(index) }
            if let id = track.ref.libraryId { byLibraryId[id, default: []].append(index) }
        }
        self.library = library
        self.byISRC = byISRC
        self.byCatalog = byCatalog
        self.byLibraryId = byLibraryId
    }

    /// `ref` 对应的资料库曲目下标；对应不到时为 `nil`。
    mutating func index(of ref: TrackRef) -> Int? {
        if let cached = cache[ref] { return cached }
        let found = firstMatch(ref)
        cache[ref] = .some(found)
        return found
    }

    // 与 `ref` 为同一首歌（match == .same）的曲目必与之共享某种 ID，必在三个桶之一；
    // 桶内下标递增，各桶第一个确认的即该桶最小，再取三桶最小。
    private func firstMatch(_ ref: TrackRef) -> Int? {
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
}

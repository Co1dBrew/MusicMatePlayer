import Foundation
import Testing
@testable import MusicMateCore

// MARK: - 夹具

/// 固定种子的伪随机数（SplitMix64），随机生成的状态组合可复现。
struct SyncTestRNG: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int {
        Int.random(in: range, using: &self)
    }

    mutating func pick<T>(_ items: [T]) -> T {
        items[int(0...(items.count - 1))]
    }

    /// `percent`% 的概率为真。
    mutating func chance(_ percent: Int) -> Bool {
        int(0...99) < percent
    }
}

/// 同步测试共用的数据。
enum SyncFixture {
    static let origins = ["A", "B", "C"]
    static let start = Date(timeIntervalSince1970: 1_763_000_000)

    static func date(_ seconds: Double) -> Date {
        start.addingTimeInterval(seconds)
    }

    static func uuid(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012ld", n))!
    }

    /// 第 n 首歌在某台设备上的引用：曲库 ID 各设备相同，资料库 ID 带设备前缀（各设备不同）。
    static func ref(_ n: Int, device: String = "A") -> TrackRef {
        TrackRef(libraryId: "i.\(device)\(n)", catalogId: "\(1000 + n)")!
    }

    static func payload(_ n: Int, device: String = "A") -> SyncTrackPayload {
        SyncTrackPayload(trackID: "i.\(device)\(n)", ref: ref(n, device: device), title: "s\(n)", artistName: "艺人\(n % 3)")
    }

    /// 第 n 首歌作为条目 `entry`（UUID 编号）在第 `seconds` 秒加入。
    static func seed(_ n: Int, entry: Int, at seconds: Double, device: String = "A") -> SyncPlaylistEntrySeed {
        SyncPlaylistEntrySeed(id: uuid(entry), payload: payload(n, device: device), addedAt: date(seconds))
    }

    static func event(_ n: Int, at seconds: Double, observed: TimeInterval = 30) -> ListeningEvent {
        ListeningEvent(track: ref(n), startAt: date(seconds), observedSeconds: observed, endReason: .completed)
    }

    /// 两台设备共同的起点：s4、s3、s2、s1（第 4…1 秒加入，新的在前），条目编号 104…101。
    static func basePlaylist() -> SyncPlaylistState {
        SyncPlaylistState.fromLocal(
            id: uuid(1),
            name: "通勤",
            createdAt: date(0),
            entries: (1...4).reversed().map { seed($0, entry: 100 + $0, at: Double($0)) },
            origin: "A"
        )
    }

    /// 显示顺序的歌名。
    static func titles(_ state: SyncPlaylistState) -> [String] {
        state.liveEntries.map(\.payload.title)
    }
}

// MARK: - 交换律、结合律、幂等

/// 各同步类型的合并与顺序无关：随机生成状态组合（固定种子），检查三条定律。
struct SyncLatticeTests {
    private static let rounds = 300

    /// 每个种子生成三份状态，检查交换律、结合律、幂等，返回不满足的项（空为全部通过）。
    private func violations<T: Equatable>(
        _ make: (inout SyncTestRNG) -> T,
        merge: (T, T) -> T
    ) -> [String] {
        var failures: [String] = []
        for seed in 0..<Self.rounds {
            var rng = SyncTestRNG(seed: UInt64(seed))
            let a = make(&rng)
            let b = make(&rng)
            let c = make(&rng)
            if merge(a, b) != merge(b, a) { failures.append("交换律 seed=\(seed)") }
            if merge(merge(a, b), c) != merge(a, merge(b, c)) { failures.append("结合律 seed=\(seed)") }
            if merge(a, a) != a { failures.append("幂等 seed=\(seed)") }
        }
        return failures
    }

    /// 时间只取几个整秒，制造大量“时间相同”，覆盖按 origin、编码字节裁决的分支。
    private static func randomDate(_ rng: inout SyncTestRNG) -> Date {
        SyncFixture.date(Double(rng.int(0...4)))
    }

    private static func randomRegister(_ rng: inout SyncTestRNG) -> LWWRegister<Int> {
        let value = rng.int(0...2)
        let date = randomDate(&rng)
        return LWWRegister(value, modifiedAt: date, origin: rng.pick(SyncFixture.origins))
    }

    private static func randomSettings(_ rng: inout SyncTestRNG) -> SyncSettingsState {
        let values: [SyncValue] = [.bool(true), .bool(false), .int(3), .double(1.5), .string("暮色"), .data(Data([1, 2]))]
        let keys = ["theme", "weatherBackground", "pushFrequency", "iconFollowsTheme"]
        var state = SyncSettingsState()
        for _ in 0..<rng.int(0...5) {
            let value = rng.pick(values)
            let key = rng.pick(keys)
            let date = randomDate(&rng)
            state.set(value, for: key, at: date, origin: rng.pick(SyncFixture.origins))
        }
        return state
    }

    private static func randomWholeValue(_ rng: inout SyncTestRNG) -> SyncWholeValue<[String]> {
        var value = SyncWholeValue(["规则"], modifiedAt: SyncFixture.date(0), origin: "A")
        for _ in 0..<rng.int(0...4) {
            let date = randomDate(&rng)
            let origin = rng.pick(SyncFixture.origins)
            if rng.chance(30) {
                value.delete(at: date, origin: origin)
            } else {
                value.set([rng.pick(["甲", "乙", "丙"])], at: date, origin: origin)
            }
        }
        return value
    }

    /// 从共同起点出发，在一台随机设备上做几步随机修改：加歌（曲目池很小，常有两边加同一首）、
    /// 删条目、改名、移动、改内容，偶尔删除歌单。
    private static func randomPlaylist(_ rng: inout SyncTestRNG) -> SyncPlaylistState {
        var state = SyncFixture.basePlaylist()
        let origin = rng.pick(SyncFixture.origins)
        for _ in 0..<rng.int(0...8) {
            let date = SyncFixture.date(Double(rng.int(10...14)))
            let ids = state.entries.keys.sorted { $0.uuidString < $1.uuidString }
            switch rng.int(0...9) {
            case 0...3:
                let seed = SyncPlaylistEntrySeed(
                    id: SyncFixture.uuid(1_000 + rng.int(0...999_999)),
                    payload: SyncFixture.payload(rng.int(0...5), device: origin),
                    addedAt: date
                )
                state.addEntry(seed, origin: origin)
            case 4...5:
                if !ids.isEmpty { state.removeEntry(id: rng.pick(ids), at: date, origin: origin) }
            case 6:
                state.rename(to: rng.pick(["甲", "乙", "丙"]), at: date, origin: origin)
            case 7:
                if !ids.isEmpty { state.moveEntry(id: rng.pick(ids), to: Double(rng.int(-2...2)), at: date, origin: origin) }
            case 8:
                if !ids.isEmpty {
                    state.updateEntry(id: rng.pick(ids), payload: SyncFixture.payload(rng.int(0...5)), at: date, origin: origin)
                }
            default:
                if rng.chance(30) { state.delete(at: date, origin: origin) }
            }
        }
        return state
    }

    /// 收听记录池：8 条不同的记录，外加其中 3 条的另一个版本（同 ID、字段不同）。
    private static let listeningPool: [ListeningEvent] = {
        let events = (0..<8).map { SyncFixture.event($0 % 3, at: Double($0) + 0.25) }
        return events + events.prefix(3).map { event in
            var variant = event
            variant.observedSeconds = 99
            return variant
        }
    }()

    private static func randomListeningSet(_ rng: inout SyncTestRNG) -> SyncAppendOnlySet<ListeningEvent> {
        var set = SyncAppendOnlySet<ListeningEvent>()
        for _ in 0..<rng.int(0...6) {
            set.insert(rng.pick(listeningPool))
        }
        if rng.chance(30) {
            set.clear(before: SyncFixture.date(Double(rng.int(0...8))))
        }
        return set
    }

    private static func randomSearchSet(_ rng: inout SyncTestRNG) -> SyncAppendOnlySet<SearchHistoryEntry> {
        var set = SyncAppendOnlySet<SearchHistoryEntry>()
        for _ in 0..<rng.int(0...5) {
            let query = rng.pick(["Jay", "jay", "JAY", "Adele"])
            let seconds = Double(rng.int(0...3)) + (rng.chance(50) ? 0.5 : 0)
            let selection = rng.chance(40)
                ? SearchHistoryEntry.Selection(kind: .song, title: rng.pick(["晴天", "稻香"]))
                : nil
            set.insert(SearchHistoryEntry(query: query, date: SyncFixture.date(seconds), selection: selection))
        }
        if rng.chance(25) {
            set.clear(before: SyncFixture.date(Double(rng.int(0...3))))
        }
        return set
    }

    private static func randomRecognitionSet(_ rng: inout SyncTestRNG) -> SyncAppendOnlySet<RecognitionHistoryEntry> {
        var set = SyncAppendOnlySet<RecognitionHistoryEntry>()
        for _ in 0..<rng.int(0...5) {
            let n = rng.int(0...4)
            // 同一条识曲记录读回前后（带不带毫秒）是同一个 ID 的两个版本。
            let seconds = Double(n * 10) + (rng.chance(50) ? 0.75 : 0)
            set.insert(RecognitionHistoryEntry(title: "s\(n)", artistName: "艺人", date: SyncFixture.date(seconds)))
        }
        if rng.chance(25) {
            set.clear(before: SyncFixture.date(Double(rng.int(0...40))))
        }
        return set
    }

    @Test("LWW 寄存器：交换律、结合律、幂等")
    func registerLaws() {
        let failures = violations(Self.randomRegister) { $0.merged(with: $1) }
        #expect(failures.isEmpty, "\(failures.prefix(5))")
    }

    @Test("按字段 LWW 的设置：交换律、结合律、幂等")
    func settingsLaws() {
        let failures = violations(Self.randomSettings) { $0.merged(with: $1) }
        #expect(failures.isEmpty, "\(failures.prefix(5))")
    }

    @Test("整条 LWW（含删除）：交换律、结合律、幂等")
    func wholeValueLaws() {
        let failures = violations(Self.randomWholeValue) { $0.merged(with: $1) }
        #expect(failures.isEmpty, "\(failures.prefix(5))")
    }

    @Test("歌单（条目、墓碑、改名、排序、删除歌单）：交换律、结合律、幂等，显示结果也一致")
    func playlistLaws() {
        let failures = violations(Self.randomPlaylist) { $0.merged(with: $1) }
        #expect(failures.isEmpty, "\(failures.prefix(5))")

        var rng = SyncTestRNG(seed: 42)
        for _ in 0..<50 {
            let a = Self.randomPlaylist(&rng)
            let b = Self.randomPlaylist(&rng)
            #expect(a.merged(with: b).liveEntries == b.merged(with: a).liveEntries)
        }
    }

    @Test("只追加集合（收听记录、含清除）：交换律、结合律、幂等")
    func listeningSetLaws() {
        let failures = violations(Self.randomListeningSet) { $0.merged(with: $1) }
        #expect(failures.isEmpty, "\(failures.prefix(5))")
    }

    @Test("只追加集合（搜索记录，按搜索词取较新）：交换律、结合律、幂等")
    func searchSetLaws() {
        let failures = violations(Self.randomSearchSet) { $0.merged(with: $1) }
        #expect(failures.isEmpty, "\(failures.prefix(5))")
    }

    @Test("只追加集合（识曲记录）：交换律、结合律、幂等")
    func recognitionSetLaws() {
        let failures = violations(Self.randomRecognitionSet) { $0.merged(with: $1) }
        #expect(failures.isEmpty, "\(failures.prefix(5))")
    }
}

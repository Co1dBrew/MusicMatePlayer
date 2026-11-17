import Foundation
import Testing
@testable import MusicMateCore

/// 夹具：资料库歌 n 带 libraryId `i.n`、曲库歌 n 带 catalogId `cn`，都带由编号生成的 ISRC（编号互不相同即不同的歌）。
private enum VarietyFixture {
    static func isrc(_ n: Int) -> String { "USMM3" + String(format: "%07d", n) }

    static func library(_ n: Int, artist: String, score: Double) -> PersonalStreamCandidate {
        candidate(TrackRef(libraryId: "i.\(n)", isrc: isrc(n))!, artist: artist, score: score, source: .library)
    }

    static func catalog(_ n: Int, artist: String, score: Double) -> PersonalStreamCandidate {
        candidate(TrackRef(catalogId: "c\(n)", isrc: isrc(n))!, artist: artist, score: score, source: .catalog)
    }

    private static func candidate(
        _ ref: TrackRef, artist: String, score: Double, source: PersonalStreamCandidate.Source
    ) -> PersonalStreamCandidate {
        PersonalStreamCandidate(
            track: RuleTrack(ref: ref, title: "Song", artistName: artist), baseScore: score, reason: "测试", source: source
        )
    }

    /// 资料库 200 首：分数 4/√n − 0.1（3.9 … 0.18，头几首远高于其余：1.3 的 softmax 几乎总选第 1 首），40 位艺人各 5 首。
    static let libraryPool: [PersonalStreamCandidate] = (1...200).map { n in
        library(n, artist: "L\(n % 40)", score: 4 / Double(n).squareRoot() - 0.1)
    }

    /// 曲库 80 首：分数 0.59 … −0.2（普遍低于资料库），每 4 首有 1 首与资料库歌同艺人。
    static let catalogPool: [PersonalStreamCandidate] = (1...80).map { k in
        catalog(1000 + k, artist: k % 4 == 0 ? "L\(k % 40)" : "C\(k % 16)", score: 0.6 - Double(k) / 100)
    }

    static let profile = PreferenceProfile(
        artistAffinity: [:], genreAffinity: [:], albumAffinity: [:], trackAffinity: [:],
        artistNames: [:], genreNames: [:], albumNames: [:],
        skippedTracks: [:], recentlyPlayed: [:], searchTerms: [], recognizedArtists: [],
        signalCounts: [.listening: 1], artistSources: [:], albumSources: [:], trackSources: [:],
        searchQueryByArtist: [:], searchQueryByTrack: [:], recognitionByArtist: [:], recognitionByTrack: [:]
    )

    /// 连续 `count` 次会话：每次带着上一次并入后的记忆新建会话、加入全部候选，按 `lengths` 轮流选几首，再把结果并入记忆。
    static func simulate(
        sessions count: Int, candidates: [PersonalStreamCandidate], lengths: [Int], seed: UInt64,
        config: PersonalStreamConfig = PersonalStreamConfig()
    ) -> [[PersonalStreamCandidate]] {
        var memory = PersonalStreamMemory()
        var sessions: [[PersonalStreamCandidate]] = []
        for index in 0..<count {
            var session = PersonalStreamSession(profile: profile, config: config, memory: memory)
            session.addCandidates(candidates)
            var generator = SeededRandomNumberGenerator(seed: seed &+ UInt64(index))
            var picks: [PersonalStreamCandidate] = []
            for _ in 0..<lengths[index % lengths.count] {
                guard let next = session.next(using: &generator) else { break }
                picks.append(next)
            }
            #expect(session.firstTrack == picks.first?.track.ref)
            #expect(session.history == picks.map(\.track.ref))
            memory = session.updatedMemory
            sessions.append(picks)
        }
        return sessions
    }
}

struct PersonalStreamVarietyTests {
    /// PRD FR-REC-05 第 1、2、3、6、9 条：固定种子连续 20 次会话。
    @Test func consecutiveSessionsStartDifferentlyAndStayInPreferenceFront() throws {
        let library = VarietyFixture.libraryPool
        // 每次听的首数不同，含“听 3 首就停”（E2E-19）。
        let sessions = VarietyFixture.simulate(
            sessions: 20, candidates: library + VarietyFixture.catalogPool, lengths: [12, 3, 25, 10, 15], seed: 2026
        )

        // 偏好前段：资料库按分数的前 max(30, ⌈20% × 200⌉) = 40 名。
        let frontSize = max(30, Int((0.2 * Double(library.count)).rounded(.up)))
        let front = Set(library.sorted { $0.baseScore > $1.baseScore }.prefix(frontSize).map(\.track.ref))
        var firsts: [TrackRef] = []
        var repeatsFromPrevious = 0
        for (index, picks) in sessions.enumerated() {
            try #require(picks.count >= 3)
            let first = picks[0].track.ref
            #expect(front.contains(first), "第 \(index + 1) 次的第一首不在偏好前段")
            #expect(!firsts.suffix(5).contains(first), "第 \(index + 1) 次的第一首与最近 5 次之一相同")
            #expect(picks.prefix(2).allSatisfy { $0.source == .library })
            if index > 0 {
                let previous = sessions[index - 1].prefix(10).map(\.track.ref)
                let current = picks.prefix(10).map(\.track.ref)
                let overlap = Set(previous).intersection(current).count
                #expect(overlap <= 2, "第 \(index) 与第 \(index + 1) 次的前 10 首有 \(overlap) 首相同")
                #expect(previous != current)
                repeatsFromPrevious += overlap
            }
            firsts.append(first)
        }
        // 第一首分散在前段里（不再总是分数最高的那首）。
        #expect(Set(firsts).count >= 10)
        // 上一次的歌只是降权、不是禁止：20 次里偶尔会再出现在前 10 首。
        #expect(repeatsFromPrevious > 0)
        // 曲库分数普遍偏低，但从第 3 首起按各自的排名进入前段：多数会话的前 10 首里有曲库歌。
        #expect(sessions.filter { $0.prefix(10).contains { $0.source == .catalog } }.count >= 10)
    }

    /// PRD 第 5 条：抽样与分数的绝对大小无关；分数差距很大时第一名也不会压倒其他。
    @Test func samplingIgnoresAbsoluteScoreMagnitude() {
        let candidates = VarietyFixture.libraryPool + VarietyFixture.catalogPool
        // 分数整体放大 1024 倍（2 的幂，浮点运算精确）：同样的种子选出完全相同的序列。
        let magnified = candidates.map { candidate in
            var copy = candidate
            copy.baseScore *= 1024
            return copy
        }
        let original = VarietyFixture.simulate(sessions: 4, candidates: candidates, lengths: [15], seed: 77)
        let scaled = VarietyFixture.simulate(sessions: 4, candidates: magnified, lengths: [15], seed: 77)
        #expect(original.map { $0.map(\.track.ref) } == scaled.map { $0.map(\.track.ref) })

        // 没有记忆时，分数远高于其余的第 1 首只是前段里权重最高的一首（约 12%），前段里的歌都有机会当第一首。
        let top = VarietyFixture.libraryPool[0].track.ref
        var topFirst = 0
        var distinctFirsts: Set<TrackRef> = []
        for seed: UInt64 in 0..<200 {
            var session = PersonalStreamSession(profile: VarietyFixture.profile)
            session.addCandidates(candidates)
            var generator = SeededRandomNumberGenerator(seed: seed)
            guard let first = session.next(using: &generator)?.track.ref else { continue }
            if first == top { topFirst += 1 }
            distinctFirsts.insert(first)
        }
        #expect(topFirst < 60)
        #expect(distinctFirsts.count >= 25)
    }

    /// PRD 第 1、8 条：候选不少于 10 首时第一首避开最近 5 次的第一首；更少时允许重复，不出错。
    @Test func firstTrackAvoidsRecentFirstsOnlyWithTenOrMoreCandidates() {
        var greedy = PersonalStreamConfig()
        greedy.temperature = 0  // 总选排名最前的：第一首只受记忆影响
        func firsts(poolSize: Int) -> [Int] {
            let candidates = (1...poolSize).map { VarietyFixture.library($0, artist: "A\($0)", score: Double(100 - $0)) }
            let sessions = VarietyFixture.simulate(sessions: 8, candidates: candidates, lengths: [3], seed: 1, config: greedy)
            return sessions.map { picks in (candidates.firstIndex { $0.track.ref == picks.first?.track.ref } ?? -1) + 1 }
        }
        // 10 首：依次避开最近 5 次的第一首；第 7 次时第 1 次已被挤出记忆，排名第一的又能当第一首。
        #expect(firsts(poolSize: 10) == [1, 2, 3, 4, 5, 6, 1, 2])
        // 9 首：允许重复。
        #expect(firsts(poolSize: 9) == Array(repeating: 1, count: 8))

        // 只有 4 首（同一艺人）：每次都能取完，记忆里全是上一次的歌也照选。
        let tiny = (1...4).map { VarietyFixture.library($0, artist: "A", score: 1) }
        let drained = VarietyFixture.simulate(sessions: 6, candidates: tiny, lengths: [10], seed: 5)
        #expect(drained.allSatisfy { $0.count == 4 })
    }

    /// PRD 第 6 条：前两首只挑资料库候选（曲库分数再高也一样），第 3 首起曲库进入抽样；没有资料库候选时照选曲库。
    @Test func catalogJoinsFromThirdPick() {
        let library = (1...5).map { VarietyFixture.library($0, artist: "L\($0)", score: 0.1) }
        let catalog = (1...40).map { VarietyFixture.catalog(100 + $0, artist: "C\($0)", score: 50) }
        var catalogThird = 0
        for seed: UInt64 in 0..<30 {
            var session = PersonalStreamSession(profile: VarietyFixture.profile)
            session.addCandidates(catalog + library)
            var generator = SeededRandomNumberGenerator(seed: seed)
            let picks = (0..<3).compactMap { _ in session.next(using: &generator) }
            #expect(picks.count == 3)
            #expect(picks.prefix(2).allSatisfy { $0.source == .library })
            if picks.last?.source == .catalog { catalogThird += 1 }
        }
        #expect(catalogThird > 15)

        var catalogOnly = PersonalStreamSession(profile: VarietyFixture.profile)
        catalogOnly.addCandidates(catalog)
        var generator = SeededRandomNumberGenerator(seed: 3)
        #expect(catalogOnly.next(using: &generator)?.source == .catalog)
    }

    /// PRD 第 4 条：记忆的上限（5 次第一首、3 次会话、合计 200 首）与 Codable 往返。
    @Test func memoryKeepsRecentSessionsWithinLimitsAndRoundTrips() throws {
        func refs(_ range: ClosedRange<Int>) -> [TrackRef] {
            range.map { VarietyFixture.library($0, artist: "A", score: 1).track.ref }
        }
        var memory = PersonalStreamMemory()
        #expect(memory.isEmpty)
        // 6 次会话各交出 90 首：第一首留最近 5 次；交出的歌留最近 3 次、合计 200 首（最旧的一组只留开头 20 首）。
        for session in 1...6 { memory = memory.recording(refs(session * 1000 + 1...session * 1000 + 90)) }
        #expect(memory.recentFirstTracks == [6, 5, 4, 3, 2].flatMap { refs($0 * 1000 + 1...$0 * 1000 + 1) })
        #expect(memory.recentSessions == [refs(6001...6090), refs(5001...5090), refs(4001...4020)])
        // 一首也没交出的会话不改变记忆。
        #expect(memory.recording([]) == memory)
        // 一次交出 250 首：只留开头 200 首，更早的会话全被挤掉；第一首照常记下、挤掉最旧的一首。
        let long = memory.recording(refs(9001...9250))
        #expect(long.recentSessions == [refs(9001...9200)])
        #expect(long.recentFirstTracks == refs(9001...9001) + memory.recentFirstTracks.prefix(4))

        for value in [PersonalStreamMemory(), memory, long] {
            let data = try JSONEncoder().encode(value)
            #expect(try JSONDecoder().decode(PersonalStreamMemory.self, from: data) == value)
        }

        // 会话取回的记忆 = 建会话时的记忆并入本次交出的歌；还没交出时不变。
        var session = PersonalStreamSession(profile: VarietyFixture.profile, memory: memory)
        #expect(session.updatedMemory == memory)
        #expect(session.firstTrack == nil)
        session.addCandidates(VarietyFixture.libraryPool)
        var generator = SeededRandomNumberGenerator(seed: 8)
        _ = session.next(using: &generator)
        _ = session.next(using: &generator)
        #expect(session.updatedMemory == memory.recording(session.history))
        #expect(session.updatedMemory.recentFirstTracks.first == session.firstTrack)
    }
}

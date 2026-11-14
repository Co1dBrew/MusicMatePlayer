import Foundation
import Testing
@testable import MusicMateCore

struct DuplicateDetectorTests {
    private let detector = DuplicateDetector()

    private func track(
        _ libraryId: String,
        _ title: String,
        _ artist: String,
        duration: TimeInterval?,
        isrc: String? = nil
    ) -> RuleTrack {
        RuleTrack(ref: TrackRef(libraryId: libraryId, isrc: isrc)!, title: title, artistName: artist, duration: duration)
    }

    // MARK: - ISRC

    @Test func sameISRCIsSameRecordingAndDifferentISRCIsNot() throws {
        let groups = detector.groups(in: [
            track("i.1", "Song", "Artist", duration: 200, isrc: "USABC2600001"),
            track("i.2", "Other Title", "Someone", duration: nil, isrc: "us-abc-26-00001"),
            // 元数据与 i.1 完全相同，但 ISRC 不同：已确定是不同录音
            track("i.3", "Song", "Artist", duration: 200, isrc: "USABC2600002"),
        ])
        #expect(groups.count == 1)
        let group = try #require(groups.first)
        #expect(group.kind == .sameRecording)
        #expect(group.id == "isrc:USABC2600001")
        #expect(group.tracks.map(\.ref.libraryId) == ["i.1", "i.2"])
    }

    // MARK: - 元数据候选

    @Test func missingISRCMatchesTitleArtistAndDurationAsPossibleDuplicate() {
        let groups = detector.groups(in: [
            track("i.1", "Hello World", "The Band", duration: 200),
            track("i.2", "  hello   world ", "the band", duration: 201.5),
        ])
        #expect(groups.map(\.kind) == [.possibleDuplicate])
        #expect(groups.first?.tracks.map(\.ref.libraryId) == ["i.1", "i.2"])
    }

    @Test func durationToleranceIsTwoSecondsInclusive() {
        #expect(detector.groups(in: [
            track("i.1", "Song", "A", duration: 180), track("i.2", "Song", "A", duration: 182),
        ]).count == 1)
        #expect(detector.groups(in: [
            track("i.1", "Song", "A", duration: 180), track("i.2", "Song", "A", duration: 183),
        ]).isEmpty)
    }

    @Test func versionMarkersAreNotStripped() {
        let groups = detector.groups(in: [
            track("i.1", "Song", "Artist", duration: 200),
            track("i.2", "Song (Live)", "Artist", duration: 200),
            track("i.3", "Song - Remix", "Artist", duration: 200),
            track("i.4", "Song [Acoustic]", "Artist", duration: 200),
        ])
        #expect(groups.isEmpty)
    }

    @Test func caseWidthAndPunctuationDifferencesStillMatch() {
        let groups = detector.groups(in: [
            track("i.1", "ＤＯＮ’Ｔ　ＳＴＯＰ！", "ＡＢＣ　Ｂａｎｄ", duration: 200),
            track("i.2", "don't stop", "abc band", duration: 200),
            track("i.3", "Dont Stop", "ABC Band", duration: 201),
        ])
        #expect(groups.count == 1)
        #expect(groups.first?.tracks.count == 3)
    }

    @Test func unknownDurationIsNeverAMetadataDuplicate() {
        #expect(detector.groups(in: [
            track("i.1", "Song", "A", duration: nil), track("i.2", "Song", "A", duration: nil),
        ]).isEmpty)
        #expect(detector.groups(in: [
            track("i.1", "Song", "A", duration: 200), track("i.2", "Song", "A", duration: nil),
        ]).isEmpty)
        #expect(detector.groups(in: [
            track("i.1", "Song", "A", duration: 0), track("i.2", "Song", "A", duration: 0),
        ]).isEmpty)
    }

    @Test func emptyNormalizedTitleOrArtistIsNotCompared() {
        #expect(detector.groups(in: [
            track("i.1", "?!", "A", duration: 200), track("i.2", "!?", "A", duration: 200),
        ]).isEmpty)
        #expect(detector.groups(in: [
            track("i.1", "Song", " ", duration: 200), track("i.2", "Song", "", duration: 200),
        ]).isEmpty)
    }

    @Test func trackWithISRCJoinsCandidatesMissingISRC() {
        let groups = detector.groups(in: [
            track("i.1", "Song", "Artist", duration: 200, isrc: "USABC2600001"),
            track("i.2", "Song", "Artist", duration: 200.5),
            track("i.3", "Song", "Artist", duration: 201, isrc: "USABC2600001"),
        ])
        #expect(groups.map(\.kind) == [.possibleDuplicate])
        #expect(groups.first?.tracks.map(\.ref.libraryId) == ["i.1", "i.2", "i.3"])
    }

    @Test func differentISRCsAreNeverChainedThroughATrackMissingISRC() {
        let groups = detector.groups(in: [
            track("i.1", "Song", "Artist", duration: 200, isrc: "USABC2600001"),
            track("i.2", "Song", "Artist", duration: 201),
            track("i.3", "Song", "Artist", duration: 202, isrc: "USABC2600002"),
        ])
        #expect(groups.count == 1)
        #expect(groups.first?.tracks.map(\.ref.libraryId) == ["i.1", "i.2"])
        for group in groups {
            #expect(Set(group.tracks.compactMap(\.ref.isrc)).count <= 1)
        }
    }

    // MARK: - 稳定性与性能

    @Test func groupingIsStableAndFollowsInputOrder() {
        let tracks = [
            track("i.1", "B Song", "Artist", duration: 100),
            track("i.2", "A Song", "Artist", duration: 300, isrc: "USABC2600009"),
            track("i.3", "Unique", "Artist", duration: 120),
            track("i.4", "b song", "artist", duration: 101),
            track("i.5", "Other", "X", duration: 50, isrc: "USABC2600009"),
            track("i.1", "B Song", "Artist", duration: 100), // 同一资料库条目重复传入
        ]
        let first = detector.groups(in: tracks)
        #expect(first.map(\.id) == ["possible:library:i.1", "isrc:USABC2600009"])
        #expect(first.map { $0.tracks.map(\.ref.libraryId) } == [["i.1", "i.4"], ["i.2", "i.5"]])
        for _ in 0..<5 {
            #expect(detector.groups(in: tracks) == first)
        }
    }

    @Test func twentyThousandTracksFinishQuickly() {
        var tracks: [RuleTrack] = []
        tracks.reserveCapacity(20_000)
        for i in 0..<10_000 {
            let digits = String(i)
            let isrc = i.isMultiple(of: 2) ? "USABC" + String(repeating: "0", count: 7 - digits.count) + digits : nil
            let duration = 120 + Double(i % 240)
            tracks.append(track("i.\(i)a", "Song \(i)", "Artist \(i % 300)", duration: duration, isrc: isrc))
            tracks.append(track("i.\(i)b", "SONG \(i)", "artist \(i % 300)", duration: duration + 1, isrc: isrc))
        }
        var groups: [DuplicateGroup] = []
        let elapsed = ContinuousClock().measure {
            groups = detector.groups(in: tracks)
        }
        #expect(groups.count == 10_000)
        #expect(groups.filter { $0.kind == .sameRecording }.count == 5_000)
        #expect(elapsed < .seconds(10))
    }

    // MARK: - 标准化

    @Test func normalizationFoldsCaseWidthPunctuationAndSpaces() {
        #expect(DuplicateText.normalized("  Ｈｅｌｌｏ,   WORLD! ") == "hello world")
        #expect(DuplicateText.normalized("Don’t Stop (Live)") == "dont stop live")
        #expect(DuplicateText.normalized("Hip-Hop") == "hip hop")
        #expect(DuplicateText.normalized("?!…") == "")
        #expect(DuplicateText.normalized("ﾊﾟﾌﾟﾘｶ") == DuplicateText.normalized("パプリカ"))
        // 保留变音符号
        #expect(DuplicateText.normalized("Café") != DuplicateText.normalized("Cafe"))
    }
}

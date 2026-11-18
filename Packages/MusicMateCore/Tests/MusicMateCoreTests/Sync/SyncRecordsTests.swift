import Foundation
import Testing
@testable import MusicMateCore

/// 设置、整条 LWW、只追加集合、派生 ID、月桶、曲目对应与编码（FR-SYNC-01、R16、E2E-29/30）。
struct SyncRecordsTests {
    private typealias F = SyncFixture

    // MARK: 设置

    @Test("设置按字段 LWW：两边改不同字段都保留，改同一字段取较新的")
    func settingsMergePerField() {
        var base = SyncSettingsState()
        base.set(.string("默认"), for: "theme", at: F.date(0), origin: "A")
        base.set(.bool(false), for: "weatherBackground", at: F.date(0), origin: "A")
        var a = base
        var b = base
        a.set(.string("暮色"), for: "theme", at: F.date(10), origin: "A")
        a.set(.int(3), for: "pushFrequency", at: F.date(11), origin: "A")
        b.set(.bool(true), for: "weatherBackground", at: F.date(5), origin: "B")
        b.set(.string("海盐"), for: "theme", at: F.date(20), origin: "B")

        let onA = a.merged(with: b)
        #expect(onA == b.merged(with: a))
        #expect(onA["theme"] == .string("海盐"))
        #expect(onA["weatherBackground"] == .bool(true))
        #expect(onA["pushFrequency"] == .int(3))
    }

    @Test("同一字段时间相同：按设备标识字典序裁决，两边结果相同")
    func settingsTieBreakByOrigin() {
        var a = SyncSettingsState()
        var b = SyncSettingsState()
        a.set(.string("暮色"), for: "theme", at: F.date(10), origin: "A")
        b.set(.string("海盐"), for: "theme", at: F.date(10), origin: "B")
        #expect(a.merged(with: b)["theme"] == .string("海盐"))
        #expect(b.merged(with: a)["theme"] == .string("海盐"))
    }

    @Test("本机修改总盖过本机已看到的值（本机时钟落后时取现有值 + 1 毫秒）；值没变不刷新时间")
    func registerLocalWriteSemantics() {
        var register = LWWRegister("远端", modifiedAt: F.date(100), origin: "B")
        register.set("本机", at: F.date(50), origin: "A")
        #expect(register.value == "本机")
        #expect(register.origin == "A")
        #expect(SyncTime.milliseconds(register.modifiedAt) == SyncTime.milliseconds(F.date(100)) + 1)

        let unchanged = register
        register.set("本机", at: F.date(500), origin: "C")
        #expect(register == unchanged)
    }

    // MARK: 整条 LWW

    @Test("整条 LWW：删除也是一次写入，较晚的写入或删除胜出")
    func wholeValueDeleteIsAWrite() {
        var a = SyncWholeValue(["规则 v1"], modifiedAt: F.date(0), origin: "A")
        var b = a
        a.delete(at: F.date(10), origin: "A")
        b.set(["规则 v2"], at: F.date(5), origin: "B")
        #expect(a.merged(with: b).isDeleted)
        #expect(b.merged(with: a).isDeleted)

        b.set(["规则 v3"], at: F.date(20), origin: "B")
        #expect(a.merged(with: b).value == ["规则 v3"])
        #expect(b.merged(with: a).value == ["规则 v3"])
    }

    // MARK: 只追加集合

    @Test("只追加集合：按 ID 求并集，同一条只留一份")
    func appendOnlyUnion() {
        let events = (0..<4).map { F.event($0, at: Double($0)) }
        let a = SyncAppendOnlySet(events[0...2])
        let b = SyncAppendOnlySet(events[1...3])
        let merged = a.merged(with: b)
        #expect(merged == b.merged(with: a))
        #expect(merged.count == 4)
        #expect(merged.newestFirst == Array(events.reversed()))
    }

    @Test("一边清除后，另一边的旧记录不会回来；清除后新记的保留")
    func appendOnlyClearedBefore() {
        var a = SyncAppendOnlySet([F.event(0, at: 0), F.event(1, at: 1)])
        var b = a
        b.insert(F.event(2, at: 2))        // B 离线时记的，早于清除
        a.clear(before: F.date(100))       // A 上“清除全部”
        a.insert(F.event(3, at: 110))      // A 清除后新记的
        b.insert(F.event(4, at: 120))      // B 在 A 清除之后记的

        let merged = a.merged(with: b)
        #expect(merged == b.merged(with: a))
        #expect(Set(merged.elements.keys) == [F.event(3, at: 110).syncID, F.event(4, at: 120).syncID])
        #expect(merged.merged(with: b) == merged)

        var stale = b
        stale.insert(F.event(5, at: 50))   // 早于清除的记录，之后再合并也进不来
        #expect(stale.merged(with: merged) == merged)
    }

    @Test("搜索记录按规范化的搜索词合并：同一个词只留一条，取较新的")
    func searchHistoryMergesByNormalizedQuery() {
        let a = SyncAppendOnlySet([SearchHistoryEntry(query: "Jay Chou", date: F.date(10))])
        let b = SyncAppendOnlySet([
            SearchHistoryEntry(query: "jay chou", date: F.date(20)),
            SearchHistoryEntry(query: "Adele", date: F.date(5)),
        ])
        let merged = a.merged(with: b)
        #expect(merged == b.merged(with: a))
        #expect(merged.newestFirst.map(\.query) == ["jay chou", "Adele"])
    }

    @Test("同一秒内的同一个词：挂了选择的那条优先（记选择时不改时间）")
    func searchSelectionWinsWithinSameSecond() {
        let selection = SearchHistoryEntry.Selection(kind: .song, title: "Hello", artistName: "Adele")
        let plain = SearchHistoryEntry(query: "Adele", date: F.date(10.7))
        let withSelection = SearchHistoryEntry(query: "Adele", date: F.date(10), selection: selection)
        let a = SyncAppendOnlySet([plain])
        let b = SyncAppendOnlySet([withSelection])
        #expect(a.merged(with: b).newestFirst == [withSelection])
        #expect(b.merged(with: a).newestFirst == [withSelection])
    }

    // MARK: 派生 ID 与月桶

    @Test("收听记录的同步 ID：开始时间（毫秒）+ 曲目首选键；本机存取、同步编码往返后不变")
    func listeningEventSyncID() throws {
        let track = TrackRef(catalogId: "1440857781", isrc: "USMM10000001")!
        let event = ListeningEvent(
            track: track,
            startAt: Date(timeIntervalSince1970: 1_763_380_000.123),
            observedSeconds: 42,
            endReason: .completed
        )
        #expect(event.syncID == "1763380000123|isrc:USMM10000001")

        // ListeningLogStore 用默认的 JSONEncoder 存取（不截断日期）。
        let reloaded = try JSONDecoder().decode(ListeningEvent.self, from: JSONEncoder().encode(event))
        #expect(reloaded.syncID == event.syncID)
        let synced = try SyncCoding.makeDecoder().decode(ListeningEvent.self, from: SyncCoding.makeEncoder().encode(event))
        #expect(synced.syncID == event.syncID)

        var later = event
        later.startAt = event.startAt.addingTimeInterval(0.001)
        #expect(later.syncID != event.syncID)
        var otherTrack = event
        otherTrack.track = TrackRef(catalogId: "1440857782")!
        #expect(otherTrack.syncID != event.syncID)
    }

    @Test("识曲记录的同步 ID：时间（整秒）+ 歌名 + 艺人；经 JSONFileStore 那样的 iso8601 存取后不变")
    func recognitionSyncIDSurvivesSecondPrecisionStore() throws {
        let entry = RecognitionHistoryEntry(title: "晴天", artistName: "周杰伦", date: Date(timeIntervalSince1970: 1_763_380_000.789))
        #expect(entry.syncID == "1763380000\u{1F}晴天\u{1F}周杰伦")

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let reloaded = try decoder.decode(RecognitionHistoryEntry.self, from: encoder.encode(entry))
        #expect(reloaded.date != entry.date)
        #expect(reloaded.syncID == entry.syncID)
    }

    @Test("搜索词规范化与 SearchHistoryStore 一致：去首尾空白、不区分大小写")
    func searchQueryKeyMatchesStoreRule() {
        let samples = ["Jay Chou", "  jay chou\n", "JAY CHOU", "Ärzte", "ärzte", "周杰伦", "周杰倫", "Adele", "adele "]
        for lhs in samples {
            for rhs in samples {
                let sameInStore = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(rhs.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
                let sameKey = SyncSearchQuery.key(for: lhs) == SyncSearchQuery.key(for: rhs)
                #expect(sameKey == sameInStore, "\(lhs) / \(rhs)")
            }
        }
        #expect(SearchHistoryEntry(query: " Jay Chou ", date: F.date(0)).syncID == SyncSearchQuery.key(for: "jay chou"))
    }

    @Test("收听日志按开始时间的 UTC 年月分桶，与 ListeningLogStore 分文件一致")
    func listeningBucketKeys() throws {
        let formatter = ISO8601DateFormatter()
        let endOfNovember = try #require(formatter.date(from: "2026-11-30T23:59:59Z"))
        let beijingMorning = try #require(formatter.date(from: "2026-12-01T07:00:00+08:00"))
        let startOfDecember = endOfNovember.addingTimeInterval(1)
        #expect(SyncListeningBucket.key(for: endOfNovember) == "listening-2026-11")
        #expect(SyncListeningBucket.key(for: startOfDecember) == "listening-2026-12")
        #expect(SyncListeningBucket.key(for: beijingMorning) == "listening-2026-11")

        let november = ListeningEvent(track: F.ref(1), startAt: endOfNovember, observedSeconds: 10, endReason: .skipped)
        let december = ListeningEvent(track: F.ref(2), startAt: startOfDecember, observedSeconds: 10, endReason: .skipped)
        #expect(november.syncBucketKey == "listening-2026-11")
        let groups = SyncListeningBucket.grouped([november, december])
        #expect(groups["listening-2026-11"] == [november])
        #expect(groups["listening-2026-12"] == [december])
    }

    // MARK: 曲目对应

    @Test("曲目对应（R16）：先按曲库 ID、再按 ISRC；都对不上为暂不可播放")
    func trackResolution() {
        let local = [
            TrackRef(libraryId: "i.B1", catalogId: "1001")!,
            TrackRef(libraryId: "i.B2", isrc: "USMM10000002")!,
            TrackRef(libraryId: "i.B3", catalogId: "1003", isrc: "USMM10000003")!,
        ]
        func resolve(_ libraryId: String? = nil, catalogId: String? = nil, isrc: String? = nil) -> SyncTrackResolution {
            SyncTrackResolver.resolve(TrackRef(libraryId: libraryId, catalogId: catalogId, isrc: isrc)!, in: local)
        }
        // 曲库 ID 相同（资料库 ID 不同）。
        #expect(resolve("i.A1", catalogId: "1001") == .matched(local[0]))
        // 没有相同的曲库 ID，ISRC 相同。
        #expect(resolve("i.A2", catalogId: "9002", isrc: "USMM10000002") == .matched(local[1]))
        // 曲库 ID 优先于 ISRC。
        #expect(resolve(catalogId: "1003", isrc: "USMM10000002") == .matched(local[2]))
        // 只有资料库 ID（各设备不同），或哪种 ID 都对不上。
        #expect(resolve("i.A1") == .unmatched)
        #expect(resolve(catalogId: "9999", isrc: "USMM10000099") == .unmatched)

        let resolver = SyncTrackResolver(local: local)
        #expect(resolver.resolve(TrackRef(catalogId: "1001")!) == .matched(local[0]))
    }

    // MARK: 编码

    @Test("同步状态 Codable 往返不变，时间保住毫秒（编码器用 iso8601 也一样）")
    func codableRoundTrips() throws {
        let isoEncoder = JSONEncoder()
        isoEncoder.dateEncodingStrategy = .iso8601
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601

        var settings = SyncSettingsState()
        settings.set(.bool(true), for: "bool", at: F.date(1.234), origin: "A")
        settings.set(.int(7), for: "int", at: F.date(2), origin: "B")
        settings.set(.double(2.0), for: "double", at: F.date(3), origin: "A")
        settings.set(.string("暮色"), for: "string", at: F.date(4), origin: "A")
        let location = try SyncValue.json(["lat": 1])
        settings.set(location, for: "data", at: F.date(5), origin: "A")
        let decodedSettings = try isoDecoder.decode(SyncSettingsState.self, from: isoEncoder.encode(settings))
        #expect(decodedSettings == settings)
        let boolField = try #require(decodedSettings.fields["bool"])
        #expect(SyncTime.milliseconds(boolField.modifiedAt) == SyncTime.milliseconds(F.date(1.234)))
        #expect(try decodedSettings["data"]?.decoded([String: Int].self) == ["lat": 1])

        var playlist = F.basePlaylist()
        playlist.addEntry(SyncPlaylistEntrySeed(id: F.uuid(9), payload: F.payload(9), addedAt: F.date(12.345)), origin: "A")
        playlist.removeEntry(id: F.uuid(101), at: F.date(13.789), origin: "B")
        playlist.rename(to: "改名", at: F.date(14.001), origin: "B")
        playlist.moveEntry(id: F.uuid(9), to: 0.5, at: F.date(15.5), origin: "C")
        let decodedPlaylist = try isoDecoder.decode(SyncPlaylistState.self, from: isoEncoder.encode(playlist))
        #expect(decodedPlaylist == playlist)
        #expect(SyncTime.milliseconds(decodedPlaylist.name.modifiedAt) == SyncTime.milliseconds(F.date(14.001)))
        #expect(F.titles(decodedPlaylist) == F.titles(playlist))

        var deletedPlaylist = playlist
        deletedPlaylist.delete(at: F.date(20.002), origin: "A")
        #expect(try isoDecoder.decode(SyncPlaylistState.self, from: isoEncoder.encode(deletedPlaylist)) == deletedPlaylist)

        var whole = SyncWholeValue(["规则"], modifiedAt: F.date(1.5), origin: "A")
        #expect(try isoDecoder.decode(SyncWholeValue<[String]>.self, from: isoEncoder.encode(whole)) == whole)
        whole.delete(at: F.date(2.5), origin: "B")
        #expect(try isoDecoder.decode(SyncWholeValue<[String]>.self, from: isoEncoder.encode(whole)) == whole)

        // 只追加集合里的元素自带日期，用 SyncCoding（不截断日期）。
        let encoder = SyncCoding.makeEncoder()
        let decoder = SyncCoding.makeDecoder()
        var listening = SyncAppendOnlySet([F.event(1, at: 1.25), F.event(2, at: 2.5)])
        listening.clear(before: F.date(2.001))
        listening.insert(F.event(3, at: 3.125))
        #expect(listening.count == 2)
        #expect(try decoder.decode(SyncAppendOnlySet<ListeningEvent>.self, from: encoder.encode(listening)) == listening)

        let selection = SearchHistoryEntry.Selection(kind: .artist, title: "Adele")
        let search = SyncAppendOnlySet([SearchHistoryEntry(query: "Adele", date: F.date(1.5), selection: selection)])
        #expect(try decoder.decode(SyncAppendOnlySet<SearchHistoryEntry>.self, from: encoder.encode(search)) == search)

        let recognition = SyncAppendOnlySet([
            RecognitionHistoryEntry(title: "晴天", artistName: "周杰伦", genreNames: ["流行"], date: F.date(3.75)),
        ])
        #expect(try decoder.decode(SyncAppendOnlySet<RecognitionHistoryEntry>.self, from: encoder.encode(recognition)) == recognition)
    }

    @Test("解码容错：认不出的设置值类型只跳过这一项")
    func decodingSkipsUnknownSettingValues() throws {
        let json = #"""
        {"fields":{"ok":{"value":{"bool":true},"modifiedAt":1763000000000,"origin":"A"},
        "future":{"value":{"color":"red"},"modifiedAt":1763000000000,"origin":"A"}}}
        """#
        let decoded = try JSONDecoder().decode(SyncSettingsState.self, from: Data(json.utf8))
        #expect(decoded["ok"] == .bool(true))
        #expect(decoded["future"] == nil)
        #expect(decoded.fields.count == 1)
    }
}

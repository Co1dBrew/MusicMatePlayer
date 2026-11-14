import Foundation
import Testing
@testable import MusicMateCore

struct SmartRuleStoreTests {
    private typealias F = RulesFixture

    private func fileNames(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)).sorted()
    }

    private func writeRaw(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @Test func smartRuleRoundTripsThroughStore() throws {
        let directory = F.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SmartRuleStore(fileStore: JSONFileStore(directory: directory))
        let rule = SmartRule(
            title: "久未听的常听歌",
            predicates: [
                .notPlayedWithinLastDays(90), .playCount(.greaterThan, 5), .addedBefore(F.daysAgo(30)),
                .addedAfter(F.daysAgo(400)), .artist(.contains, "Ｂ"), .genre(.notEquals, "Jazz"),
            ],
            createdAt: F.now,
            lastEvaluatedAt: F.daysAgo(1)
        )
        try store.add(rule)
        #expect(store.all() == [rule])
        #expect(store.rule(id: rule.id) == rule)
        #expect(SmartRuleStore(fileStore: JSONFileStore(directory: directory)).all() == [rule])
    }

    /// 版本兼容：旧数据缺 schemaVersion 时按 1；不认识的条件原样保留，改名保存后仍在。
    @Test func oldAndNewerDataStayReadable() throws {
        let directory = F.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "smartRules.json")
        try writeRaw(#"""
        {"version":1,"items":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","title":"旧规则",
        "createdAt":"2027-01-15T08:00:00Z","futureField":42,
        "predicates":[{"kind":"genre","op":"equals","text":"Pop"},{"kind":"mood","op":"is","text":"calm"}]}]}
        """#, to: url)
        let store = SmartRuleStore(fileStore: JSONFileStore(directory: directory))
        let rules = store.all()
        try #require(rules.count == 1)
        #expect(rules[0].schemaVersion == 1)
        #expect(rules[0].createdAt == F.now)
        #expect(rules[0].lastEvaluatedAt == nil)
        #expect(rules[0].predicates.first == .genre(.equals, "Pop"))
        #expect(rules[0].predicates.last?.field == .unsupported)
        #expect(rules[0].warnings.contains(.unsupportedPredicate(index: 1)))

        var edited = rules[0]
        edited.title = "改名"
        try store.update(edited)
        #expect(store.all() == [edited])
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains(#"{"kind":"mood","op":"is","text":"calm"}"#))
    }

    @Test func crudKeepsCreatedAtOrder() throws {
        let directory = F.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SmartRuleStore(fileStore: JSONFileStore(directory: directory))
        #expect(store.all().isEmpty)
        let a = SmartRule(title: "A", predicates: [.genre(.equals, "Pop")], createdAt: F.daysAgo(1))
        let b = SmartRule(title: "B", predicates: [.genre(.equals, "Rock")], createdAt: F.daysAgo(3))
        let c = SmartRule(title: "C", predicates: [.playCount(.greaterThan, 1)], createdAt: F.daysAgo(2))
        for rule in [a, b, c] {
            try store.add(rule)
        }
        #expect(store.all().map(\.title) == ["B", "C", "A"])
        #expect(throws: RuleStoreError.duplicateID) { try store.add(a) }

        var renamed = a
        renamed.title = "A2"
        renamed.lastEvaluatedAt = F.now
        try store.update(renamed)
        #expect(store.rule(id: a.id) == renamed)

        #expect(try store.delete(id: c.id))
        #expect(try !store.delete(id: c.id))
        #expect(throws: RuleStoreError.notFound) { try store.update(c) }
        #expect(store.all().map(\.title) == ["B", "A2"])
        #expect(SmartRuleStore(fileStore: JSONFileStore(directory: directory)).all().map(\.id) == [b.id, a.id])
    }

    @Test func corruptFileFallsBackToEmptyAndIsQuarantined() throws {
        let directory = F.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeRaw("{not json", to: directory.appending(path: "smartRules.json"))
        let store = SmartRuleStore(fileStore: JSONFileStore(directory: directory))
        #expect(store.all().isEmpty)
        let names = try fileNames(in: directory)
        #expect(names.count == 1)
        #expect(names.allSatisfy { $0.hasPrefix("smartRules.corrupt-") })

        try store.add(SmartRule(title: "新", predicates: [.genre(.equals, "Pop")], createdAt: F.now))
        #expect(store.all().map(\.title) == ["新"])
        #expect(try fileNames(in: directory).count == 2)
    }

    /// 写入失败或权限受限时不损坏本地规则：文件存在却读不了时拒绝写入。
    @Test(.enabled(if: geteuid() != 0, "root 不受文件权限限制"))
    func unreadableFileIsNeverOverwritten() throws {
        let directory = F.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SmartRuleStore(fileStore: JSONFileStore(directory: directory))
        try store.add(SmartRule(title: "原有", predicates: [.genre(.equals, "Pop")], createdAt: F.now))
        let path = directory.appending(path: "smartRules.json").path(percentEncoded: false)
        let before = try Data(contentsOf: URL(filePath: path))

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path) }
        #expect(throws: RuleStoreError.unreadable) {
            try store.add(SmartRule(title: "新", predicates: [.genre(.equals, "Rock")], createdAt: F.now))
        }
        #expect(throws: RuleStoreError.unreadable) { try store.delete(id: UUID()) }

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        #expect(try Data(contentsOf: URL(filePath: path)) == before)
        #expect(store.all().map(\.title) == ["原有"])
    }

    @Test func syncRecordStoreUpsertsPerRuleAndDestination() throws {
        let directory = F.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PlaylistSyncRecordStore(fileStore: JSONFileStore(directory: directory))
        let ruleA = UUID()
        let ruleB = UUID()
        let first = PlaylistSyncRecord(
            ruleID: ruleA, destinationPlaylistID: "p.1", syncMode: .replace, snapshotHash: "h1",
            lastSyncAt: F.daysAgo(2), syncedTrackKeys: [F.ref(1), F.ref(2, catalog: "200", isrc: "USAB12600002")]
        )
        let second = PlaylistSyncRecord(
            ruleID: ruleA, destinationPlaylistID: "p.2", syncMode: .append, snapshotHash: "h2",
            lastSyncAt: F.daysAgo(1), syncedTrackKeys: [F.ref(3)]
        )
        let other = PlaylistSyncRecord(
            ruleID: ruleB, destinationPlaylistID: "p.3", syncMode: .append, snapshotHash: "h3",
            lastSyncAt: F.now, syncedTrackKeys: []
        )
        for record in [first, second, other] {
            try store.save(record)
        }
        var updated = first
        updated.snapshotHash = "h1b"
        try store.save(updated)

        #expect(store.all().count == 3)
        #expect(store.record(ruleID: ruleA, destinationPlaylistID: "p.1") == updated)
        #expect(store.records(forRule: ruleA).map(\.destinationPlaylistID) == ["p.2", "p.1"])
        #expect(PlaylistSyncRecordStore(fileStore: JSONFileStore(directory: directory)).all() == [other, second, updated])

        #expect(try store.removeAll(forRule: ruleA) == 2)
        #expect(store.all() == [other])
        #expect(try store.remove(ruleID: ruleB, destinationPlaylistID: "p.3"))
        #expect(try !store.remove(ruleID: ruleB, destinationPlaylistID: "p.3"))
        #expect(store.all().isEmpty)
    }
}

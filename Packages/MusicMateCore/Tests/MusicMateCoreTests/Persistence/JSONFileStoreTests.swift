import Foundation
import Testing
@testable import MusicMateCore

struct JSONFileStoreTests {
    /// 2027-01-15T08:00:00Z。ISO 8601 只存到秒，往返测试用整秒时间。
    private static let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)

    /// 每个用例独立的临时目录，不预先创建；调用方用 `defer` 删除。
    private func makeTemporaryDirectory() -> URL {
        URL.temporaryDirectory
            .appending(path: "MusicMateCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func fileNames(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)).sorted()
    }

    private func writeRaw(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(text.utf8).write(to: url)
    }

    private func readRaw(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - 读写

    @Test func loadReturnsNilWhenFileIsMissing() {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = JSONFileStore(directory: directory)

        #expect(store.load(AppPreferences.self, forKey: .preferences) == nil)
        #expect(!store.exists(forKey: .preferences))
        // 读取不应创建目录或文件
        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    @Test func savesAndLoadsBuiltInKeys() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = JSONFileStore(directory: directory)

        let ref = try #require(TrackRef(catalogId: "100", isrc: "USAB12600001"))
        let snapshot = QueueSnapshot(
            entries: [QueueSnapshot.Entry(ref: ref, title: "曲目", artistName: "艺人", durationSeconds: 200)],
            currentIndex: 0,
            positionSeconds: 30,
            repeatMode: .one,
            savedAt: Self.fixedDate
        )
        let appearance = ActiveAppearance(themeId: "com.example.neon", appearanceMode: .dark)
        let entitlement = ProEntitlement(isPro: true, lastVerifiedAt: Self.fixedDate)
        let preferences = AppPreferences(hasCompletedOnboarding: true)

        try store.save(snapshot, forKey: .queueSnapshot)
        try store.save(appearance, forKey: .activeAppearance)
        try store.save(entitlement, forKey: .proEntitlement)
        try store.save(preferences, forKey: .preferences)

        #expect(store.load(QueueSnapshot.self, forKey: .queueSnapshot) == snapshot)
        #expect(store.load(ActiveAppearance.self, forKey: .activeAppearance) == appearance)
        #expect(store.load(ProEntitlement.self, forKey: .proEntitlement) == entitlement)
        #expect(store.load(AppPreferences.self, forKey: .preferences) == preferences)
        #expect(store.exists(forKey: .queueSnapshot))
        #expect(try fileNames(in: directory) == [
            "activeAppearance.json", "preferences.json", "proEntitlement.json", "queueSnapshot.json",
        ])
    }

    @Test func saveOverwritesExistingValue() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = JSONFileStore(directory: directory)

        try store.save(AppPreferences(hasCompletedOnboarding: true), forKey: .preferences)
        try store.save(AppPreferences(listeningLogEnabled: true), forKey: .preferences)

        #expect(store.load(AppPreferences.self, forKey: .preferences) == AppPreferences(listeningLogEnabled: true))
        #expect(try fileNames(in: directory) == ["preferences.json"])
    }

    @Test func writesSortedKeysAndISO8601Dates() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = JSONFileStore(directory: directory)

        try store.save(ProEntitlement(isPro: true, lastVerifiedAt: Self.fixedDate), forKey: .proEntitlement)
        let text = try readRaw(store.fileURL(forKey: .proEntitlement))
        #expect(text == #"{"isPro":true,"lastVerifiedAt":"2027-01-15T08:00:00Z"}"#)
    }

    @Test func saveCanExcludeOnlyThatFileFromBackup() throws {
        func isExcludedFromBackup(_ url: URL) throws -> Bool {
            try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
        }
        let store = JSONFileStore(directory: makeTemporaryDirectory())
        let excluded = StoreKey(rawValue: "history")
        let regular = StoreKey(rawValue: "settings")
        try store.save(["a"], forKey: excluded, excludedFromBackup: true)
        try store.save(["a"], forKey: regular)
        #expect(try isExcludedFromBackup(store.fileURL(forKey: excluded)))
        #expect(try !isExcludedFromBackup(store.fileURL(forKey: regular)))
        #expect(try !isExcludedFromBackup(store.directory))
        // 原子写入换掉了文件：再次写入后依然排除，内容是新的。
        try store.save(["b"], forKey: excluded, excludedFromBackup: true)
        #expect(try isExcludedFromBackup(store.fileURL(forKey: excluded)))
        #expect(store.load([String].self, forKey: excluded) == ["b"])
    }

    @Test func saveCreatesMissingDirectories() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = JSONFileStore(directory: root.appending(path: "a/b", directoryHint: .isDirectory))

        try store.save(ProEntitlement.none, forKey: .proEntitlement)
        #expect(store.load(ProEntitlement.self, forKey: .proEntitlement) == ProEntitlement.none)
    }

    @Test func customKeyIsSanitizedIntoFileName() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = JSONFileStore(directory: directory)
        let key = StoreKey(rawValue: "../smart rules/v1")

        try store.save(AppPreferences(listeningLogEnabled: true), forKey: key)
        // `/` 与空格被替换，文件留在 directory 内
        #expect(try fileNames(in: directory) == [".._smart_rules_v1.json"])
        #expect(store.load(AppPreferences.self, forKey: key) == AppPreferences(listeningLogEnabled: true))
    }

    // MARK: - 删除

    @Test func removeDeletesOnlyThatKey() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = JSONFileStore(directory: directory)

        try store.save(AppPreferences.default, forKey: .preferences)
        try store.save(ProEntitlement.none, forKey: .proEntitlement)

        try store.remove(forKey: .preferences)
        #expect(!store.exists(forKey: .preferences))
        #expect(store.load(AppPreferences.self, forKey: .preferences) == nil)
        #expect(store.exists(forKey: .proEntitlement))

        // 已不存在时再删不报错
        try store.remove(forKey: .preferences)
    }

    @Test func removeAllDeletesJSONFilesIncludingQuarantinedOnes() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = JSONFileStore(directory: directory)

        try store.save(AppPreferences.default, forKey: .preferences)
        try store.save(ActiveAppearance.default, forKey: .activeAppearance)
        try writeRaw("{broken", to: store.fileURL(forKey: .proEntitlement))
        #expect(store.load(ProEntitlement.self, forKey: .proEntitlement) == nil)  // 产生隔离文件
        try writeRaw("keep me", to: directory.appending(path: "notes.txt"))
        #expect(try fileNames(in: directory).count == 4)

        try store.removeAll()
        #expect(try fileNames(in: directory) == ["notes.txt"])
    }

    @Test func removeIsNoOpWhenDirectoryIsMissing() throws {
        let directory = makeTemporaryDirectory()
        let store = JSONFileStore(directory: directory)

        try store.remove(forKey: .preferences)
        try store.removeAll()
        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    // MARK: - 损坏文件隔离

    @Test func corruptFileIsQuarantined() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = JSONFileStore(directory: directory)
        let corrupt = #"{"hasCompletedOnboarding": tru"#
        try writeRaw(corrupt, to: store.fileURL(forKey: .preferences))

        #expect(store.load(AppPreferences.self, forKey: .preferences) == nil)
        #expect(!store.exists(forKey: .preferences))

        let names = try fileNames(in: directory)
        #expect(names.count == 1)
        let quarantined = try #require(names.first)
        #expect(quarantined.contains(/^preferences\.corrupt-\d{8}T\d{6}Z\.json$/))
        #expect(try readRaw(directory.appending(path: quarantined)) == corrupt)

        // 隔离后可以正常写入新值
        try store.save(AppPreferences(hasCompletedOnboarding: true), forKey: .preferences)
        #expect(store.load(AppPreferences.self, forKey: .preferences) == AppPreferences(hasCompletedOnboarding: true))
    }

    @Test func repeatedCorruptionKeepsEveryQuarantinedFile() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = JSONFileStore(directory: directory)

        // 两次隔离通常落在同一秒，第二个文件名会追加随机后缀
        for attempt in 1...2 {
            try writeRaw("corrupt \(attempt)", to: store.fileURL(forKey: .preferences))
            #expect(store.load(AppPreferences.self, forKey: .preferences) == nil)
        }

        let names = try fileNames(in: directory)
        #expect(names.count == 2)
        #expect(names.allSatisfy { $0.hasPrefix("preferences.corrupt-") && $0.hasSuffix(".json") })
        let contents = try Set(names.map { try readRaw(directory.appending(path: $0)) })
        #expect(contents == ["corrupt 1", "corrupt 2"])
    }

    @Test func invalidTrackRefInQueueSnapshotIsQuarantined() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = JSONFileStore(directory: directory)
        let json = #"""
        {"entries":[{"ref":{"isrc":"bad"},"title":"曲目"}],"positionSeconds":0,
         "repeatMode":"off","savedAt":"2027-01-15T08:00:00Z","shuffle":false,"version":1}
        """#
        try writeRaw(json, to: store.fileURL(forKey: .queueSnapshot))

        #expect(store.load(QueueSnapshot.self, forKey: .queueSnapshot) == nil)
        #expect(!store.exists(forKey: .queueSnapshot))
        let names = try fileNames(in: directory)
        #expect(names.count == 1)
        #expect(names.allSatisfy { $0.hasPrefix("queueSnapshot.corrupt-") })
    }

    @Test func unreadablePathIsNotQuarantined() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = JSONFileStore(directory: directory)
        // 同名目录读不出数据，但不代表内容损坏：返回 nil 且原样保留
        try FileManager.default.createDirectory(
            at: store.fileURL(forKey: .preferences),
            withIntermediateDirectories: true
        )

        #expect(store.load(AppPreferences.self, forKey: .preferences) == nil)
        #expect(try fileNames(in: directory) == ["preferences.json"])
    }
}

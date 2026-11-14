import Foundation
import Testing
import ZIPFoundation
@testable import MusicMateCore

private typealias P = PackageTestSupport

/// ThemeLibrary：用 ThemeSpec/dist 的示例主题包在临时目录里走导入、冲突处理、删除、重命名与重启后加载。
struct ThemeLibraryTests {
    static let noirID = "com.example.theme.noir"
    static let vinylID = "com.example.theme.vinyl"
    static let noir = P.distDirectory.appending(path: "Noir.mtheme")
    static let vinyl = P.distDirectory.appending(path: "Vinyl.mtheme")

    // MARK: - 工具

    /// 每个测试自己的临时目录（主题库根目录是其中的 `Themes/`），测试结束时由调用方删除。
    static func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "mm-theme-library-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func open(_ temp: URL) -> ThemeLibrary {
        ThemeLibrary(rootDirectory: temp.appending(path: "Themes", directoryHint: .isDirectory), appVersion: P.appVersion)
    }

    static func entries(_ temp: URL, _ subdirectory: String) -> [String] {
        let directory = temp.appending(path: "Themes/\(subdirectory)", directoryHint: .isDirectory)
        return ((try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []).sorted()
    }

    @discardableResult
    static func install(_ package: URL, into library: ThemeLibrary) throws -> InstalledTheme {
        let preparation = try library.prepareImport(from: package)
        #expect(preparation.conflict == ThemeImportConflict.none)
        return try library.commit(preparation, resolution: .install)
    }

    /// 把示例主题包的 manifest.json 做一次文本替换后重新打包。
    static func variant(of source: URL, in directory: URL, name: String, replacing target: String, with replacement: String) throws -> URL {
        let archive = try Archive(url: source, accessMode: .read)
        var items: [P.ZipItem] = []
        for entry in archive where entry.type == .file {
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            if entry.path == "manifest.json" {
                let text = String(decoding: data, as: UTF8.self)
                #expect(text.contains(target))
                data = Data(text.replacingOccurrences(of: target, with: replacement).utf8)
            }
            items.append(.file(entry.path, [UInt8](data)))
        }
        let url = directory.appending(path: name)
        try Data(P.zipFoundationArchive(items)).write(to: url)
        return url
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    // MARK: - 测试

    @Test func installListAndReload() throws {
        let temp = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let library = Self.open(temp)
        let noir = try Self.install(Self.noir, into: library)
        let vinyl = try Self.install(Self.vinyl, into: library)

        #expect(noir.id == Self.noirID)
        #expect(noir.displayName == "Noir")
        #expect(noir.definition.origin == .imported(directory: noir.directory))
        #expect(noir.meta.displayName == nil)
        #expect(noir.meta.sourceFileName == "Noir.mtheme")
        #expect(noir.meta.version == "1.0.0")
        for file in ["manifest.json", "library-meta.json", "assets/background.webp"] {
            #expect(Self.exists(noir.directory.appending(path: file)), "缺少 \(file)")
        }
        #expect(Set(library.installedThemes().map(\.id)) == [Self.noirID, Self.vinylID])
        #expect(Self.entries(temp, "staging").isEmpty)

        // 重启：新实例从磁盘读到同样的主题
        let reopened = Self.open(temp)
        #expect(reopened.scan().skipped.isEmpty)
        #expect(reopened.theme(id: Self.noirID) == noir)
        #expect(reopened.theme(id: Self.vinylID) == vinyl)
        #expect(reopened.installedThemes() == library.installedThemes())
    }

    @Test func conflictsAndReplace() throws {
        let temp = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let library = Self.open(temp)
        try Self.install(Self.noir, into: library)

        // 同 ID 同版本：直接安装被拒绝，暂存保留到 discard
        let same = try library.prepareImport(from: Self.noir)
        guard case .sameVersion(let existing) = same.conflict else {
            Issue.record("应为 sameVersion，实际 \(same.conflict)")
            return
        }
        #expect(existing.id == Self.noirID)
        #expect(throws: ThemeLibraryError.alreadyInstalled(id: Self.noirID)) { _ = try library.commit(same, resolution: .install) }
        #expect(Self.exists(same.stagedDirectory))
        library.discard(same)
        #expect(Self.entries(temp, "staging").isEmpty)
        #expect(throws: ThemeLibraryError.preparationUnavailable) { _ = try library.commit(same, resolution: .replace) }

        // 同 ID 不同版本：替换
        let newer = try Self.variant(of: Self.noir, in: temp, name: "Noir-1.1.mtheme", replacing: "\"version\": \"1.0.0\"", with: "\"version\": \"1.1.0\"")
        let update = try library.prepareImport(from: newer)
        guard case .differentVersion(let old) = update.conflict else {
            Issue.record("应为 differentVersion，实际 \(update.conflict)")
            return
        }
        #expect(old.definition.manifest.version == SemanticVersion(major: 1, minor: 0, patch: 0))
        let replaced = try library.commit(update, resolution: .replace)
        #expect(replaced.definition.manifest.version == SemanticVersion(major: 1, minor: 1, patch: 0))
        #expect(replaced.meta.sourceFileName == "Noir-1.1.mtheme")
        #expect(library.installedThemes().map(\.id) == [Self.noirID])
        #expect(Self.open(temp).theme(id: Self.noirID) == replaced)
        #expect(Self.entries(temp, "staging").isEmpty)
        #expect(Self.entries(temp, "backup").isEmpty)
    }

    @Test func saveAsCopyKeepsBoth() throws {
        let temp = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let library = Self.open(temp)
        let original = try Self.install(Self.noir, into: library)
        let first = try library.commit(library.prepareImport(from: Self.noir), resolution: .saveAsCopy)
        let second = try library.commit(library.prepareImport(from: Self.noir), resolution: .saveAsCopy)

        #expect(first.id == "com.example.theme.noir-copy")
        #expect(second.id == "com.example.theme.noir-copy-2")
        #expect(first.displayName == "Noir（副本）")
        #expect(second.displayName == "Noir（副本 2）")
        for copy in [first, second] {
            #expect(ThemeManifestParser.isValidIDFormat(copy.id))
            let data = try Data(contentsOf: copy.directory.appending(path: "manifest.json"))
            #expect(try ThemeManifestParser.parse(data, appVersion: P.appVersion).manifest.id == copy.id)
            #expect(copy.definition.manifest.name == "Noir")
        }
        let reopened = Self.open(temp)
        #expect(Set(reopened.installedThemes().map(\.id)) == [original.id, first.id, second.id])
        #expect(reopened.theme(id: Self.noirID) == original)
        #expect(Self.entries(temp, "staging").isEmpty)

        // 超长 ID：截短最后一段后仍满足格式与长度
        let longID = "com.example." + String(repeating: "a", count: ThemeManifest.maxIDLength - 12)
        let copyID = try #require(ThemeLibrary.copyID(for: longID, number: 12))
        #expect(copyID.count == ThemeManifest.maxIDLength)
        #expect(copyID.hasSuffix("a-copy-12"))
        #expect(ThemeManifestParser.isValidIDFormat(copyID))
    }

    @Test func renameAndDelete() throws {
        let temp = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let library = Self.open(temp)
        let noir = try Self.install(Self.noir, into: library)
        try Self.install(Self.vinyl, into: library)
        let manifestURL = noir.directory.appending(path: "manifest.json")
        let manifestBefore = try Data(contentsOf: manifestURL)

        let renamed = try library.rename(id: Self.noirID, displayName: "  深夜爵士 \n")
        #expect(renamed.displayName == "深夜爵士")
        #expect(renamed.meta.displayName == "深夜爵士")
        #expect(try Data(contentsOf: manifestURL) == manifestBefore)
        #expect(Self.open(temp).theme(id: Self.noirID)?.displayName == "深夜爵士")
        let longest = String(repeating: "长", count: ThemeLibrary.maxDisplayNameLength)
        #expect(try library.rename(id: Self.noirID, displayName: longest).displayName == longest)

        for bad in ["", "  \n ", String(repeating: "a", count: ThemeLibrary.maxDisplayNameLength + 1)] {
            #expect(throws: ThemeLibraryError.invalidDisplayName) { _ = try library.rename(id: Self.noirID, displayName: bad) }
        }
        #expect(library.theme(id: Self.noirID)?.displayName == longest)
        #expect(throws: ThemeLibraryError.notFound(id: "com.example.theme.missing")) {
            _ = try library.rename(id: "com.example.theme.missing", displayName: "X")
        }

        try library.delete(id: Self.noirID)
        #expect(library.installedThemes().map(\.id) == [Self.vinylID])
        #expect(!Self.exists(noir.directory))
        #expect(Self.entries(temp, "staging").isEmpty)
        #expect(throws: ThemeLibraryError.notFound(id: Self.noirID)) { try library.delete(id: Self.noirID) }
        #expect(throws: ThemeLibraryError.notFound(id: "../installed")) { try library.delete(id: "../installed") }
        #expect(Self.open(temp).installedThemes().map(\.id) == [Self.vinylID])
    }

    @Test func failedImportLeavesLibraryUntouched() throws {
        let temp = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let library = Self.open(temp)
        let noir = try Self.install(Self.noir, into: library)
        let files = ["manifest.json", "library-meta.json", "assets/background.webp"].map { noir.directory.appending(path: $0) }
        let before = try files.map { try Data(contentsOf: $0) }

        let garbage = temp.appending(path: "garbage.mtheme")
        try Data("not a zip archive".utf8).write(to: garbage)
        let tooNew = try Self.variant(of: Self.noir, in: temp, name: "NoirTooNew.mtheme", replacing: "\"minAppVersion\": \"1.0.0\"", with: "\"minAppVersion\": \"9.0.0\"")
        for package in [garbage, tooNew] {
            #expect(throws: ThemeImportError.self) { _ = try library.prepareImport(from: package) }
        }

        #expect(Self.entries(temp, "staging").isEmpty)
        #expect(library.installedThemes() == [noir])
        #expect(try files.map { try Data(contentsOf: $0) } == before)
    }

    @Test func corruptedInstalledManifestIsSkipped() throws {
        let temp = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let library = Self.open(temp)
        let noir = try Self.install(Self.noir, into: library)
        try Self.install(Self.vinyl, into: library)
        try Data("{ broken".utf8).write(to: noir.directory.appending(path: "manifest.json"))

        let scan = Self.open(temp).scan()
        #expect(scan.themes.map(\.id) == [Self.vinylID])
        #expect(scan.skipped.map(\.directoryName) == [Self.noirID])
        #expect(library.theme(id: Self.noirID) == nil)

        // 损坏的目录不算冲突，重新导入时直接替换
        try Self.install(Self.noir, into: library)
        #expect(Set(library.installedThemes().map(\.id)) == [Self.noirID, Self.vinylID])
        #expect(Self.entries(temp, "backup").isEmpty)
    }

    @Test func reopeningCleansStagingAndRestoresBackup() throws {
        let temp = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let vinyl = try Self.install(Self.vinyl, into: Self.open(temp))
        let root = temp.appending(path: "Themes", directoryHint: .isDirectory)

        // 模拟替换到一半崩溃：旧目录已移到 backup/、新目录还没到位，暂存里留着半成品
        try FileManager.default.moveItem(at: vinyl.directory, to: root.appending(path: "backup/\(Self.vinylID)"))
        try FileManager.default.createDirectory(at: root.appending(path: "staging/.ABC.partial/assets"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appending(path: "staging/ABC"), withIntermediateDirectories: true)

        let reopened = Self.open(temp)
        #expect(reopened.theme(id: Self.vinylID) == vinyl)
        #expect(Self.entries(temp, "staging").isEmpty)
        #expect(Self.entries(temp, "backup").isEmpty)
    }
}

import Foundation
import Testing
@testable import MusicMateCore

private typealias P = PackageTestSupport

/// ThemeSpec/fixtures/expected.json 的全部 25 个夹具走完整的包级检查，结果与 Python（tools/themekit.py）一致；
/// 另外核对暂存目录的写入与失败时的清理。
struct ThemePackageFixtureTests {
    static let fixtures = [
        "valid-noir.mtheme",
        "valid-wrapped-folder.mtheme",
        "warn-low-contrast.mtheme",
        "warn-unknown-icon-id.mtheme",
        "warn-unknown-layout.mtheme",
        "err-corrupt-truncated.mtheme",
        "err-schema-v2.mtheme",
        "err-min-app-version.mtheme",
        "err-path-traversal.mtheme",
        "err-symlink.mtheme",
        "err-zip-bomb.mtheme",
        "err-expanded-too-large.mtheme",
        "err-too-many-entries.mtheme",
        "err-encrypted-entry.mtheme",
        "err-script-file.mtheme",
        "err-embedded-url.mtheme",
        "err-reserved-id.mtheme",
        "err-manifest-missing.mtheme",
        "err-manifest-invalid.mtheme",
        "err-missing-required-token.mtheme",
        "err-invalid-token.mtheme",
        "err-missing-asset.mtheme",
        "err-invalid-image.mtheme",
        "err-oversize-image.mtheme",
        "err-archive-too-large.mtheme",
    ]

    @Test func coversEveryFixtureInExpectedJSON() throws {
        let expected = try ThemeFixtureParityTests.expected()
        #expect(Self.fixtures.count == expected.fixtures.count)
        #expect(Set(Self.fixtures) == Set(expected.fixtures.map(\.file)))
    }

    /// 超大包不提交到仓库：在临时目录生成 20 MB + 1 字节的稀疏文件，只凭大小就该被拒绝。
    static func url(for file: String, in temporary: PackageTestSupport.TemporaryDirectory) throws -> URL {
        if file == "err-archive-too-large.mtheme" {
            return try temporary.sparseFile(size: ThemePackageInspector.maxArchiveBytes + 1, name: file)
        }
        return P.fixturesDirectory.appending(path: file)
    }

    @Test(arguments: fixtures)
    func matchesPython(_ file: String) throws {
        let expected = try ThemeFixtureParityTests.expected()
        let fixture = try #require(expected.fixtures.first { $0.file == file })
        let appVersion = try #require(SemanticVersion(expected.appVersion))
        let temporary = try P.TemporaryDirectory()
        let url = try Self.url(for: file, in: temporary)

        // 完整检查：错误码、警告码集合与 Python 相同
        let diagnosis = ThemePackageInspector.diagnose(packageAt: url, appVersion: appVersion)
        #expect(Set(diagnosis.errors.map(\.code.rawValue)) == Set(fixture.errorCodes), "\(diagnosis.errors)")
        #expect(Set(diagnosis.warnings.map(\.code.rawValue)) == Set(fixture.warningCodes))
        #expect(diagnosis.warnings.allSatisfy { !$0.code.isToolOnly })

        // 公开入口：拒绝时抛出这个错误码、不留任何文件；通过时写入暂存目录
        let staging = temporary.url.appending(path: "staging", directoryHint: .isDirectory)
        switch Result(catching: { () throws(ThemeImportError) in
            try ThemePackageInspector.inspect(packageAt: url, appVersion: appVersion, stagingDirectory: staging)
        }) {
        case .success(let package):
            #expect(fixture.errorCodes.isEmpty)
            #expect(Set(package.warnings.map(\.code.rawValue)) == Set(fixture.warningCodes))
            #expect(package.warnings == diagnosis.warnings)
            #expect(P.contents(of: staging) == [package.rootDirectory.lastPathComponent])
            try Self.expectStagedFilesMatchArchive(package, archive: url)
        case .failure(let error):
            #expect([error.code.rawValue] == fixture.errorCodes)
            #expect(error == diagnosis.errors.first)
            #expect(!error.detail.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: staging.path(percentEncoded: false)))
        }
    }

    /// 暂存目录里的文件 = 压缩包里去掉外层文件夹、__MACOSX/、.DS_Store 与目录条目后的文件，逐字节相同。
    static func expectStagedFilesMatchArchive(_ package: InspectedThemePackage, archive: URL) throws {
        let prefix = package.wrapperFolder.map { $0 + "/" } ?? ""
        var expected: [String: Data] = [:]
        for (path, data) in try ZipArchiveIO.readFiles(at: archive) where path.hasPrefix(prefix) && !path.hasPrefix("__MACOSX/") {
            let relative = String(path.dropFirst(prefix.count))
            if relative.split(separator: "/").last == ".DS_Store" {
                continue
            }
            expected[relative] = data
        }
        #expect(try P.filesUnder(package.rootDirectory) == expected)
        #expect(package.files.map(\.path) == ["manifest.json"] + expected.keys.filter { $0 != "manifest.json" }.sorted())
        #expect(package.files.map(\.byteCount) == package.files.map { expected[$0.path]?.count ?? -1 })
        #expect(package.totalBytes == expected.values.reduce(0) { $0 + $1.count })
        #expect(package.files.first?.image == nil)
        #expect(package.files.dropFirst().allSatisfy { $0.image != nil })
        for path in package.manifest.assets.packageFiles.values {
            #expect(expected[path] != nil, "manifest 引用的 \(path) 没有写入")
        }
    }

    @Test func wrappedFolderFixtureStripsWrapperAndIgnoresMacOSNoise() throws {
        let temporary = try P.TemporaryDirectory()
        let package = try ThemePackageInspector.inspect(
            packageAt: P.fixturesDirectory.appending(path: "valid-wrapped-folder.mtheme"),
            appVersion: P.appVersion,
            stagingDirectory: temporary.url
        )
        #expect(package.wrapperFolder == "Wrapped")
        #expect(Set(package.ignoredEntries) == ["Wrapped/.DS_Store", "__MACOSX/", "__MACOSX/Wrapped/", "__MACOSX/Wrapped/._manifest.json"])
        #expect(package.entryCount == 8)
        // 被忽略的条目也解压并计入展开大小
        #expect(package.expandedBytes == 2056 + 7767 + 595 + 26)
        #expect(package.files.map(\.path) == ["manifest.json", "assets/preview.png"])
        #expect(P.contents(of: package.rootDirectory) == ["assets", "manifest.json"])
    }

    @Test(arguments: ["Noir", "Vinyl"])
    func distributedExampleThemesPass(_ name: String) throws {
        let temporary = try P.TemporaryDirectory()
        let url = P.distDirectory.appending(path: "\(name).mtheme")
        let package = try ThemePackageInspector.inspect(packageAt: url, appVersion: P.appVersion, stagingDirectory: temporary.url)
        #expect(package.warnings.isEmpty)
        #expect(package.readability.isFullyReadable)
        #expect(package.renderManifest == package.manifest)
        #expect(package.wrapperFolder == nil)
        #expect(package.ignoredEntries.isEmpty)
        #expect(package.archiveBytes == (try Data(contentsOf: url)).count)
        try Self.expectStagedFilesMatchArchive(package, archive: url)
        let background = try #require(package.files.first { $0.path == "assets/background.webp" }?.image)
        #expect(background.format == .webp)
        if name == "Noir" {
            #expect(background.width == 2048 && background.height == 2048)
        }
    }

    @Test func lowContrastFixtureReportsFallbacks() throws {
        let temporary = try P.TemporaryDirectory()
        let package = try ThemePackageInspector.inspect(
            packageAt: P.fixturesDirectory.appending(path: "warn-low-contrast.mtheme"),
            appVersion: P.appVersion,
            stagingDirectory: temporary.url
        )
        #expect(package.readability.fallbacks.count == 6)
        #expect(package.warnings.filter { $0.code == .contrastFallback }.count == 6)
        #expect(package.renderManifest != package.manifest)
        #expect(package.renderManifest == ThemeValidator.checkReadability(package.manifest).manifest)
    }

    // MARK: 大小上限

    @Test func archiveSizeLimitIsCheckedBeforeReading() throws {
        let temporary = try P.TemporaryDirectory()
        let atLimit = try temporary.sparseFile(size: ThemePackageInspector.maxArchiveBytes, name: "at-limit.mtheme")
        // 正好 20 MB 不算超限，会去读内容（全 0，不是 ZIP）
        #expect(ThemePackageInspector.diagnose(packageAt: atLimit, appVersion: P.appVersion).errorCodes == [.corruptArchive])
        let over = try temporary.sparseFile(size: ThemePackageInspector.maxArchiveBytes + 1, name: "over.mtheme")
        let diagnosis = ThemePackageInspector.diagnose(packageAt: over, appVersion: P.appVersion)
        #expect(diagnosis.errorCodes == [.archiveTooLarge])
        #expect(diagnosis.archiveBytes == ThemePackageInspector.maxArchiveBytes + 1)
        #expect(diagnosis.entryCount == 0)
    }

    @Test func unreadablePackageIsRejected() throws {
        let temporary = try P.TemporaryDirectory()
        #expect(throws: ThemeImportError.self) {
            try ThemePackageInspector.inspect(
                packageAt: temporary.url.appending(path: "missing.mtheme"),
                appVersion: P.appVersion,
                stagingDirectory: temporary.url.appending(path: "staging")
            )
        }
        let directory = ThemePackageInspector.diagnose(packageAt: temporary.url, appVersion: P.appVersion)
        #expect(directory.errorCodes == [.corruptArchive])
    }

    // MARK: 暂存目录

    @Test func rejectionLeavesExistingStagingDirectoryUntouched() throws {
        let temporary = try P.TemporaryDirectory()
        let staging = temporary.url.appending(path: "staging", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: staging.appending(path: "keep.txt"))
        for file in ["err-zip-bomb.mtheme", "err-invalid-image.mtheme", "err-missing-asset.mtheme"] {
            #expect(throws: ThemeImportError.self) {
                try ThemePackageInspector.inspect(
                    packageAt: P.fixturesDirectory.appending(path: file),
                    appVersion: P.appVersion,
                    stagingDirectory: staging
                )
            }
        }
        #expect(P.contents(of: staging) == ["keep.txt"])

        // 不存在的多级暂存目录：被拒绝时一层都不建
        let nested = temporary.url.appending(path: "a/b/c", directoryHint: .isDirectory)
        #expect(throws: ThemeImportError.self) {
            try ThemePackageInspector.inspect(
                packageAt: P.fixturesDirectory.appending(path: "err-symlink.mtheme"),
                appVersion: P.appVersion,
                stagingDirectory: nested
            )
        }
        #expect(!FileManager.default.fileExists(atPath: temporary.url.appending(path: "a").path(percentEncoded: false)))
    }

    @Test func repeatedImportsGetSeparateRoots() throws {
        let temporary = try P.TemporaryDirectory()
        let staging = temporary.url.appending(path: "nested/staging", directoryHint: .isDirectory)
        let url = P.distDirectory.appending(path: "Noir.mtheme")
        let first = try ThemePackageInspector.inspect(packageAt: url, appVersion: P.appVersion, stagingDirectory: staging)
        let second = try ThemePackageInspector.inspect(packageAt: url, appVersion: P.appVersion, stagingDirectory: staging)
        #expect(first.rootDirectory != second.rootDirectory)
        #expect(Set(P.contents(of: staging)) == [first.rootDirectory.lastPathComponent, second.rootDirectory.lastPathComponent])
        #expect(try P.filesUnder(first.rootDirectory) == (try P.filesUnder(second.rootDirectory)))
    }

    @Test func stagingWriteFailureIsReportedAndCleanedUp() throws {
        let temporary = try P.TemporaryDirectory()
        // 暂存目录的位置被一个普通文件占着：写不进去
        let blocker = temporary.url.appending(path: "staging")
        try Data("not a directory".utf8).write(to: blocker)
        do throws(ThemeImportError) {
            _ = try ThemePackageInspector.inspect(
                packageAt: P.distDirectory.appending(path: "Noir.mtheme"),
                appVersion: P.appVersion,
                stagingDirectory: blocker
            )
            Issue.record("应当写入失败")
        } catch {
            #expect(error.code == .corruptArchive)
            #expect(error.detail.hasPrefix("无法写入暂存目录"))
        }
        #expect(P.contents(of: temporary.url) == ["staging"])
        #expect(try Data(contentsOf: blocker) == Data("not a directory".utf8))
    }
}

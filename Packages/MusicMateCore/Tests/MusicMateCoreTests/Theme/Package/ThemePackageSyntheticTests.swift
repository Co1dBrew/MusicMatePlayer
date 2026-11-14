import Foundation
import Testing
import ZIPFoundation
@testable import MusicMateCore

private typealias P = PackageTestSupport

/// Python 夹具没覆盖到的情形：用 ZIPFoundation 或按字节拼出压缩包，期望结果与 tools/validate_theme.py 相同
/// （设置 MM_THEME_PACKAGE_DUMP_DIR 可导出这些包，用 Python 逐个核对）。
/// 标 pillow 的情形需要 Pillow 完整解码才能发现，没装 Pillow 的 Python 不会报。
struct ThemePackageSyntheticTests {
    enum Case: String, CaseIterable, Sendable, CustomTestStringConvertible {
        // 用 ZIPFoundation 生成
        case wrappedFolderWithMacOSNoise
        case caseOnlyDuplicateNames
        case symlinkEntry
        case strayFileAtRoot
        case twoTopLevelFolders
        case directoryOutsideAssets
        // 包内容与资源
        case resourceForkOutsideMacOSX
        case machOMagicInAssets
        case scriptExtensionIsCaseInsensitive
        case unreferencedOversizeImage
        case jpegAndHEICImages
        case truncatedJPEG
        case truncatedWebP
        case referenceDiffersInNormalization
        case referenceDiffersInCase
        case encryptedReferencedEntry
        case unsafePathPlusManifestError
        // ZIP 结构（按字节拼装）
        case overlappingEntries
        case localHeaderNameMismatch
        case localHeaderMethodMismatch
        case unsupportedCompressionMethod
        case crcMismatch
        case declaredSizeMismatch
        case truncatedDeflateData
        case entryDataOverlapsCentralDirectory
        case invalidUTF8Name
        case cp437FileName
        case prependedDataAndComment
        case zip64EndRecord
        case storedEntries
        case emptyArchive
        case notAZip
        // 上限的边界
        case exactlyMaxEntries
        case oneEntryOverMax
        case zipBombThresholdIsExclusive
        case zipBombJustOverThreshold

        var testDescription: String { rawValue }

        struct Built {
            var archive: [UInt8]
            var errors: Set<ThemeErrorCode> = []
            var warnings: Set<ThemeWarningCode> = []
        }

        func build() throws -> Built {
            let manifest = P.manifest()
            let preview = P.previewPNG
            let appleDouble: [UInt8] = [0x00, 0x05, 0x16, 0x07, 0x00, 0x02, 0x00, 0x00] + [UInt8](repeating: 0, count: 24)
            let base = [P.RawEntry("manifest.json", manifest), P.RawEntry("assets/preview.png", preview)]
            func raw(_ extra: [P.RawEntry] = [], prefix: [UInt8] = [], comment: [UInt8] = [], zip64: Bool = false) throws -> [UInt8] {
                try P.rawArchive(base + extra, prefix: prefix, comment: comment, zip64EndRecord: zip64)
            }
            func with(_ entry: P.RawEntry, _ change: (inout P.RawEntry) -> Void) -> P.RawEntry {
                var entry = entry
                change(&entry)
                return entry
            }

            switch self {
            case .wrappedFolderWithMacOSNoise:
                return Built(archive: try P.zipFoundationArchive([
                    .directory("MyTheme/"),
                    .file("MyTheme/manifest.json", manifest),
                    .directory("MyTheme/assets/"),
                    .file("MyTheme/assets/preview.png", preview),
                    .file("MyTheme/.DS_Store", Array("Bud1".utf8) + [UInt8](repeating: 0, count: 60)),
                    .file("MyTheme/assets/.DS_Store", Array("Bud1".utf8)),
                    .directory("__MACOSX/"),
                    .file("__MACOSX/MyTheme/._manifest.json", appleDouble),
                    .file("__MACOSX/MyTheme/assets/._preview.png", appleDouble),
                ]))
            case .caseOnlyDuplicateNames:
                return Built(archive: try P.zipFoundationArchive([
                    .file("manifest.json", manifest),
                    .file("assets/preview.png", preview),
                    .file("assets/Preview.png", preview),
                ]), errors: [.unsafePath])
            case .symlinkEntry:
                return Built(archive: try P.zipFoundationArchive([
                    .file("manifest.json", manifest),
                    .file("assets/preview.png", preview),
                    .symlink("assets/link.png", target: "/etc/passwd"),
                ]), errors: [.symlinkNotAllowed])
            case .strayFileAtRoot:
                return Built(archive: try P.zipFoundationArchive([
                    .file("manifest.json", manifest),
                    .file("assets/preview.png", preview),
                    .file("README.md", Array("# Theme".utf8)),
                ]), errors: [.disallowedFile])
            case .twoTopLevelFolders:
                // 有两个顶层文件夹时不认外层文件夹，manifest 也就找不到（与 themekit 相同）
                return Built(archive: try P.zipFoundationArchive([
                    .file("A/manifest.json", manifest),
                    .file("A/assets/preview.png", preview),
                    .file("B/extra.png", preview),
                ]), errors: [.manifestMissing])
            case .directoryOutsideAssets:
                return Built(archive: try P.zipFoundationArchive([
                    .file("manifest.json", manifest),
                    .file("assets/preview.png", preview),
                    .directory("docs/"),
                ]), errors: [.disallowedFile])

            case .resourceForkOutsideMacOSX:
                return Built(archive: try raw([P.RawEntry("assets/._preview.png", appleDouble)]), errors: [.disallowedFile])
            case .machOMagicInAssets:
                let machO: [UInt8] = [0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01] + [UInt8](repeating: 0, count: 56)
                return Built(archive: try raw([P.RawEntry("assets/helper.png", machO)]), errors: [.disallowedFile])
            case .scriptExtensionIsCaseInsensitive:
                // 内容是合法 PNG 也不行：扩展名 .SH 小写后是 .sh
                return Built(archive: try raw([P.RawEntry("assets/Run.SH", preview)]), errors: [.disallowedFile])
            case .unreferencedOversizeImage:
                // 没被 manifest 引用的图片同样检查尺寸
                let huge = try #require(P.image(width: 5000, height: 1))
                return Built(archive: try raw([P.RawEntry("assets/huge.png", huge)]), errors: [.assetTooLarge])
            case .jpegAndHEICImages:
                // ImageIO 编出来的 JPEG / HEIC（没有 HEIC 编码器的机器上只放 JPEG）
                let jpeg = try #require(P.image(width: 64, height: 48, type: "public.jpeg"))
                var extra = [P.RawEntry("assets/photo.jpg", jpeg)]
                if let heic = P.image(width: 48, height: 32, type: "public.heic") {
                    extra.append(P.RawEntry("assets/photo.heic", heic))
                }
                return Built(archive: try raw(extra))
            case .truncatedJPEG:
                let jpeg = try #require(P.image(width: 64, height: 64, type: "public.jpeg"))
                let cut = Array(jpeg.prefix(jpeg.count * 3 / 5))
                return Built(archive: try raw([P.RawEntry("assets/photo.jpg", cut)]), errors: [.assetInvalidImage])
            case .truncatedWebP:
                let files = try ZipArchiveIO.readFiles(at: P.distDirectory.appending(path: "Noir.mtheme"))
                let webp = [UInt8](try #require(files["assets/background.webp"]))
                return Built(archive: try raw([P.RawEntry("assets/half.webp", Array(webp.prefix(webp.count / 2)))]), errors: [.assetInvalidImage])
            case .referenceDiffersInNormalization:
                // manifest 写 NFC 的 é，包里的文件名是 NFD（e + U+0301）：按标量比较，不算同一个文件
                let nfc = P.manifest(preview: "assets/caf\u{E9}.png")
                return Built(archive: try P.rawArchive([
                    P.RawEntry("manifest.json", nfc),
                    P.RawEntry("assets/cafe\u{301}.png", preview),
                ]), errors: [.assetMissing])
            case .referenceDiffersInCase:
                return Built(archive: try P.rawArchive([
                    P.RawEntry("manifest.json", P.manifest(preview: "assets/Preview.png")),
                    P.RawEntry("assets/preview.png", preview),
                ]), errors: [.assetMissing])
            case .encryptedReferencedEntry:
                // 加密条目不解压、不算存在：themekit 同时报 encryptedEntry 与 assetMissing
                return Built(archive: try P.rawArchive([
                    P.RawEntry("manifest.json", manifest),
                    with(P.RawEntry("assets/preview.png", preview)) { $0.flags |= 0x1 },
                ]), errors: [.encryptedEntry, .assetMissing])
            case .unsafePathPlusManifestError:
                // 路径问题逐条记录后继续检查，manifest 的错误也会报出来
                let reserved = P.manifest(["id": ThemeTestSupport.quoted("app.musicmate.theme.fake")])
                return Built(archive: try P.rawArchive([
                    P.RawEntry("manifest.json", reserved),
                    P.RawEntry("assets/preview.png", preview),
                    P.RawEntry("../evil.png", preview),
                ]), errors: [.unsafePath, .reservedId])

            case .overlappingEntries:
                // a.png（stored）的数据里嵌着 b.png 完整的本地记录；中央目录让 b.png 指向它：两段数据区重叠
                let inner = P.RawEntry("assets/b.png", preview, method: 0)
                let innerRecord = inner.localHeader(payloadCount: preview.count) + preview
                let outer = P.RawEntry("assets/a.png", innerRecord, method: 0)
                let manifestEntry = P.RawEntry("manifest.json", manifest, method: 0)
                let outerOffset = 30 + manifestEntry.name.count + manifest.count
                let archive = try P.rawArchive([manifestEntry, outer]) { central in
                    central.append(inner.centralHeader(payloadCount: preview.count, offset: outerOffset + 30 + outer.name.count))
                }
                return Built(archive: archive, errors: [.zipBomb])
            case .localHeaderNameMismatch:
                return Built(archive: try P.rawArchive([
                    P.RawEntry("manifest.json", manifest),
                    with(P.RawEntry("assets/preview.png", preview)) { $0.localName = Array("assets/preview.pnG".utf8) },
                ]), errors: [.corruptArchive])
            case .localHeaderMethodMismatch:
                return Built(archive: try P.rawArchive([
                    P.RawEntry("manifest.json", manifest),
                    with(P.RawEntry("assets/preview.png", preview)) { $0.localMethod = 0 },
                ]), errors: [.corruptArchive])
            case .unsupportedCompressionMethod:
                return Built(archive: try P.rawArchive([
                    P.RawEntry("manifest.json", manifest),
                    P.RawEntry("assets/preview.png", preview, method: 12),
                ]), errors: [.corruptArchive])
            case .crcMismatch:
                return Built(archive: try P.rawArchive([
                    P.RawEntry("manifest.json", manifest),
                    with(P.RawEntry("assets/preview.png", preview)) { $0.crc = Data(preview).crc32(checksum: 0) ^ 1 },
                ]), errors: [.corruptArchive])
            case .declaredSizeMismatch:
                return Built(archive: try P.rawArchive([
                    P.RawEntry("manifest.json", manifest),
                    with(P.RawEntry("assets/preview.png", preview)) { $0.uncompressedSize = UInt32(preview.count + 1) },
                ]), errors: [.corruptArchive])
            case .truncatedDeflateData:
                let compressed = try InflaterTests.appleDeflate(preview)
                return Built(archive: try P.rawArchive([
                    P.RawEntry("manifest.json", manifest),
                    with(P.RawEntry("assets/preview.png", preview)) { $0.compressed = Array(compressed.prefix(compressed.count / 2)) },
                ]), errors: [.corruptArchive])
            case .entryDataOverlapsCentralDirectory:
                let compressed = try InflaterTests.appleDeflate(preview)
                return Built(archive: try P.rawArchive([
                    P.RawEntry("manifest.json", manifest),
                    with(P.RawEntry("assets/preview.png", preview)) { $0.compressedSize = UInt32(compressed.count + 10) },
                ]), errors: [.corruptArchive])
            case .invalidUTF8Name:
                return Built(archive: try raw([with(P.RawEntry("x", preview)) { $0.name = Array("assets/".utf8) + [0xFF] + Array(".png".utf8) }]),
                             errors: [.corruptArchive])
            case .cp437FileName:
                // 没有 UTF-8 标志的文件名按 CP437 解码：0x82 是 é
                return Built(archive: try P.rawArchive([
                    P.RawEntry("manifest.json", P.manifest(preview: "assets/caf\u{E9}.png")),
                    with(P.RawEntry("x", preview)) {
                        $0.name = Array("assets/caf".utf8) + [0x82] + Array(".png".utf8)
                        $0.flags = 0
                    },
                ]))
            case .prependedDataAndComment:
                return Built(archive: try raw(prefix: Array("#!/bin/sh\nexit 0\n".utf8) + [UInt8](repeating: 0x20, count: 1000), comment: Array("comment".utf8)))
            case .zip64EndRecord:
                return Built(archive: try raw(zip64: true))
            case .storedEntries:
                return Built(archive: try P.rawArchive([P.RawEntry("manifest.json", manifest, method: 0), P.RawEntry("assets/preview.png", preview, method: 0)]))
            case .emptyArchive:
                return Built(archive: try P.rawArchive([]), errors: [.manifestMissing])
            case .notAZip:
                return Built(archive: InflaterTests.noise(count: 4096, seed: 1), errors: [.corruptArchive])

            case .exactlyMaxEntries, .oneEntryOverMax:
                let total = self == .exactlyMaxEntries ? ThemePackageInspector.maxEntries : ThemePackageInspector.maxEntries + 1
                let noise = (0..<(total - 2)).map { P.RawEntry(String(format: "__MACOSX/noise-%03d", $0), Array("x".utf8), method: 0) }
                return Built(archive: try raw(noise), errors: self == .oneEntryOverMax ? [.tooManyEntries] : [])
            case .zipBombThresholdIsExclusive, .zipBombJustOverThreshold:
                // 被忽略的条目同样解压：全 0 的数据压缩比远超 100:1，展开超过 1 MB（不含等于）才算 zip bomb
                let size = ThemePackageInspector.zipBombMinimumBytes + (self == .zipBombJustOverThreshold ? 1 : 0)
                return Built(archive: try raw([P.RawEntry("__MACOSX/padding", [UInt8](repeating: 0, count: size))]),
                             errors: self == .zipBombJustOverThreshold ? [.zipBomb] : [])
            }
        }
    }

    @Test(arguments: Case.allCases)
    func matchesThemekit(_ testCase: Case) throws {
        let built = try testCase.build()
        P.dumpForPython(built.archive, name: testCase.rawValue)
        let diagnosis = ThemePackageInspector.diagnose(archive: built.archive, appVersion: P.appVersion)
        #expect(diagnosis.errorCodes == built.errors, "\(diagnosis.errors)")
        #expect(diagnosis.warningCodes == built.warnings)

        // 公开入口抛出的就是完整检查的第一个错误；通过时 manifest 与引用的图片都已写好
        let temporary = try P.TemporaryDirectory()
        let url = try temporary.write(built.archive)
        let staging = temporary.url.appending(path: "staging", directoryHint: .isDirectory)
        switch Result(catching: { () throws(ThemeImportError) in
            try ThemePackageInspector.inspect(packageAt: url, appVersion: P.appVersion, stagingDirectory: staging)
        }) {
        case .success(let package):
            #expect(built.errors.isEmpty)
            let staged = try P.filesUnder(package.rootDirectory)
            #expect(Set(staged.keys) == Set(package.files.map(\.path)))
            for path in package.manifest.assets.packageFiles.values {
                #expect(staged[path] != nil)
            }
        case .failure(let error):
            #expect(error == diagnosis.errors.first)
            #expect(!FileManager.default.fileExists(atPath: staging.path(percentEncoded: false)))
        }
    }

    @Test func wrapperFolderAndIgnoredEntriesAreReported() throws {
        let temporary = try P.TemporaryDirectory()
        let url = try temporary.write(try Case.wrappedFolderWithMacOSNoise.build().archive)
        let package = try ThemePackageInspector.inspect(packageAt: url, appVersion: P.appVersion, stagingDirectory: temporary.url.appending(path: "staging"))
        #expect(package.wrapperFolder == "MyTheme")
        #expect(package.entryCount == 9)
        #expect(Set(package.ignoredEntries) == [
            "MyTheme/.DS_Store", "MyTheme/assets/.DS_Store", "__MACOSX/",
            "__MACOSX/MyTheme/._manifest.json", "__MACOSX/MyTheme/assets/._preview.png",
        ])
        #expect(package.files.map(\.path) == ["manifest.json", "assets/preview.png"])
        #expect(P.contents(of: package.rootDirectory) == ["assets", "manifest.json"])
        #expect(P.contents(of: package.rootDirectory.appending(path: "assets")) == ["preview.png"])
        #expect(package.files.last?.image == ThemePackageImage(format: .png, width: 36, height: 78))
    }

    @Test func imageFormatsAndSizesAreReported() throws {
        let temporary = try P.TemporaryDirectory()
        let url = try temporary.write(try Case.jpegAndHEICImages.build().archive)
        let package = try ThemePackageInspector.inspect(packageAt: url, appVersion: P.appVersion, stagingDirectory: temporary.url)
        let images = Dictionary(uniqueKeysWithValues: package.files.compactMap { file in file.image.map { (file.path, $0) } })
        #expect(images["assets/photo.jpg"] == ThemePackageImage(format: .jpeg, width: 64, height: 48))
        #expect(images["assets/preview.png"] == ThemePackageImage(format: .png, width: 36, height: 78))
        if images.count == 3 {
            #expect(images["assets/photo.heic"] == ThemePackageImage(format: .heic, width: 48, height: 32))
        }
    }

    /// 只差 Unicode 规范化形式的两个文件名：themekit（casefold，不做规范化）不认为重名；
    /// 但 APFS 不区分规范化形式，写盘时会撞在一起——这时拒绝导入并清理，不能让后写的覆盖先写的。
    @Test func namesCollidingOnTheFileSystemAreRejected() throws {
        let other = try #require(P.image(width: 8, height: 8))
        let archive = try P.rawArchive([
            P.RawEntry("manifest.json", P.manifest()),
            P.RawEntry("assets/preview.png", P.previewPNG),
            P.RawEntry("assets/caf\u{E9}.png", P.previewPNG),
            P.RawEntry("assets/cafe\u{301}.png", other),
        ])
        #expect(ThemePackageInspector.diagnose(archive: archive, appVersion: P.appVersion).errors.isEmpty)

        let temporary = try P.TemporaryDirectory()
        let probe = temporary.url.appending(path: "probe", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: probe, withIntermediateDirectories: true)
        try Data().write(to: probe.appending(component: "caf\u{E9}"))
        let collides = FileManager.default.fileExists(atPath: probe.appending(component: "cafe\u{301}").path(percentEncoded: false))

        let staging = temporary.url.appending(path: "staging", directoryHint: .isDirectory)
        let url = try temporary.write(archive)
        switch Result(catching: { () throws(ThemeImportError) in
            try ThemePackageInspector.inspect(packageAt: url, appVersion: P.appVersion, stagingDirectory: staging)
        }) {
        case .success(let package):
            #expect(!collides)
            #expect(package.files.count == 4)
        case .failure(let error):
            #expect(collides)
            #expect(error.code == .unsafePath)
            #expect(!FileManager.default.fileExists(atPath: staging.path(percentEncoded: false)))
        }
    }

    @Test func pythonCaseFoldEquivalence() {
        let key = ThemePackageRules.caseFoldKey
        #expect(key("Assets/BG.PNG") == key("assets/bg.png"))
        #expect(key("STRASSE.png") == key("straße.png"))  // ß → ss
        #expect(key("\u{13A0}.png") == key("\u{AB70}.png"))  // 切罗基字母
        #expect(key("\u{1C80}.png") == key("\u{0412}.png"))  // ᲀ 与 В
        #expect(key("caf\u{E9}.png") != key("cafe\u{301}.png"))  // 不做规范化
        #expect(key("\u{212A}") == key("k"))  // 开尔文符号
    }
}

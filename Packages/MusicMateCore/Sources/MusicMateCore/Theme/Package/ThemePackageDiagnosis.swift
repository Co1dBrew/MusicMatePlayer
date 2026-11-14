import Foundation
import ZIPFoundation

/// 一次包级检查的完整结果，与 tools/themekit.py 的报告逐项对应（错误按 themekit 的记录顺序排列）。
/// `ThemePackageInspector.inspect` 只取第一个错误；测试用它与 Python 的错误码 / 警告码集合核对。
struct ThemePackageDiagnosis: Sendable {
    struct File: Sendable {
        /// 相对主题根目录的路径，例如 `manifest.json`、`assets/background.webp`。
        var path: String
        var data: Data
        var image: ThemePackageImage?
    }

    var errors: [ThemeImportError] = []
    /// App 会报的警告：manifest 层面 + 对比度回退（themekit 的“仅工具”警告不在这里）。
    var warnings: [ThemeWarning] = []
    var archiveBytes = 0
    var entryCount = 0
    /// 实际解出的字节数（含被忽略的 __MACOSX/、.DS_Store）。
    var expandedBytes = 0
    /// 主题根目录在包内的前缀："" 或 "外层文件夹/"；还没确定或找不到 manifest 时为 nil。
    var rootPrefix: String?
    var ignoredEntries: [String] = []
    /// 允许的文件：manifest.json 在前，assets/ 下的图片按路径（Unicode 标量）排序。
    var files: [File] = []
    var manifestDiagnosis: ManifestDiagnosis?

    var errorCodes: Set<ThemeErrorCode> { Set(errors.map(\.code)) }
    var warningCodes: Set<ThemeWarningCode> { Set(warnings.map(\.code)) }
    /// 没有任何错误时才有。
    var manifest: ThemeManifest? { errors.isEmpty ? manifestDiagnosis?.manifest : nil }
}

extension ThemePackageInspector {
    /// 读文件并检查。超过 20 MB 时只看文件大小，不读内容。
    static func diagnose(
        packageAt url: URL,
        appVersion: SemanticVersion,
        stopAtFirstError: Bool = false
    ) -> ThemePackageDiagnosis {
        var checker = PackageChecker(appVersion: appVersion, stopAtFirstError: stopAtFirstError)
        if let bytes = checker.readArchiveFile(url) {
            checker.run(bytes)
        }
        return checker.result
    }

    /// 检查内存里的压缩包字节。
    static func diagnose(
        archive bytes: [UInt8],
        appVersion: SemanticVersion,
        stopAtFirstError: Bool = false
    ) -> ThemePackageDiagnosis {
        var checker = PackageChecker(appVersion: appVersion, stopAtFirstError: stopAtFirstError)
        checker.run(bytes)
        return checker.result
    }
}

// MARK: - 检查流程

/// 依次执行 themekit 的 `_read_archive` → `_resolve_layout` → `_check_images` → `_check_theme`。
/// 结构性问题（损坏、条目过多、zip bomb、展开过大）立即停止；路径、符号链接、加密等逐条记录后继续。
/// `stopAtFirstError` 时记下第一个错误就停（结果的第一个错误与完整检查相同）。
private struct PackageChecker {
    let appVersion: SemanticVersion
    let stopAtFirstError: Bool
    var result = ThemePackageDiagnosis()

    init(appVersion: SemanticVersion, stopAtFirstError: Bool) {
        self.appVersion = appVersion
        self.stopAtFirstError = stopAtFirstError
    }

    private struct Entry {
        var record: ZipEntryRecord
        var ignored: Bool
        var flagged = false
        var dataStart = 0
        /// 解出的内容（被忽略的条目不保留）。
        var data: Data?
    }

    private var shouldStop: Bool { stopAtFirstError && !result.errors.isEmpty }

    private mutating func error(_ code: ThemeErrorCode, _ detail: String) {
        result.errors.append(ThemeImportError(code: code, detail: detail))
    }

    // MARK: 读文件

    mutating func readArchiveFile(_ packageURL: URL) -> [UInt8]? {
        // 与 Python 的 getsize / open 一样跟随符号链接（这里检查的是用户选中的包文件本身，不是包里的条目）
        let url = packageURL.resolvingSymlinksInPath()
        let limit = ThemePackageInspector.maxArchiveBytes
        let size: Int
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, let fileSize = values.fileSize else {
                error(.corruptArchive, "“\(url.lastPathComponent)”不是普通文件，无法作为主题包读取。")
                return nil
            }
            size = fileSize
        } catch {
            self.error(.corruptArchive, "无法读取“\(url.lastPathComponent)”：\(error.localizedDescription)")
            return nil
        }
        if size > limit {
            result.archiveBytes = size
            error(.archiveTooLarge, "压缩包有 \(ThemeManifestParser.formatBytes(size))，超过上限 20 MB。")
            return nil
        }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            // 多读 1 字节：文件在检查大小之后变大也能发现
            let data = try handle.read(upToCount: limit + 1) ?? Data()
            if data.count > limit {
                result.archiveBytes = data.count
                error(.archiveTooLarge, "压缩包超过上限 20 MB。")
                return nil
            }
            return [UInt8](data)
        } catch {
            self.error(.corruptArchive, "无法读取“\(url.lastPathComponent)”：\(error.localizedDescription)")
            return nil
        }
    }

    mutating func run(_ bytes: [UInt8]) {
        result.archiveBytes = bytes.count
        if bytes.count > ThemePackageInspector.maxArchiveBytes {
            error(.archiveTooLarge, "压缩包有 \(ThemeManifestParser.formatBytes(bytes.count))，超过上限 20 MB。")
            return
        }
        guard let entries = readArchive(bytes), !shouldStop else { return }
        guard let layout = resolveLayout(entries), !shouldStop else { return }
        var files = layout.files
        checkImages(&files)
        guard !shouldStop else { return }
        if let manifest = files.first(where: { $0.path.utf8.elementsEqual("manifest.json".utf8) }) {
            checkManifest(manifest.data, present: layout.present)
        }
        result.files = files
    }

    // MARK: _read_archive

    private mutating func readArchive(_ blob: [UInt8]) -> [Entry]? {
        let directory: ZipCentralDirectory
        do throws(ZipFormatError) {
            directory = try ZipCentralDirectory.read(blob)
        } catch {
            self.error(.corruptArchive, "无法解析 ZIP 结构（\(error.message)）。文件可能被截断，或者根本不是 ZIP。")
            return nil
        }
        result.entryCount = directory.entries.count
        if directory.entries.count > ThemePackageInspector.maxEntries {
            error(
                .tooManyEntries,
                "压缩包有 \(directory.entries.count) 个条目，超过上限 \(ThemePackageInspector.maxEntries)（目录条目、__MACOSX/、.DS_Store 也计入）。"
            )
            return nil
        }

        // 逐条：路径、符号链接、加密、不区分大小写的重名
        var entries: [Entry] = []
        var seen: [[UInt8]: String] = [:]
        for record in directory.entries {
            var entry = Entry(record: record, ignored: ThemePackageRules.isIgnoredPath(record.name))
            let shown = ThemePackageRules.printable(record.name)
            if let problem = ThemePathRules.entryPathProblem(record.name) {
                error(.unsafePath, "条目“\(shown)”\(problem)。")
                entry.flagged = true
            }
            if record.isSymlink {
                error(.symlinkNotAllowed, "条目“\(shown)”是符号链接。")
                entry.flagged = true
            }
            if record.isEncrypted {
                error(.encryptedEntry, "条目“\(shown)”已加密，主题包不能加密。")
                entry.flagged = true
            }
            let key = ThemePackageRules.caseFoldKey(record.name)
            if let first = seen[key] {
                error(.unsafePath, "条目“\(shown)”与“\(ThemePackageRules.printable(first))”重名（不区分大小写），解压时会互相覆盖。")
                entry.flagged = true
            } else {
                seen[key] = record.name
            }
            if shouldStop {
                return nil
            }
            entries.append(entry)
        }

        // 本地文件头：名称与压缩方法和中央目录一致、数据不越界、数据区互不重叠
        var spans: [(start: Int, end: Int, name: String)] = []
        for index in entries.indices {
            let record = entries[index].record
            let shown = ThemePackageRules.printable(record.name)
            let offset = record.localHeaderOffset
            guard offset >= 0, offset <= blob.count - ZipCentralDirectory.localHeaderSize else {
                error(.corruptArchive, "条目“\(shown)”的本地文件头位置越界。")
                return nil
            }
            guard blob[offset..<(offset + 4)].elementsEqual(ZipCentralDirectory.localHeaderSignature) else {
                error(.corruptArchive, "条目“\(shown)”的本地文件头签名错误。")
                return nil
            }
            let method = blob.u16(at: offset + 8)
            let nameLength = Int(blob.u16(at: offset + 26))
            let extraLength = Int(blob.u16(at: offset + 28))
            let nameStart = offset + ZipCentralDirectory.localHeaderSize
            let localName = blob[nameStart..<min(nameStart + nameLength, blob.count)]
            guard localName.elementsEqual(record.nameBytes), method == record.method else {
                error(.corruptArchive, "条目“\(shown)”的本地文件头与中央目录不一致。")
                return nil
            }
            let dataStart = nameStart + nameLength + extraLength
            let end = dataStart.addingSaturating(record.compressedSize)
            guard end <= blob.count else {
                error(.corruptArchive, "条目“\(shown)”的数据超出文件末尾（文件可能被截断）。")
                return nil
            }
            entries[index].dataStart = dataStart
            spans.append((offset, end, record.name))
        }
        // 与 Python 对 (偏移, 结尾, 文件名) 元组排序相同
        spans.sort { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            if lhs.end != rhs.end { return lhs.end < rhs.end }
            return lhs.name.unicodeScalars.lexicographicallyPrecedes(rhs.name.unicodeScalars)
        }
        for (first, second) in zip(spans, spans.dropFirst()) where second.start < first.end {
            error(.zipBomb, "条目“\(ThemePackageRules.printable(first.name))”与“\(ThemePackageRules.printable(second.name))”的数据区重叠（重叠式 zip bomb）。")
            return nil
        }
        if let last = spans.last, last.end > directory.start {
            error(.corruptArchive, "条目数据与中央目录重叠。")
            return nil
        }

        // 按实际解出的字节计数（不信头部声明的大小）
        var total = 0
        for index in entries.indices where !entries[index].flagged && !entries[index].record.isDirectory {
            let record = entries[index].record
            let shown = ThemePackageRules.printable(record.name)
            let start = entries[index].dataStart
            let range = start..<(start + record.compressedSize)
            let data: Data
            switch record.method {
            case 0:
                if total + record.compressedSize > ThemePackageInspector.maxExpandedBytes {
                    error(.expandedTooLarge, "展开到“\(shown)”时累计超过 60 MB。")
                    return nil
                }
                data = Data(blob[range])
            case 8:
                switch Self.inflateLimited(blob, range, budget: ThemePackageInspector.maxExpandedBytes - total) {
                case .bomb(let produced):
                    error(
                        .zipBomb,
                        "条目“\(shown)”压缩后只有 \(ThemeManifestParser.formatBytes(record.compressedSize))，展开已超过 \(ThemeManifestParser.formatBytes(produced))（压缩比 > \(ThemePackageInspector.zipBombRatio):1 且展开 > 1 MB）。"
                    )
                    return nil
                case .overBudget:
                    error(.expandedTooLarge, "展开到“\(shown)”时累计超过 60 MB（按实际解出的字节计）。")
                    return nil
                case .corrupt(let reason):
                    error(.corruptArchive, "条目“\(shown)”：\(reason)。")
                    return nil
                case .ok(let inflated):
                    data = inflated
                }
            default:
                error(.corruptArchive, "条目“\(shown)”使用了不支持的压缩方法 \(record.method)（只支持 stored / deflate）。")
                return nil
            }
            guard UInt64(data.count) == record.uncompressedSize else {
                error(.corruptArchive, "条目“\(shown)”实际解出 \(data.count) 字节，与头部声明的 \(record.uncompressedSize) 字节不一致。")
                return nil
            }
            guard data.crc32(checksum: 0) == record.crc32 else {
                error(.corruptArchive, "条目“\(shown)”CRC 校验失败。")
                return nil
            }
            total += data.count
            entries[index].data = entries[index].ignored ? nil : data
        }
        result.expandedBytes = total
        return entries
    }

    private enum InflateVerdict {
        case ok(Data)
        case bomb(produced: Int)
        case overBudget
        case corrupt(String)
    }

    /// 对应 themekit 的 `_inflate_limited`：每交出一块就先查 zip bomb（> max(1 MB, 100 × 压缩大小)），再查总预算。
    private static func inflateLimited(_ blob: [UInt8], _ range: Range<Int>, budget: Int) -> InflateVerdict {
        let bombThreshold = max(ThemePackageInspector.zipBombMinimumBytes, ThemePackageInspector.zipBombRatio * max(range.count, 1))
        var output = Data()
        var verdict: InflateVerdict?
        let outcome = blob.withUnsafeBytes { raw in
            Result { () throws(Inflater.Failure) -> Inflater.Outcome in
                try Inflater.inflate(UnsafeRawBufferPointer(rebasing: raw[range])) { chunk in
                    output.append(chunk.assumingMemoryBound(to: UInt8.self))
                    if output.count > bombThreshold {
                        verdict = .bomb(produced: output.count)
                        return false
                    }
                    if output.count > budget {
                        verdict = .overBudget
                        return false
                    }
                    return true
                }
            }
        }
        if let verdict {
            return verdict
        }
        switch outcome {
        case .success: return .ok(output)
        case .failure(.truncated): return .corrupt("deflate 数据流不完整（文件可能被截断）")
        case .failure(.corrupt(let message)): return .corrupt("deflate 数据解压失败（\(message)）")
        }
    }

    // MARK: _resolve_layout

    private struct Layout {
        var files: [ThemePackageDiagnosis.File]
        /// 主题根目录内全部文件的相对路径（UTF-8 字节，按标量精确比较），含被拒绝的文件。
        var present: Set<[UInt8]>
    }

    private mutating func resolveLayout(_ entries: [Entry]) -> Layout? {
        let live = entries.filter { !$0.ignored && !$0.flagged }
        result.ignoredEntries = entries.filter(\.ignored).map(\.record.name)
        let fileNames = Set(live.filter { !$0.record.isDirectory }.map { Array($0.record.name.utf8) })
        var root: [UInt8]?
        if fileNames.contains(Array("manifest.json".utf8)) {
            root = []
        } else {
            let tops = Set(live.map { Array($0.record.name.utf8.split(separator: UInt8(ascii: "/"), maxSplits: 1, omittingEmptySubsequences: false)[0]) })
            if tops.count == 1, let top = tops.first, fileNames.contains(top + Array("/manifest.json".utf8)) {
                root = top + [UInt8(ascii: "/")]
            }
        }
        guard let root else {
            error(.manifestMissing, "找不到 manifest.json：它必须在包的根目录，或者在唯一的外层文件夹里（例如 Noir/manifest.json）。")
            return nil
        }
        let rootText = String(decoding: root, as: UTF8.self)
        result.rootPrefix = rootText

        var files: [ThemePackageDiagnosis.File] = []
        var present: Set<[UInt8]> = []
        let assetsPrefix = Array("assets/".utf8)
        for entry in live {
            if shouldStop {
                return nil
            }
            let name = entry.record.name
            let utf8 = Array(name.utf8)
            if !root.isEmpty && !utf8.starts(with: root) {
                error(.disallowedFile, "“\(name)”在主题根目录“\(rootText)”之外。")
                continue
            }
            let relative = Array(utf8.dropFirst(root.count))
            let path = String(decoding: relative, as: UTF8.self)
            if entry.record.isDirectory {
                if relative.isEmpty || relative.starts(with: assetsPrefix) {
                    continue
                }
                error(.disallowedFile, "目录“\(name)”不允许：包里只能有 manifest.json 和 assets/。")
                continue
            }
            present.insert(relative)
            let data = entry.data ?? Data()
            let bytes = [UInt8](data)
            if let kind = ThemePackageRules.executableKind(relative, bytes) {
                error(.disallowedFile, "“\(name)”是\(kind)，主题包不允许包含任何代码。")
                continue
            }
            if relative.elementsEqual("manifest.json".utf8) {
                files.append(ThemePackageDiagnosis.File(path: path, data: data))
                continue
            }
            if !relative.starts(with: assetsPrefix) {
                error(.disallowedFile, "“\(name)”位置不对：根目录只能有 manifest.json，图片放在 assets/ 下。")
                continue
            }
            if ThemeImageInspector.sniff(bytes) == nil {
                let baseName = relative.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).last ?? []
                let hint = baseName.starts(with: "._".utf8) ? "（这是 macOS 资源分叉文件，请删除或用 package_theme.py 打包）" : ""
                error(.disallowedFile, "“\(name)”不是 PNG / JPEG / WebP / HEIC 图片（按文件头识别，不看扩展名）\(hint)。")
                continue
            }
            files.append(ThemePackageDiagnosis.File(path: path, data: data))
        }
        files.sort { lhs, rhs in
            let lhsManifest = lhs.path.utf8.elementsEqual("manifest.json".utf8)
            let rhsManifest = rhs.path.utf8.elementsEqual("manifest.json".utf8)
            if lhsManifest != rhsManifest { return lhsManifest }
            return lhs.path.utf8.lexicographicallyPrecedes(rhs.path.utf8)
        }
        return Layout(files: files, present: present)
    }

    // MARK: _check_images（assets/ 下每张图都查，不论 manifest 是否引用）

    private mutating func checkImages(_ files: inout [ThemePackageDiagnosis.File]) {
        let limit = ThemePackageInspector.maxImagePixelSide
        for index in files.indices where !files[index].path.utf8.elementsEqual("manifest.json".utf8) {
            if shouldStop {
                return
            }
            let path = files[index].path
            let bytes = [UInt8](files[index].data)
            guard let format = ThemeImageInspector.sniff(bytes) else { continue }
            let size: (width: Int, height: Int)
            do throws(ThemeImageInspector.HeaderError) {
                size = try ThemeImageInspector.headerDimensions(bytes, format: format)
            } catch {
                self.error(.assetInvalidImage, "“\(path)”看起来是 \(format.displayName)，但文件头损坏：\(error.message)。")
                continue
            }
            files[index].image = ThemePackageImage(format: format, width: size.width, height: size.height)
            if size.width > limit || size.height > limit {
                error(.assetTooLarge, "“\(path)”尺寸 \(size.width)×\(size.height)，超过上限 4096×4096 像素。")
                continue
            }
            switch ThemeImageInspector.decodeCheck(bytes, data: files[index].data, format: format, size: size) {
            case .ok:
                break
            case .invalid(let problem):
                error(.assetInvalidImage, "“\(path)”：\(problem)。")
            case .tooLarge(let width, let height):
                error(.assetTooLarge, "“\(path)”里有一帧尺寸 \(width)×\(height)，超过上限 4096×4096 像素。")
            }
        }
    }

    // MARK: _check_theme（manifest 校验与可读性由 ThemeManifestParser.diagnose 完成，这里补资源是否存在）

    private mutating func checkManifest(_ data: Data, present: Set<[UInt8]>) {
        let diagnosis = ThemeManifestParser.diagnose(data, appVersion: appVersion)
        result.manifestDiagnosis = diagnosis
        result.errors += diagnosis.errors
        result.warnings += diagnosis.warnings
        guard diagnosis.checkedAsV1 else { return }
        let referenced = diagnosis.assets.packageFiles
        for slot in ThemeAssetSlot.allCases {
            guard let path = referenced[slot], !present.contains(Array(path.utf8)) else { continue }
            error(.assetMissing, "assets.\(slot.rawValue) 引用的 “\(path)” 在包内不存在（路径区分大小写）。")
        }
    }

}

// MARK: - 规则小工具

/// 包内路径与文件类型的规则（与 themekit 相同）。
enum ThemePackageRules {
    /// `__MACOSX/` 下的任何内容与 `.DS_Store`：不参与内容检查，但计入条目数与展开大小。
    static func isIgnoredPath(_ name: String) -> Bool {
        let segments = name.utf8.split(separator: UInt8(ascii: "/"))
        guard let last = segments.last else { return false }
        return segments.contains { $0.elementsEqual("__MACOSX".utf8) } || last.elementsEqual(".DS_Store".utf8)
    }

    /// 控制字符显示成 \xNN（同 themekit 的 `_printable`）。
    static func printable(_ name: String) -> String {
        var text = ""
        for scalar in name.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                text += "\\x" + String(format: "%02x", scalar.value)
            } else {
                text.unicodeScalars.append(scalar)
            }
        }
        return text
    }

    /// 与 Python `str.casefold()` 等价的比较键（按 Unicode 标量，不做规范化）。
    ///
    /// Foundation 的大小写折叠与 casefold 只差两处：切罗基字母折叠方向相反（等价类相同，不影响比较），
    /// 以及 U+1C80–U+1C88 这 9 个古斯拉夫西里尔字母变体 casefold 会折叠、Foundation 不会，这里补上。
    static func caseFoldKey(_ name: String) -> [UInt8] {
        var scalars = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            if scalar.isASCII {
                let value = scalar.value
                scalars.append((0x41...0x5A).contains(value) ? Unicode.Scalar(value + 0x20)! : scalar)
            } else if let mapped = cyrillicCaseFolding[scalar.value] {
                scalars.append(Unicode.Scalar(mapped)!)
            } else {
                scalars.append(contentsOf: String(scalar).folding(options: [.caseInsensitive], locale: nil).unicodeScalars)
            }
        }
        return Array(String(scalars).utf8)
    }

    private static let cyrillicCaseFolding: [UInt32: UInt32] = [
        0x1C80: 0x0432, 0x1C81: 0x0434, 0x1C82: 0x043E, 0x1C83: 0x0441, 0x1C84: 0x0442,
        0x1C85: 0x0442, 0x1C86: 0x044A, 0x1C87: 0x0463, 0x1C88: 0xA64B,
    ]

    /// 一看扩展名就拒绝的脚本 / 可执行类型（不论放在哪里），与 themekit 的 SCRIPT_EXTENSIONS 相同。
    private static let scriptExtensions: Set<[UInt8]> = Set([
        ".js", ".mjs", ".cjs", ".jsx", ".ts", ".tsx", ".swift", ".py", ".pyc", ".pyo", ".sh", ".bash",
        ".zsh", ".fish", ".command", ".tool", ".rb", ".pl", ".php", ".lua", ".tcl", ".applescript",
        ".scpt", ".scptd", ".vbs", ".ps1", ".bat", ".cmd", ".exe", ".dll", ".dylib", ".so", ".bundle",
        ".app", ".framework", ".jar", ".class", ".wasm", ".bin", ".o", ".a", ".metallib", ".html",
        ".htm", ".xhtml", ".svg",
    ].map { Array($0.utf8) })

    /// 文件头特征（EXEC_MAGIC）。
    private static let executableMagic: [(magic: [UInt8], label: String)] = [
        ([0xCF, 0xFA, 0xED, 0xFE], "Mach-O 可执行文件"),
        ([0xCE, 0xFA, 0xED, 0xFE], "Mach-O 可执行文件"),
        ([0xFE, 0xED, 0xFA, 0xCF], "Mach-O 可执行文件"),
        ([0xFE, 0xED, 0xFA, 0xCE], "Mach-O 可执行文件"),
        ([0xCA, 0xFE, 0xBA, 0xBE], "Mach-O 通用二进制或 Java class"),
        ([0xBE, 0xBA, 0xFE, 0xCA], "Mach-O 通用二进制"),
        ([0x7F, 0x45, 0x4C, 0x46], "ELF 可执行文件"),
        ([0x4D, 0x5A], "Windows 可执行文件"),
        ([0x23, 0x21], "脚本（#! 开头）"),
        ([0x00, 0x61, 0x73, 0x6D], "WebAssembly 模块"),
        ([0x64, 0x65, 0x78, 0x0A], "DEX 字节码"),
    ]

    /// 对应 `_exec_kind`：扩展名按 `os.path.splitext(...)[1].lower()` 取（文件名开头的点不算扩展名）。
    static func executableKind(_ relativePath: [UInt8], _ data: [UInt8]) -> String? {
        let slash = relativePath.lastIndex(of: UInt8(ascii: "/")).map { $0 + 1 } ?? 0
        if let dot = relativePath.lastIndex(of: UInt8(ascii: ".")), dot > slash,
           relativePath[slash..<dot].contains(where: { $0 != UInt8(ascii: ".") }) {
            let suffix = String(decoding: relativePath[dot...], as: UTF8.self)
            let lowered = Array(suffix.lowercased().utf8)
            if scriptExtensions.contains(lowered) {
                return "脚本 / 可执行类型（\(String(decoding: lowered, as: UTF8.self))）"
            }
        }
        if !data.isEmpty, let match = executableMagic.first(where: { data.starts(with: $0.magic) }) {
            return match.label
        }
        return nil
    }
}

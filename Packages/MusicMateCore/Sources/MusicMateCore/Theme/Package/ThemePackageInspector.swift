import Foundation

/// 包里的一个文件（已写入暂存目录）。
public struct ThemePackageFile: Sendable, Hashable {
    /// 相对主题根目录的路径，例如 `manifest.json`、`assets/background.webp`。
    public var path: String
    public var byteCount: Int
    /// 图片的格式与像素尺寸（manifest.json 为 nil）。
    public var image: ThemePackageImage?

    public init(path: String, byteCount: Int, image: ThemePackageImage? = nil) {
        self.path = path
        self.byteCount = byteCount
        self.image = image
    }
}

/// 通过全部检查、已写入暂存目录的主题包。
public struct InspectedThemePackage: Sendable, Hashable {
    /// 解析后的 manifest（对比度回退之前，与包里写的一致）。
    public var manifest: ThemeManifest
    /// 可读性检查：`readability.manifest` 是回退后的 manifest，`readability.fallbacks` 是每一次回退。
    public var readability: ReadabilityReport
    /// 全部警告：manifest 层面（未知字段、钳制、未知布局 / 图标等）+ 对比度回退，顺序与文案同 themekit；
    /// 不含“仅工具”警告。
    public var warnings: [ThemeWarning]
    /// 暂存目录里新建的主题根目录（`<暂存目录>/<UUID>/`），直接包含 manifest.json 与 assets/（外层文件夹已去掉）。
    public var rootDirectory: URL
    /// 写入的文件：manifest.json 在前，其余按路径排序。
    public var files: [ThemePackageFile]
    /// 写入的总字节数（files 的大小之和）。
    public var totalBytes: Int
    /// 压缩包大小。
    public var archiveBytes: Int
    /// 中央目录里的条目数（含目录条目和被忽略的条目）。
    public var entryCount: Int
    /// 实际解出的总字节数（含被忽略的条目）。
    public var expandedBytes: Int
    /// 包外面套的那层文件夹名；没有则为 nil。
    public var wrapperFolder: String?
    /// 被忽略的系统条目（`__MACOSX/` 下的内容与 `.DS_Store`），包内原始路径。
    public var ignoredEntries: [String]

    /// App 渲染用的 manifest（对比度回退之后）。
    public var renderManifest: ThemeManifest { readability.manifest }
}

/// 主题包（.mtheme，实为 ZIP）导入的第一步：安全解包与包级校验（PRD FR-TH-02、12.3）。
///
/// 规则与 tools/themekit.py 一致（同样的包得到同样的错误码与 App 会报的警告码），检查顺序：
/// 1. 压缩包 > 20 MB 只看文件大小就拒绝；
/// 2. 读中央目录（自带只读解析器，见 `ZipCentralDirectory`）：条目 ≤ 256；逐条拒绝不安全路径、
///    只差大小写的重名、符号链接、加密条目；本地文件头的文件名字节与压缩方法要和中央目录一致；
///    数据区互相重叠视为 zip bomb；
/// 3. 在内存里逐条解压（只支持 stored / deflate），按实际解出的字节累计：单条压缩比 > 100:1 且展开 > 1 MB
///    视为 zip bomb，累计 > 60 MB 拒绝；再核对大小与 CRC；
/// 4. 包结构：根目录或唯一外层文件夹里要有 manifest.json；只允许 manifest.json 与 assets/ 下的图片；
///    `__MACOSX/` 与 `.DS_Store` 忽略；脚本、可执行文件、`._*` 等其他文件拒绝；
/// 5. assets/ 下每张图（不论是否被引用）：按文件头识别格式，尺寸 ≤ 4096×4096，内容能完整解码；
/// 6. manifest 校验（`ThemeManifestParser`）与资源引用是否存在（按 Unicode 标量精确比较，区分大小写）。
///
/// 全部检查在写盘之前完成；通过后才写入暂存目录。
public enum ThemePackageInspector {
    /// 压缩包大小上限：20 MB。
    public static let maxArchiveBytes = 20 * 1024 * 1024
    /// 实际解出的总字节上限：60 MB（含被忽略的条目）。
    public static let maxExpandedBytes = 60 * 1024 * 1024
    /// 中央目录条目上限（目录条目、`__MACOSX/`、`.DS_Store` 也计入）。
    public static let maxEntries = 256
    /// 单个条目展开后超过 max(1 MB, 100 × 压缩后大小) 视为 zip bomb。
    public static let zipBombRatio = 100
    public static let zipBombMinimumBytes = 1024 * 1024
    /// 图片宽、高上限（像素）。
    public static let maxImagePixelSide = 4096

    /// 检查 .mtheme 并把主题根目录写入暂存目录。
    ///
    /// - Parameters:
    ///   - packageURL: .mtheme 文件（调用方负责安全作用域访问）。
    ///   - appVersion: 当前 App 版本（用于 minAppVersion）。
    ///   - stagingDirectory: 暂存目录，不存在时会创建；每次导入在里面新建一个 `<UUID>` 子目录。
    /// - Returns: 解析后的 manifest、全部警告、可读性回退结果、写好的主题根目录与文件清单。
    /// - Throws: 第一个不通过的检查（错误码与 themekit 报告的第一个错误相同）。被拒绝时不写任何文件。
    ///   写暂存目录失败时也抛出并清理：文件名在本机文件系统上冲突或不被接受（例如只差 Unicode 规范化形式的
    ///   两个文件名）为 `unsafePath`；读不到压缩包、磁盘空间不足等 I/O 问题为 `corruptArchive`，detail 写明原因。
    public static func inspect(
        packageAt packageURL: URL,
        appVersion: SemanticVersion,
        stagingDirectory: URL
    ) throws(ThemeImportError) -> InspectedThemePackage {
        let diagnosis = diagnose(packageAt: packageURL, appVersion: appVersion, stopAtFirstError: true)
        if let first = diagnosis.errors.first {
            throw first
        }
        guard let manifest = diagnosis.manifest, let rootPrefix = diagnosis.rootPrefix else {
            throw ThemeImportError(code: .manifestInvalid, detail: "manifest.json 解析失败。")
        }
        let rootDirectory = try writeFiles(diagnosis.files, into: stagingDirectory)
        let files = diagnosis.files.map { ThemePackageFile(path: $0.path, byteCount: $0.data.count, image: $0.image) }
        return InspectedThemePackage(
            manifest: manifest,
            readability: ThemeValidator.checkReadability(manifest),
            warnings: diagnosis.warnings,
            rootDirectory: rootDirectory,
            files: files,
            totalBytes: files.reduce(0) { $0 + $1.byteCount },
            archiveBytes: diagnosis.archiveBytes,
            entryCount: diagnosis.entryCount,
            expandedBytes: diagnosis.expandedBytes,
            wrapperFolder: rootPrefix.isEmpty ? nil : String(rootPrefix.dropLast()),
            ignoredEntries: diagnosis.ignoredEntries
        )
    }

    // MARK: - 写入暂存目录

    /// 先写进 `.<UUID>.partial`，全部写完再改名为 `<UUID>`；任何一步失败都删掉写了一半的目录
    /// （以及为此新建的上级目录），暂存目录恢复原状。不覆盖已有文件。
    static func writeFiles(_ files: [ThemePackageDiagnosis.File], into stagingDirectory: URL) throws(ThemeImportError) -> URL {
        let fileManager = FileManager.default
        let name = UUID().uuidString
        let partial = stagingDirectory.appending(component: ".\(name).partial", directoryHint: .isDirectory)
        let final = stagingDirectory.appending(component: name, directoryHint: .isDirectory)

        // 最上层需要新建的目录：失败时连它一起删掉
        var createdTop: URL?
        var probe = stagingDirectory.standardizedFileURL
        while !fileManager.fileExists(atPath: probe.path(percentEncoded: false)) {
            createdTop = probe
            let parent = probe.deletingLastPathComponent()
            if parent.path(percentEncoded: false) == probe.path(percentEncoded: false) {
                break
            }
            probe = parent
        }

        var currentFile: String?
        do {
            try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: partial, withIntermediateDirectories: false)
            for file in files {
                currentFile = file.path
                // 按 "/" 字节拆分（不能按 Character 拆："/" 后面跟组合附加符号时会被并进同一个字符）
                let components = file.path.utf8.split(separator: UInt8(ascii: "/")).map { String(decoding: $0, as: UTF8.self) }
                guard let fileName = components.last else { continue }
                var directory = partial
                for component in components.dropLast() {
                    directory = directory.appending(component: component, directoryHint: .isDirectory)
                }
                if components.count > 1 {
                    try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                }
                try file.data.write(to: directory.appending(component: fileName, directoryHint: .notDirectory), options: .withoutOverwriting)
            }
            currentFile = nil
            try fileManager.moveItem(at: partial, to: final)
            return final
        } catch {
            try? fileManager.removeItem(at: partial)
            if let createdTop {
                try? fileManager.removeItem(at: createdTop)
            }
            throw stagingError(error, writing: currentFile)
        }
    }

    /// 写包里的文件时出现“已存在 / 名字太长 / 名字非法”：只能是包内文件名在本机文件系统上冲突或不被接受
    /// （新建的 partial 目录里原本是空的）→ unsafePath；其余（建暂存目录、磁盘空间、权限）→ corruptArchive。
    private static func stagingError(_ error: any Error, writing file: String?) -> ThemeImportError {
        let nsError = error as NSError
        var posixCode: Int32?
        if nsError.domain == NSPOSIXErrorDomain {
            posixCode = Int32(nsError.code)
        } else if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain {
            posixCode = Int32(underlying.code)
        }
        let nameCodes: Set<Int32> = [EEXIST, ENAMETOOLONG, EILSEQ, ENOTDIR, EISDIR]
        let cocoaNameCodes = [CocoaError.Code.fileWriteFileExists.rawValue, CocoaError.Code.fileWriteInvalidFileName.rawValue]
        let isNameProblem = (nsError.domain == NSCocoaErrorDomain && cocoaNameCodes.contains(nsError.code))
            || posixCode.map(nameCodes.contains) == true
        if let file, isNameProblem {
            return ThemeImportError(
                code: .unsafePath,
                detail: "“\(file)”无法安全写入：文件名与包里的其他文件在本机文件系统上冲突（例如只差 Unicode 规范化形式）或不被接受。"
            )
        }
        return ThemeImportError(code: .corruptArchive, detail: "无法写入暂存目录：\(nsError.localizedDescription)")
    }
}

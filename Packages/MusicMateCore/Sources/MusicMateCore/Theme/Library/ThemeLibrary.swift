import Foundation

/// 已导入主题的本地库（PRD FR-TH-02：冲突处理、管理、持久化）。
///
/// 目录布局（`rootDirectory` 下）：
/// - `installed/<id>/`：manifest.json + assets/ + `library-meta.json`。目录名就是主题 ID：v1 的 ID 只含 `a-z 0-9 . -`、
///   不以 `.` 开头、不超过 100 个字符，本身就是安全的文件名；不合法的 ID 一律当作不存在，不做转义。
/// - `staging/`：`ThemePackageInspector` 写入的暂存目录（每次导入一个 `<UUID>/`）；删除主题时也先改名到这里再删。
/// - `backup/<id>/`：替换时旧目录的临时备份。
///
/// 所有改动都靠同一卷内的目录改名完成，任何一步失败（含中途崩溃）都不影响已安装的主题：初始化时清空 `staging/`，
/// 并处理 `backup/` 的残留（已安装目录还在就删除备份，不在就把备份改名回去）。同一个根目录只应有一个实例。
/// 方法内部用锁串行化，可在任意线程调用；`prepareImport` 要解压和解码图片，调用方应放到后台。
public final class ThemeLibrary: @unchecked Sendable {
    /// 显示名的上限（Unicode 标量数）。
    public static let maxDisplayNameLength = 40
    static let manifestFileName = "manifest.json"
    static let metaFileName = "library-meta.json"

    public let rootDirectory: URL
    public let appVersion: SemanticVersion
    let installedRoot: URL
    let stagingRoot: URL
    let backupRoot: URL
    private let lock = NSLock()

    public init(rootDirectory: URL, appVersion: SemanticVersion) {
        self.rootDirectory = rootDirectory
        self.appVersion = appVersion
        installedRoot = rootDirectory.appending(path: "installed", directoryHint: .isDirectory)
        stagingRoot = rootDirectory.appending(path: "staging", directoryHint: .isDirectory)
        backupRoot = rootDirectory.appending(path: "backup", directoryHint: .isDirectory)
        let fileManager = FileManager.default
        for directory in [installedRoot, stagingRoot, backupRoot] {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        for name in Self.entryNames(in: backupRoot) {
            let backup = backupRoot.appending(path: name, directoryHint: .isDirectory)
            let target = installedRoot.appending(path: name, directoryHint: .isDirectory)
            if Self.exists(target) {
                try? fileManager.removeItem(at: backup)
            } else {
                try? fileManager.moveItem(at: backup, to: target)
            }
        }
        for name in Self.entryNames(in: stagingRoot) {
            try? fileManager.removeItem(at: stagingRoot.appending(path: name))
        }
    }

    /// 默认根目录：Application Support/MusicMate/Themes（不存在时创建）。
    public static func defaultRootDirectory() throws -> URL {
        let fileManager = FileManager.default
        let directory = try fileManager
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "MusicMate/Themes", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    // MARK: - 读取

    /// 全部可用的已安装主题（按导入时间、ID 排序）；损坏或与当前 App 不兼容的跳过，原因见 `scan()`。
    public func installedThemes() -> [InstalledTheme] {
        scan().themes
    }

    /// 逐个解析已安装目录：可用的放进 `themes`，其余放进 `skipped`。不抛出。
    public func scan() -> ThemeLibraryScan {
        lock.lock()
        defer { lock.unlock() }
        var themes: [InstalledTheme] = []
        var skipped: [SkippedInstalledTheme] = []
        for name in Self.entryNames(in: installedRoot).sorted() where !name.hasPrefix(".") {
            switch load(name) {
            case .success(let theme): themes.append(theme)
            case .failure(let failure): skipped.append(SkippedInstalledTheme(directoryName: name, reason: failure.reason))
            }
        }
        themes.sort { ($0.meta.importedAt, $0.id) < ($1.meta.importedAt, $1.id) }
        return ThemeLibraryScan(themes: themes, skipped: skipped)
    }

    /// 指定 ID 的已安装主题；不存在、损坏或不兼容时为 nil。
    public func theme(id: String) -> InstalledTheme? {
        lock.lock()
        defer { lock.unlock() }
        return try? load(id).get()
    }

    // MARK: - 导入

    /// 第一步：检查主题包并写入暂存目录，判断与已安装主题的冲突。被拒绝时不留下任何文件。
    /// - Parameter sourceFileName: 原始文件名（仅展示用），nil 时取 `packageURL` 的文件名。
    public func prepareImport(from packageURL: URL, sourceFileName: String? = nil) throws(ThemeImportError) -> ImportPreparation {
        let package = try ThemePackageInspector.inspect(packageAt: packageURL, appVersion: appVersion, stagingDirectory: stagingRoot)
        lock.lock()
        defer { lock.unlock() }
        let conflict: ThemeImportConflict
        if let existing = try? load(package.manifest.id).get() {
            conflict = existing.definition.manifest.version == package.manifest.version
                ? .sameVersion(existing: existing)
                : .differentVersion(existing: existing)
        } else {
            conflict = .none
        }
        return ImportPreparation(package: package, sourceFileName: sourceFileName ?? packageURL.lastPathComponent, conflict: conflict)
    }

    /// 第二步：按 `resolution` 把暂存的主题装到位，返回装好的主题。
    ///
    /// - `install`：同 ID 已有可用主题时抛 `alreadyInstalled`（暂存保留，可改选别的方式或 `discard`）；
    ///   同 ID 的目录已损坏（列表里看不到）时直接替换。
    /// - `replace`：覆盖同 ID 的主题。
    /// - `saveAsCopy`：改用新 ID（manifest.json 里的 id 一并改写），显示名加“（副本）”。
    ///
    /// 暂存目录原子改名到位；替换时旧目录先改名备份，新目录到位后删除备份，失败则还原。
    /// 开始改动暂存目录之后的失败会删掉暂存（需要重新导入），已安装的主题不受影响。
    @discardableResult
    public func commit(_ preparation: ImportPreparation, resolution: ThemeImportResolution) throws(ThemeLibraryError) -> InstalledTheme {
        lock.lock()
        defer { lock.unlock() }
        let staged = preparation.stagedDirectory
        guard isStaged(staged) else {
            throw ThemeLibraryError.preparationUnavailable
        }
        var copy: (id: String, displayName: String)?
        switch resolution {
        case .install:
            if let existing = try? load(preparation.manifest.id).get() {
                throw ThemeLibraryError.alreadyInstalled(id: existing.id)
            }
        case .replace:
            break
        case .saveAsCopy:
            copy = try nextCopy(of: preparation.manifest)
        }
        do throws(ThemeLibraryError) {
            var manifest = preparation.manifest
            if let copy {
                manifest = try rewriteManifestID(in: staged, to: copy.id)
            }
            let meta = ThemeLibraryMeta(
                displayName: copy?.displayName,
                importedAt: Date(),
                sourceFileName: preparation.sourceFileName,
                version: manifest.version.description
            )
            try writeMeta(meta, in: staged)
            guard let target = themeDirectory(forID: manifest.id) else {
                throw ThemeLibraryError.fileSystem("主题 ID 不能用作目录名：\(manifest.id)")
            }
            try moveIntoPlace(staged, target: target)
            if case .success(let theme) = load(manifest.id) {
                return theme
            }
            return makeTheme(manifest: manifest, meta: meta, directory: target)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
    }

    /// 放弃导入：删除暂存目录。已提交或已放弃的不做任何事。
    public func discard(_ preparation: ImportPreparation) {
        lock.lock()
        defer { lock.unlock() }
        if isStaged(preparation.stagedDirectory) {
            try? FileManager.default.removeItem(at: preparation.stagedDirectory)
        }
    }

    // MARK: - 管理

    /// 删除已安装主题（损坏的也能删）：先改名到暂存目录再删，列表里要么还在、要么彻底消失。
    public func delete(id: String) throws(ThemeLibraryError) {
        lock.lock()
        defer { lock.unlock() }
        guard let directory = themeDirectory(forID: id), Self.exists(directory) else {
            throw ThemeLibraryError.notFound(id: id)
        }
        try? FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let trash = stagingRoot.appending(path: ".trash-\(UUID().uuidString)", directoryHint: .isDirectory)
        try io("删除主题") { try FileManager.default.moveItem(at: directory, to: trash) }
        try? FileManager.default.removeItem(at: trash)
    }

    /// 修改显示名（去掉首尾空白后 1–40 个 Unicode 标量）。只改 `library-meta.json`，不动主题包里的文件。
    @discardableResult
    public func rename(id: String, displayName: String) throws(ThemeLibraryError) -> InstalledTheme {
        guard let name = Self.validatedDisplayName(displayName) else {
            throw ThemeLibraryError.invalidDisplayName
        }
        lock.lock()
        defer { lock.unlock() }
        guard var theme = try? load(id).get() else {
            throw ThemeLibraryError.notFound(id: id)
        }
        theme.meta.displayName = name
        try writeMeta(theme.meta, in: theme.directory)
        theme.definition.localizedName = name
        return theme
    }

    /// 去掉首尾空白后 1–40 个 Unicode 标量时返回去掉空白后的名字，否则为 nil。
    public static func validatedDisplayName(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.unicodeScalars.count <= maxDisplayNameLength else {
            return nil
        }
        return trimmed
    }

    // MARK: - 副本

    /// `com.a.theme` → `com.a.theme-copy`（number 1）、`com.a.theme-copy-2`……；超长时截短最后一段，
    /// 保证仍满足 v1 的 ID 格式与长度。无法生成时为 nil。
    static func copyID(for id: String, number: Int) -> String? {
        guard let dot = id.lastIndex(of: ".") else {
            return nil
        }
        let suffix = number <= 1 ? "-copy" : "-copy-\(number)"
        let prefix = String(id[...dot])
        let room = ThemeManifest.maxIDLength - prefix.count - suffix.count
        guard room >= 1 else {
            return nil
        }
        let candidate = prefix + String(id[id.index(after: dot)...].prefix(room)) + suffix
        return ThemeManifestParser.isValidIDFormat(candidate) ? candidate : nil
    }

    /// 副本的显示名：`Noir（副本）`、`Noir（副本 2）`……，总长不超过 `maxDisplayNameLength`。
    static func copyDisplayName(for name: String, number: Int) -> String {
        let suffix = number <= 1 ? "（副本）" : "（副本 \(number)）"
        let room = maxDisplayNameLength - suffix.unicodeScalars.count
        var base = ""
        var used = 0
        for character in name.trimmingCharacters(in: .whitespacesAndNewlines) {
            used += character.unicodeScalars.count
            guard used <= room else {
                break
            }
            base.append(character)
        }
        return base + suffix
    }

    /// 第一个未被占用的副本 ID 与对应的显示名。
    private func nextCopy(of manifest: ThemeManifest) throws(ThemeLibraryError) -> (id: String, displayName: String) {
        for number in 1...999 {
            guard let id = Self.copyID(for: manifest.id, number: number) else {
                break
            }
            if let directory = themeDirectory(forID: id), !Self.exists(directory) {
                return (id, Self.copyDisplayName(for: manifest.name, number: number))
            }
        }
        throw ThemeLibraryError.copyIDUnavailable(id: manifest.id)
    }

    /// 只替换 manifest.json 根层 id 的字符串值（其余字节原样保留），重新解析确认后写回。
    private func rewriteManifestID(in directory: URL, to newID: String) throws(ThemeLibraryError) -> ThemeManifest {
        let url = directory.appending(path: Self.manifestFileName)
        let bytes = try io("读取 manifest.json") { try [UInt8](Data(contentsOf: url)) }
        guard let range = Self.rootIDValueRange(in: bytes) else {
            throw ThemeLibraryError.invalidManifest(ThemeImportError(code: .manifestInvalid, detail: "找不到根层的 id 字段。"))
        }
        var output = Array(bytes[..<range.lowerBound])
        output += Array("\"\(newID)\"".utf8)
        output += bytes[range.upperBound...]
        let data = Data(output)
        let manifest: ThemeManifest
        do throws(ThemeImportError) {
            manifest = try ThemeManifestParser.parse(data, appVersion: appVersion).manifest
        } catch {
            throw ThemeLibraryError.invalidManifest(error)
        }
        guard manifest.id == newID else {
            throw ThemeLibraryError.invalidManifest(ThemeImportError(code: .manifestInvalid, detail: "改写后的 id 是 \(manifest.id)。"))
        }
        try io("写入 manifest.json") { try data.write(to: url, options: .atomic) }
        return manifest
    }

    /// 合法 JSON 对象文本中根层 `"id"` 成员的字符串值（含两侧引号）的字节范围。
    static func rootIDValueRange(in bytes: [UInt8]) -> Range<Int>? {
        let quote = UInt8(ascii: "\""), backslash = UInt8(ascii: "\\")
        var depth = 0
        var expectingKey = false
        var keyIsID = false
        var expectingIDValue = false
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == quote {
                let start = index
                index += 1
                while index < bytes.count, bytes[index] != quote {
                    index += bytes[index] == backslash ? 2 : 1
                }
                guard index < bytes.count else {
                    return nil
                }
                let range = start..<(index + 1)
                if depth == 1 {
                    if expectingKey {
                        keyIsID = (try? JSONDecoder().decode(String.self, from: Data(bytes[range]))) == "id"
                        expectingKey = false
                    } else if expectingIDValue {
                        return range
                    }
                }
            } else {
                switch byte {
                case UInt8(ascii: "{"):
                    depth += 1
                    expectingKey = depth == 1
                case UInt8(ascii: "["):
                    depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    depth -= 1
                case UInt8(ascii: ","):
                    if depth == 1 {
                        expectingKey = true
                        expectingIDValue = false
                    }
                case UInt8(ascii: ":"):
                    if depth == 1 {
                        expectingIDValue = keyIsID
                    }
                default:
                    break
                }
            }
            index += 1
        }
        return nil
    }

    // MARK: - 内部

    private struct LoadFailure: Error {
        var reason: String
    }

    /// 已安装主题的目录；`id` 不是合法的 v1 主题 ID 时为 nil。
    func themeDirectory(forID id: String) -> URL? {
        guard id.utf8.count <= ThemeManifest.maxIDLength, ThemeManifestParser.isValidIDFormat(id) else {
            return nil
        }
        return installedRoot.appending(path: id, directoryHint: .isDirectory)
    }

    /// 读取一个已安装目录：manifest 必须能按当前 App 版本解析、id 与目录名一致；库内信息缺失或损坏时按默认值补上。
    private func load(_ name: String) -> Result<InstalledTheme, LoadFailure> {
        guard let directory = themeDirectory(forID: name) else {
            return .failure(LoadFailure(reason: "目录名不是合法的主题 ID。"))
        }
        let data: Data
        do {
            data = try Data(contentsOf: directory.appending(path: Self.manifestFileName))
        } catch {
            return .failure(LoadFailure(reason: "读不到 manifest.json：\(error.localizedDescription)"))
        }
        let manifest: ThemeManifest
        do throws(ThemeImportError) {
            manifest = try ThemeManifestParser.parse(data, appVersion: appVersion).manifest
        } catch {
            return .failure(LoadFailure(reason: "manifest.json 不可用：\(error.description)"))
        }
        guard manifest.id == name else {
            return .failure(LoadFailure(reason: "manifest 的 id（\(manifest.id)）与目录名不一致。"))
        }
        let meta: ThemeLibraryMeta
        if let data = try? Data(contentsOf: directory.appending(path: Self.metaFileName)),
           let decoded = try? JSONDecoder().decode(ThemeLibraryMeta.self, from: data) {
            meta = decoded
        } else {
            let attributes = try? FileManager.default.attributesOfItem(atPath: directory.path(percentEncoded: false))
            meta = ThemeLibraryMeta(importedAt: attributes?[.creationDate] as? Date ?? .distantPast, version: manifest.version.description)
        }
        return .success(makeTheme(manifest: manifest, meta: meta, directory: directory))
    }

    private func makeTheme(manifest: ThemeManifest, meta: ThemeLibraryMeta, directory: URL) -> InstalledTheme {
        InstalledTheme(
            definition: ThemeDefinition(manifest: manifest, origin: .imported(directory: directory), localizedName: meta.displayName),
            meta: meta,
            renderManifest: ThemeValidator.checkReadability(manifest).manifest,
            directory: directory
        )
    }

    private func writeMeta(_ meta: ThemeLibraryMeta, in directory: URL) throws(ThemeLibraryError) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try io("编码 \(Self.metaFileName)") { try encoder.encode(meta) }
        try io("写入 \(Self.metaFileName)") { try data.write(to: directory.appending(path: Self.metaFileName), options: .atomic) }
    }

    /// 是不是本库暂存目录里一个还在的导入目录。
    private func isStaged(_ directory: URL) -> Bool {
        !directory.lastPathComponent.hasPrefix(".")
            && directory.deletingLastPathComponent().standardizedFileURL.pathComponents == stagingRoot.standardizedFileURL.pathComponents
            && Self.exists(directory)
    }

    /// 把暂存目录原子改名为 `target`。`target` 已存在时先改名到 backup/，新目录到位后删除备份；改名失败则还原。
    private func moveIntoPlace(_ staged: URL, target: URL) throws(ThemeLibraryError) {
        let fileManager = FileManager.default
        guard Self.exists(target) else {
            try io("安装主题") { try fileManager.moveItem(at: staged, to: target) }
            return
        }
        try? fileManager.createDirectory(at: backupRoot, withIntermediateDirectories: true)
        let backup = backupRoot.appending(path: target.lastPathComponent, directoryHint: .isDirectory)
        try? fileManager.removeItem(at: backup)
        try io("备份旧主题") { try fileManager.moveItem(at: target, to: backup) }
        do {
            try fileManager.moveItem(at: staged, to: target)
        } catch {
            try? fileManager.moveItem(at: backup, to: target)
            throw ThemeLibraryError.fileSystem("安装主题失败：\(error.localizedDescription)")
        }
        try? fileManager.removeItem(at: backup)
    }

    private func io<T>(_ action: String, _ body: () throws -> T) throws(ThemeLibraryError) -> T {
        do {
            return try body()
        } catch {
            throw ThemeLibraryError.fileSystem("\(action)失败：\(error.localizedDescription)")
        }
    }

    private static func entryNames(in directory: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
    }

    private static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }
}

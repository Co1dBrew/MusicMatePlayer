import Foundation
import MusicMateCore
import Observation
import UniformTypeIdentifiers

/// 主题包导入流程（PRD FR-TH-02、流程 A）与已导入主题的管理（重命名、删除）。
///
/// 状态机：`idle` → `inspecting`（后台解包校验）→ `awaitingDecision`（元信息、冲突、警告、可读性回退）
/// → `committing` → `finished`（可立即应用）/ `failed`（中文文案 + 错误码）；未解锁 Pro 时为 `requiresPro`（不读文件）。
/// 安装、替换、删除、重命名之后都把主题库重新同步给 `ThemeStore.register(installed:)`。
///
/// 只经 ThemeStore 改外观，不持有、不调用 PlayerCoordinator；任何失败都不改当前主题。
@MainActor
@Observable
final class ThemeImportCoordinator {
    /// 流程状态。界面在非 `idle` 时弹出导入面板（包括从其他 App 打开 `.mtheme` 的情况）。
    nonisolated enum Phase: Hashable, Sendable {
        case idle
        /// 未解锁 `ProFeature.importThemes`，没有读文件。界面弹付费墙：购买成功后 `resumeAfterUnlock()`，放弃则 `cancel()`。
        case requiresPro
        /// 正在后台解包、校验（显示进度）。
        case inspecting(fileName: String)
        /// 校验通过，等用户选安装方式（`confirm(resolution:)`）或取消。
        case awaitingDecision(Review)
        /// 正在安装（不能取消）。
        case committing(Review)
        /// 已安装并同步给 ThemeStore。
        case finished(Outcome)
        /// 失败：当前主题、已安装主题都没变。
        case failed(Failure)

        /// 待决定（或安装中）的详情。
        var review: Review? {
            switch self {
            case .awaitingDecision(let review), .committing(let review): review
            default: nil
            }
        }

        var outcome: Outcome? {
            if case .finished(let outcome) = self { outcome } else { nil }
        }

        var failure: Failure? {
            if case .failed(let failure) = self { failure } else { nil }
        }

        /// 后台工作中（检查或安装）：显示进度、禁用按钮。
        var isBusy: Bool {
            switch self {
            case .inspecting, .committing: true
            default: false
            }
        }
    }

    /// 待确认的导入详情。
    nonisolated struct Review: Hashable, Sendable {
        /// 包里的 manifest：名称、作者、简介、版本、ID、外观、布局等元信息。
        let manifest: ThemeManifest
        let sourceFileName: String?
        /// 同 ID 冲突：`.none` / `.sameVersion` / `.differentVersion`（后两者带已安装主题）。
        let conflict: ThemeImportConflict
        /// 要告诉用户的警告（已去掉仅工具检查的）。
        let warnings: [ThemeWarning]
        /// 可读性回退：对比度不足、应用时会被替换的颜色 Token（模式、角色、原色、新色）。
        let contrastFallbacks: [ContrastFallback]
        /// 预览用的主题定义（资源在暂存目录，只在待决定期间有效）：
        /// 交给 `ThemeStore.resolvedTokens(for:systemIsDark:)` 与 `Theme(tokens:packageDirectory:)`。
        let preview: ThemeDefinition

        /// 已安装的同 ID 主题。
        var existing: InstalledTheme? { conflict.existing }

        /// 可选的安装方式：没有冲突时只能安装；有冲突时替换或另存为副本。
        var resolutions: [ThemeImportResolution] {
            existing == nil ? [.install] : [.replace, .saveAsCopy]
        }

        init(_ preparation: ImportPreparation, conflict: ThemeImportConflict? = nil) {
            manifest = preparation.manifest
            sourceFileName = preparation.sourceFileName
            self.conflict = conflict ?? preparation.conflict
            warnings = preparation.package.warnings.filter { !$0.code.isToolOnly }
            contrastFallbacks = preparation.package.readability.fallbacks
            preview = ThemeDefinition(manifest: preparation.manifest, origin: .imported(directory: preparation.stagedDirectory))
        }
    }

    nonisolated struct Outcome: Hashable, Sendable {
        /// 装好的主题（已同步给 ThemeStore；另存为副本时是新 ID）。
        let theme: ThemeDefinition
        let resolution: ThemeImportResolution
        /// 是否建议立即应用：装好的不是当前主题时为 true（替换当前主题时新版本已直接生效）；应用后为 false。
        let suggestsApplying: Bool
    }

    /// 用户可读的失败：`message` 是中文文案，`code` 是错误码（界面一并展示；日志只记错误码）。
    nonisolated struct Failure: Error, Hashable, Sendable {
        let code: String
        let message: String
        /// 技术细节（可折叠展示，不进日志）。
        let detail: String?

        init(code: String, message: String, detail: String? = nil) {
            self.code = code
            self.message = message
            self.detail = detail
        }

        /// 主题包无效（错误码即 `ThemeErrorCode`）。
        init(_ error: ThemeImportError) {
            self.init(code: error.code.rawValue, message: error.code.message, detail: error.detail.isEmpty ? nil : error.detail)
        }

        /// 主题库操作失败。
        init(_ error: ThemeLibraryError) {
            switch error {
            case .alreadyInstalled, .preparationUnavailable, .notFound, .invalidDisplayName, .copyIDUnavailable:
                self.init(code: Self.code(of: error), message: error.errorDescription ?? String(localized: "操作失败，请重试。"))
            case .invalidManifest(let inner):
                self.init(code: inner.code.rawValue, message: error.errorDescription ?? inner.code.message)
            case .fileSystem(let detail):
                self.init(code: "fileSystem", message: String(localized: "保存主题时出错，请稍后重试。"), detail: detail)
            }
        }

        /// 主题库目录不可用（导入入口应显示为不可用）。
        static let libraryUnavailable = Failure(
            code: "libraryUnavailable",
            message: String(localized: "主题库不可用，暂时无法导入或管理主题。")
        )

        private static func code(of error: ThemeLibraryError) -> String {
            switch error {
            case .alreadyInstalled: "alreadyInstalled"
            case .preparationUnavailable: "preparationUnavailable"
            case .notFound: "notFound"
            case .invalidDisplayName: "invalidDisplayName"
            case .copyIDUnavailable: "copyIDUnavailable"
            case .invalidManifest(let inner): inner.code.rawValue
            case .fileSystem: "fileSystem"
            }
        }
    }

    /// 当前流程状态。
    private(set) var phase: Phase = .idle

    /// 主题库可用。默认目录创建失败时为 false：导入入口显示为不可用，内置主题照常可用。
    var isAvailable: Bool { library != nil }

    @ObservationIgnored let library: ThemeLibrary?
    @ObservationIgnored private let themes: ThemeStore
    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private let isUnlocked: @MainActor () -> Bool
    /// 等用户决定的暂存包。
    @ObservationIgnored private var preparation: ImportPreparation?
    /// 被付费墙拦下、等购买后继续的文件。
    @ObservationIgnored private var pendingSource: Source?
    /// 开始或取消导入时加一，作废进行中的后台检查结果。
    @ObservationIgnored private var generation = 0

    private struct Source {
        let url: URL
        /// 系统拷进本 App 沙盒的副本（从文件 App / 分享菜单 / AirDrop 打开），用完删除。
        let isOwnedCopy: Bool
    }

    /// - Parameter isUnlocked: 是否已解锁 `ProFeature.importThemes`（AppEnvironment 传 `entitlements.isUnlocked(.importThemes)`）。
    init(library: ThemeLibrary?, themes: ThemeStore, log: AppLog, isUnlocked: @escaping @MainActor () -> Bool) {
        self.library = library
        self.themes = themes
        self.log = log
        self.isUnlocked = isUnlocked
    }

    // MARK: 导入

    /// 导入用户在主题中心选中的 `.mtheme`（`.fileImporter` 给的安全作用域 URL）。先查 Pro，未解锁不读文件。
    func beginImport(from url: URL) async {
        await begin(Source(url: url, isOwnedCopy: false))
    }

    /// 处理从文件 App / 分享菜单 / AirDrop 打开的文件（`MusicMateApp` 的 `.onOpenURL`）；不是 `.mtheme` 的忽略。
    /// `LSSupportsOpeningDocumentsInPlace = NO`：系统给的是拷进本 App 收件箱的副本，检查完（或取消）后删除。
    func handleIncomingURL(_ url: URL) async {
        guard url.isFileURL, Self.isThemePackage(url) else {
            log.info(.theme, "open url: not a theme package; ignored")
            return
        }
        await begin(Source(url: url, isOwnedCopy: Self.isInsideSandbox(url)))
    }

    /// 付费墙购买成功后继续被拦下的导入（仍未解锁则保持 `requiresPro`）。
    func resumeAfterUnlock() async {
        guard phase == .requiresPro, let source = pendingSource else { return }
        pendingSource = nil
        await begin(source)
    }

    /// 按用户选择安装（`Review.resolutions` 之一）。成功后同步给 ThemeStore 并进入 `finished`。
    func confirm(resolution: ThemeImportResolution) async {
        guard case .awaitingDecision(let review) = phase, let preparation, let library else { return }
        phase = .committing(review)
        let result = await ThemeImportWork.commit(preparation, resolution: resolution, library: library)
        switch result {
        case .success(let installed):
            self.preparation = nil
            reloadInstalledThemes()
            let theme = themes.theme(withID: installed.id) ?? installed.definition
            phase = .finished(Outcome(theme: theme, resolution: resolution, suggestsApplying: theme.id != themes.activeThemeID))
            log.info(.theme, "import: installed \(installed.id) (\(resolution))")
        case .failure(.alreadyInstalled):
            // 期间已装上同 ID 的主题：暂存仍在，按最新的已安装主题回到待决定，让用户改选替换或副本。
            log.info(.theme, "import: already installed; asking again")
            phase = .awaitingDecision(Review(preparation, conflict: Self.conflict(of: preparation, in: library)))
        case .failure(let error):
            self.preparation = nil
            library.discard(preparation)
            fail(Failure(error))
        }
    }

    /// 取消或关闭：放弃暂存（不安装）、作废进行中的检查、删除收件箱副本，回到 `idle`。
    /// `finished` / `failed` 时调用即关闭结果；安装进行中不能取消。
    func cancel() {
        if case .committing = phase { return }
        reset()
        phase = .idle
    }

    /// 应用刚装好的主题（`finished` 时）。只调 `ThemeStore.apply`，成功与否不依赖图标：
    /// 开启"图标跟随主题"时由 AppIconManager 随后处理，没换图标的原因看 `icons.followNotice`。
    @discardableResult
    func applyImported() -> Bool {
        guard case .finished(let outcome) = phase else { return false }
        guard isUnlocked() else {
            log.info(.theme, "apply imported: requires pro")
            return false
        }
        guard themes.apply(themeID: outcome.theme.id) else { return false }
        phase = .finished(Outcome(theme: outcome.theme, resolution: outcome.resolution, suggestsApplying: false))
        return true
    }

    // MARK: 管理

    /// 修改已导入主题的显示名：去掉首尾空白后 1–40 个字符，否则抛 `invalidDisplayName`。
    func rename(themeID: String, to name: String) throws(Failure) {
        guard let library else { throw Failure.libraryUnavailable }
        do throws(ThemeLibraryError) {
            try library.rename(id: themeID, displayName: name)
        } catch {
            let failure = Failure(error)
            log.error(.theme, "rename failed: \(failure.code)")
            throw failure
        }
        reloadInstalledThemes()
        log.info(.theme, "renamed \(themeID)")
    }

    /// 删除已导入主题。删的是当前主题时先经 `ThemeStore.apply` 切回默认主题再删除：
    /// 这样会触发 `onThemeApplied`，开启“图标跟随主题”时图标随之回到默认（只靠 `register` 回退不会通知图标）。
    /// 删除失败时主题仍在，当前主题保持默认。
    func delete(themeID: String) throws(Failure) {
        guard let library else { throw Failure.libraryUnavailable }
        if themes.activeThemeID == themeID {
            _ = themes.apply(themeID: BuiltInThemes.defaultID)
        }
        do throws(ThemeLibraryError) {
            try library.delete(id: themeID)
        } catch {
            let failure = Failure(error)
            log.error(.theme, "delete failed: \(failure.code)")
            reloadInstalledThemes()
            throw failure
        }
        reloadInstalledThemes()
        log.info(.theme, "deleted \(themeID)")
    }

    /// 把主题库同步给 ThemeStore（安装、替换、删除、重命名之后）。
    func reloadInstalledThemes() {
        guard let library else { return }
        Self.registerInstalledThemes(from: library, into: themes, log: log)
    }

    /// 扫描主题库并 `themes.register(installed:)`。AppEnvironment 在创建 ThemeStore 后立即调用（选中的导入主题靠它恢复）。
    /// 读不了的主题跳过，日志只记目录名（即主题 ID）。
    static func registerInstalledThemes(from library: ThemeLibrary, into themes: ThemeStore, log: AppLog) {
        let scan = library.scan()
        for skipped in scan.skipped {
            log.error(.theme, "installed theme skipped: \(skipped.directoryName)")
        }
        themes.register(installed: scan.themes.map(\.definition))
    }

    /// 扩展名是 `.mtheme`（不区分大小写）。
    nonisolated static func isThemePackage(_ url: URL) -> Bool {
        url.pathExtension.caseInsensitiveCompare(UTType.musicMateThemeExtension) == .orderedSame
    }

    /// 文件在本 App 沙盒里（系统拷来的副本）。只删这种，别处的文件不动。
    nonisolated static func isInsideSandbox(_ url: URL) -> Bool {
        let home = URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory).resolvingSymlinksInPath().path(percentEncoded: false)
        let path = url.resolvingSymlinksInPath().path(percentEncoded: false)
        return path.hasPrefix(home.hasSuffix("/") ? home : home + "/")
    }

    // MARK: 内部

    private func begin(_ source: Source) async {
        if case .committing = phase {
            // 安装很快结束，不打断；这次打开的副本直接丢掉。
            log.error(.theme, "import: busy installing; new package ignored")
            remove(source)
            return
        }
        reset()
        guard isUnlocked() else {
            pendingSource = source
            phase = .requiresPro
            log.info(.theme, "import: requires pro")
            return
        }
        guard let library else {
            remove(source)
            fail(.libraryUnavailable)
            return
        }
        let token = generation
        phase = .inspecting(fileName: source.url.lastPathComponent)
        log.info(.theme, "import: inspecting")
        let result = await ThemeImportWork.prepare(library: library, url: source.url)
        // 已解到暂存目录（或已失败），收件箱副本不再需要。
        remove(source)
        guard token == generation else {
            // 期间取消了，或开始了新的导入。
            if case .success(let preparation) = result { library.discard(preparation) }
            return
        }
        switch result {
        case .success(let preparation):
            self.preparation = preparation
            let review = Review(preparation)
            phase = .awaitingDecision(review)
            let conflict = switch preparation.conflict {
            case .none: "none"
            case .sameVersion: "sameVersion"
            case .differentVersion: "differentVersion"
            }
            log.info(.theme, "import: awaiting decision \(preparation.manifest.id) conflict=\(conflict) warnings=\(review.warnings.count) fallbacks=\(review.contrastFallbacks.count)")
        case .failure(let error):
            fail(Failure(error))
        }
    }

    /// 放弃进行中的导入：作废后台检查结果、删除暂存、删除等付费墙的收件箱副本。
    private func reset() {
        generation += 1
        if let preparation {
            library?.discard(preparation)
            self.preparation = nil
        }
        if let pendingSource {
            remove(pendingSource)
            self.pendingSource = nil
        }
    }

    private func remove(_ source: Source) {
        guard source.isOwnedCopy else { return }
        try? FileManager.default.removeItem(at: source.url)
    }

    private func fail(_ failure: Failure) {
        log.error(.theme, "import failed: \(failure.code)")
        phase = .failed(failure)
    }

    private static func conflict(of preparation: ImportPreparation, in library: ThemeLibrary) -> ThemeImportConflict {
        guard let existing = library.theme(id: preparation.manifest.id) else { return .none }
        return existing.definition.manifest.version == preparation.manifest.version
            ? .sameVersion(existing: existing)
            : .differentVersion(existing: existing)
    }
}

/// 主题库的同步磁盘操作（解包校验、安装）放到后台执行。
private nonisolated enum ThemeImportWork {
    /// `.fileImporter` 给的 URL 带安全作用域：读文件期间保持访问（收件箱副本、普通文件不需要，调用无害）。
    /// 读取经 `NSFileCoordinator`：iCloud 云盘里还没下载到本机的文件会先下载再交给我们读；本地文件与收件箱副本直接回调。
    /// 协调器的同步等待发生在这里（@concurrent，主线程外），不会卡界面。
    @concurrent
    static func prepare(library: ThemeLibrary, url: URL) async -> Result<ImportPreparation, ThemeImportError> {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        var result: Result<ImportPreparation, ThemeImportError>?
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { readURL in
            do throws(ThemeImportError) {
                result = .success(try library.prepareImport(from: readURL, sourceFileName: url.lastPathComponent))
            } catch {
                result = .failure(error)
            }
        }
        if let result { return result }
        // 协调失败（如 iCloud 下载失败、离线）：与其他磁盘读取错误一样归为 corruptArchive（见 ThemePackageInspector 约定）。
        let code = coordinationError.map { "\($0.domain) \($0.code)" } ?? "unknown"
        return .failure(ThemeImportError(code: .corruptArchive, detail: "无法读取文件（可能还没从 iCloud 下载完成，或网络不可用），请稍后再试（\(code)）"))
    }

    @concurrent
    static func commit(
        _ preparation: ImportPreparation,
        resolution: ThemeImportResolution,
        library: ThemeLibrary
    ) async -> Result<InstalledTheme, ThemeLibraryError> {
        do throws(ThemeLibraryError) {
            return .success(try library.commit(preparation, resolution: resolution))
        } catch {
            return .failure(error)
        }
    }
}

extension UTType {
    /// `.mtheme` 主题包的扩展名。
    nonisolated static let musicMateThemeExtension = "mtheme"

    /// `.mtheme` 主题包：Info.plist 导出的 `$(PRODUCT_BUNDLE_IDENTIFIER).mtheme`，运行时按 bundle ID 构造。
    nonisolated static let musicMateTheme = UTType(exportedAs: (Bundle.main.bundleIdentifier ?? "app.musicmate") + ".mtheme")

    /// 给 `.fileImporter(allowedContentTypes:)` 用：导出类型，加上按扩展名解析的兜底（导出声明没被系统识别时）。
    nonisolated static var musicMateThemeImportTypes: [UTType] {
        guard let byExtension = UTType(filenameExtension: musicMateThemeExtension, conformingTo: .data),
              byExtension != musicMateTheme
        else { return [musicMateTheme] }
        return [musicMateTheme, byExtension]
    }
}

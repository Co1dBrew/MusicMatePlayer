import Foundation
import MusicMateCore
import Testing
import UniformTypeIdentifiers
@testable import MusicMate

/// 仓库里的主题包（`ThemeSpec/dist`、`ThemeSpec/fixtures`）。
private enum ThemePackages {
    static let repoRoot = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func dist(_ name: String) -> URL {
        repoRoot.appending(path: "ThemeSpec/dist/\(name).mtheme")
    }

    static func fixture(_ name: String) -> URL {
        repoRoot.appending(path: "ThemeSpec/fixtures/\(name).mtheme")
    }
}

/// 可变的 Pro 状态（代替 EntitlementStore）。
@MainActor
private final class ProFlag {
    var isOn: Bool

    init(_ isOn: Bool) {
        self.isOn = isOn
    }
}

private final class RecordingIconSetter: IconSetter {
    let supportsAlternateIcons = true
    private(set) var alternateIconName: String?
    private(set) var requests: [String?] = []

    func setAlternateIconName(_ name: String?) async throws {
        requests.append(name)
        alternateIconName = name
    }
}

/// 临时目录里的真实 ThemeLibrary + ThemeStore + 导入流程。
@MainActor
private struct ImportHarness {
    let directory: URL
    let log: AppLog
    let themes: ThemeStore
    let library: ThemeLibrary
    let pro: ProFlag
    let coordinator: ThemeImportCoordinator

    init(isPro: Bool = true) {
        directory = URL.temporaryDirectory.appending(path: "ThemeImportCoordinatorTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        log = AppLog()
        themes = ThemeStore(store: JSONFileStore(directory: directory.appending(path: "Store", directoryHint: .isDirectory)), log: log)
        library = ThemeLibrary(
            rootDirectory: directory.appending(path: "Themes", directoryHint: .isDirectory),
            appVersion: SemanticVersion(major: 1, minor: 0, patch: 0)
        )
        let pro = ProFlag(isPro)
        self.pro = pro
        coordinator = ThemeImportCoordinator(library: library, themes: themes, log: log) { pro.isOn }
    }

    /// 导入并按"安装"提交，停在 `finished`。
    func install(_ url: URL) async throws -> ThemeDefinition {
        await coordinator.beginImport(from: url)
        try #require(coordinator.phase.review != nil)
        await coordinator.confirm(resolution: .install)
        return try #require(coordinator.phase.outcome).theme
    }

    /// 模拟系统拷进本 App 收件箱的副本。
    func copyToInbox(_ url: URL) throws -> URL {
        let inbox = directory.appending(path: "Inbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let copy = inbox.appending(path: url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: copy)
        return copy
    }
}

#if DEBUG_PANEL
/// 播放器可观察状态（E2E-02：导入前后必须一致）。
private struct PlaybackSnapshot: Equatable {
    let queue: [QueueItem]
    let currentIndex: Int?
    let status: PlayerStatus
    let position: TimeInterval
    let repeatMode: RepeatMode
    let engineState: EngineState

    @MainActor
    init(_ player: PlayerCoordinator, _ engine: MockPlaybackEngine) {
        queue = player.queue
        currentIndex = player.currentIndex
        status = player.status
        position = player.position
        repeatMode = player.repeatMode
        engineState = engine.state
    }
}
#endif

@MainActor
struct ThemeImportCoordinatorTests {
    // MARK: 流程 A

    @Test func validPackageImportsRegistersAndApplies() async throws {
        let h = ImportHarness()
        await h.coordinator.beginImport(from: ThemePackages.dist("Noir"))
        let review = try #require(h.coordinator.phase.review)
        #expect(review.existing == nil)
        #expect(review.resolutions == [.install])
        #expect(!review.manifest.name.isEmpty)
        #expect(review.sourceFileName == "Noir.mtheme")
        await h.coordinator.confirm(resolution: .install)
        let outcome = try #require(h.coordinator.phase.outcome)
        #expect(outcome.suggestsApplying)
        #expect(h.themes.theme(withID: outcome.theme.id) != nil)
        #expect(h.library.installedThemes().map(\.id) == [outcome.theme.id])
        #expect(h.coordinator.applyImported())
        #expect(h.themes.activeThemeID == outcome.theme.id)
        #expect(h.coordinator.phase.outcome?.suggestsApplying == false)
        h.coordinator.cancel()
        #expect(h.coordinator.phase == .idle)
        #expect(h.themes.activeThemeID == outcome.theme.id)
    }

    /// E2E-03：无效包失败带错误码，当前主题、已安装主题都不变。
    @Test(arguments: zip(
        ["err-corrupt-truncated", "err-schema-v2", "err-min-app-version", "err-path-traversal"],
        [ThemeErrorCode.corruptArchive, .unsupportedSchemaVersion, .appVersionTooLow, .unsafePath]
    ))
    func invalidPackageFailsWithCodeAndKeepsTheme(fixture: String, code: ThemeErrorCode) async throws {
        let h = ImportHarness()
        #expect(h.themes.apply(themeID: BuiltInThemes.noirID))
        await h.coordinator.beginImport(from: ThemePackages.fixture(fixture))
        let failure = try #require(h.coordinator.phase.failure)
        #expect(failure.code == code.rawValue)
        #expect(failure.message == code.message)
        #expect(h.themes.activeThemeID == BuiltInThemes.noirID)
        #expect(h.themes.installedThemes.isEmpty)
        #expect(h.library.installedThemes().isEmpty)
        #expect(!h.coordinator.applyImported())
        h.coordinator.cancel()
        #expect(h.coordinator.phase == .idle)
    }

    /// E2E-15：低对比度包在待决定详情里列出回退项，应用后 Token 为回退值。
    @Test func lowContrastPackageListsAndAppliesFallbacks() async throws {
        let h = ImportHarness()
        await h.coordinator.beginImport(from: ThemePackages.fixture("warn-low-contrast"))
        let review = try #require(h.coordinator.phase.review)
        #expect(!review.contrastFallbacks.isEmpty)
        #expect(review.warnings.contains { $0.code == .contrastFallback })
        await h.coordinator.confirm(resolution: .install)
        #expect(h.coordinator.applyImported())
        var checked = 0
        for fallback in review.contrastFallbacks {
            let tokens = h.themes.resolvedTokens(systemIsDark: fallback.mode == .dark)
            guard tokens.mode == fallback.mode else { continue }
            #expect(!tokens.contrastFallbacks.isEmpty)
            // 同一角色可能连续回退，取最后一次的结果。
            let final = review.contrastFallbacks.last { $0.mode == fallback.mode && $0.role == fallback.role }
            #expect(tokens.colors[fallback.role] == final?.newColor)
            checked += 1
        }
        #expect(checked > 0)
    }

    /// E2E-05：建议图标不是预置图标——导入、应用照常成功；开启跟随时图标不变并有提示。
    @Test func unknownIconIDKeepsIconWithNotice() async throws {
        let h = ImportHarness()
        let setter = RecordingIconSetter()
        let icons = AppIconManager(themes: h.themes, setter: setter, log: h.log) { true }
        icons.iconFollowsTheme = true
        await icons.waitUntilIdle()
        // 默认主题建议默认图标，当前已是默认：不切换、不提示。
        #expect(icons.followNotice == nil)
        await h.coordinator.beginImport(from: ThemePackages.fixture("warn-unknown-icon-id"))
        let review = try #require(h.coordinator.phase.review)
        #expect(review.warnings.contains { $0.code == .unknownAppIconId })
        await h.coordinator.confirm(resolution: .install)
        let outcome = try #require(h.coordinator.phase.outcome)
        #expect(h.coordinator.applyImported())
        #expect(h.themes.activeThemeID == outcome.theme.id)
        await icons.waitUntilIdle()
        #expect(setter.requests.isEmpty)
        #expect(icons.currentIconID == ActiveAppearance.defaultIconId)
        #expect(icons.followNotice == .notPreset(themeName: outcome.theme.displayName))
        #expect(icons.lastError == nil)
    }

    @Test func sameIDConflictOffersReplaceAndCopy() async throws {
        let h = ImportHarness()
        let first = try await h.install(ThemePackages.dist("Noir"))
        #expect(h.themes.apply(themeID: first.id))

        await h.coordinator.beginImport(from: ThemePackages.dist("Noir"))
        var review = try #require(h.coordinator.phase.review)
        #expect(review.existing?.id == first.id)
        #expect(review.resolutions == [.replace, .saveAsCopy])
        if case .sameVersion = review.conflict {} else { Issue.record("应为同版本冲突") }
        // 有冲突仍选"安装"：库拒绝，暂存保留，回到待决定。
        await h.coordinator.confirm(resolution: .install)
        review = try #require(h.coordinator.phase.review)
        #expect(review.existing?.id == first.id)

        await h.coordinator.confirm(resolution: .replace)
        let replaced = try #require(h.coordinator.phase.outcome)
        #expect(replaced.theme.id == first.id)
        // 替换的是当前主题：新版本已直接生效，不必再应用。
        #expect(!replaced.suggestsApplying)
        #expect(h.themes.activeThemeID == first.id)
        #expect(h.library.installedThemes().count == 1)

        await h.coordinator.beginImport(from: ThemePackages.dist("Noir"))
        #expect(h.coordinator.phase.review?.existing?.id == first.id)
        await h.coordinator.confirm(resolution: .saveAsCopy)
        let copy = try #require(h.coordinator.phase.outcome)
        #expect(copy.theme.id != first.id)
        #expect(copy.suggestsApplying)
        #expect(Set(h.themes.installedThemes.map(\.id)) == [first.id, copy.theme.id])
        #expect(h.themes.activeThemeID == first.id)
    }

    // MARK: Pro 门控与外部打开

    @Test func lockedImportRequiresProWithoutReadingFile() async throws {
        let h = ImportHarness(isPro: false)
        // 文件根本不存在也没有报错：说明没有读文件。
        await h.coordinator.beginImport(from: h.directory.appending(path: "missing.mtheme"))
        #expect(h.coordinator.phase == .requiresPro)
        h.coordinator.cancel()
        #expect(h.coordinator.phase == .idle)

        // 从其他 App 打开：等付费墙期间保留收件箱副本，购买后继续，检查完删除副本。
        let inbox = try h.copyToInbox(ThemePackages.dist("Noir"))
        await h.coordinator.handleIncomingURL(inbox)
        #expect(h.coordinator.phase == .requiresPro)
        #expect(FileManager.default.fileExists(atPath: inbox.path(percentEncoded: false)))
        h.pro.isOn = true
        await h.coordinator.resumeAfterUnlock()
        #expect(h.coordinator.phase.review != nil)
        #expect(!FileManager.default.fileExists(atPath: inbox.path(percentEncoded: false)))
        h.coordinator.cancel()
        #expect(h.coordinator.phase == .idle)
        #expect(h.library.installedThemes().isEmpty)
    }

    @Test func incomingNonThemeFileIsIgnored() async throws {
        let h = ImportHarness()
        try FileManager.default.createDirectory(at: h.directory, withIntermediateDirectories: true)
        let other = h.directory.appending(path: "notes.txt")
        try Data("x".utf8).write(to: other)
        await h.coordinator.handleIncomingURL(other)
        #expect(h.coordinator.phase == .idle)
        #expect(FileManager.default.fileExists(atPath: other.path(percentEncoded: false)))

        let bundleID = try #require(Bundle.main.bundleIdentifier)
        #expect(UTType.musicMateTheme.identifier == bundleID + ".mtheme")
        #expect(UTType.musicMateThemeImportTypes.first == UTType.musicMateTheme)
        #expect(ThemeImportCoordinator.isThemePackage(URL(filePath: "/tmp/a.MTHEME")))
        #expect(!ThemeImportCoordinator.isThemePackage(URL(filePath: "/tmp/a.zip")))
        #expect(ThemeImportCoordinator.isInsideSandbox(other))
        #expect(!ThemeImportCoordinator.isInsideSandbox(ThemePackages.dist("Noir")))
    }

    // MARK: 管理

    @Test func deletingActiveThemeFallsBackToDefault() async throws {
        let h = ImportHarness()
        let theme = try await h.install(ThemePackages.dist("Vinyl"))
        #expect(h.coordinator.applyImported())
        #expect(h.themes.activeThemeID == theme.id)
        try h.coordinator.delete(themeID: theme.id)
        #expect(h.themes.activeThemeID == DefaultTheme.id)
        #expect(h.themes.theme(withID: theme.id) == nil)
        #expect(h.library.installedThemes().isEmpty)
        do throws(ThemeImportCoordinator.Failure) {
            try h.coordinator.delete(themeID: theme.id)
            Issue.record("删除不存在的主题应失败")
        } catch {
            #expect(error.code == "notFound")
        }
    }

    @Test func deletingActiveThemeRestoresDefaultIconWhenFollowing() async throws {
        let h = ImportHarness()
        let setter = RecordingIconSetter()
        let icons = AppIconManager(themes: h.themes, setter: setter, log: h.log) { true }
        icons.iconFollowsTheme = true
        await icons.waitUntilIdle()
        let theme = try await h.install(ThemePackages.dist("Noir"))
        #expect(theme.manifest.presetAppIconId == "noir")
        #expect(h.coordinator.applyImported())
        await icons.waitUntilIdle()
        #expect(icons.currentIconID == "noir")
        #expect(setter.alternateIconName != nil)

        // 删除正在使用的导入主题：先切回默认主题（图标跟随回到默认），再删除。
        try h.coordinator.delete(themeID: theme.id)
        #expect(h.themes.activeThemeID == DefaultTheme.id)
        #expect(h.themes.theme(withID: theme.id) == nil)
        await icons.waitUntilIdle()
        #expect(icons.currentIconID == ActiveAppearance.defaultIconId)
        #expect(setter.alternateIconName == nil)
        #expect(setter.requests.count == 2)
        #expect(icons.lastError == nil)
    }

    @Test func deletingInactiveThemeKeepsCurrentThemeAndIcon() async throws {
        let h = ImportHarness()
        let setter = RecordingIconSetter()
        let icons = AppIconManager(themes: h.themes, setter: setter, log: h.log) { true }
        icons.iconFollowsTheme = true
        let theme = try await h.install(ThemePackages.dist("Noir"))
        #expect(h.themes.apply(themeID: BuiltInThemes.noirID))
        await icons.waitUntilIdle()
        let iconBefore = icons.currentIconID
        let requestsBefore = setter.requests.count

        try h.coordinator.delete(themeID: theme.id)
        await icons.waitUntilIdle()
        #expect(h.themes.activeThemeID == BuiltInThemes.noirID)
        #expect(icons.currentIconID == iconBefore)
        #expect(setter.requests.count == requestsBefore)
    }

    @Test func renameRejectsInvalidNames() async throws {
        let h = ImportHarness()
        let theme = try await h.install(ThemePackages.dist("Noir"))
        for invalid in ["", "   ", String(repeating: "长", count: ThemeLibrary.maxDisplayNameLength + 1)] {
            do throws(ThemeImportCoordinator.Failure) {
                try h.coordinator.rename(themeID: theme.id, to: invalid)
                Issue.record("接受了非法名称")
            } catch {
                #expect(error.code == "invalidDisplayName")
            }
        }
        #expect(h.themes.theme(withID: theme.id)?.displayName == theme.displayName)
        try h.coordinator.rename(themeID: theme.id, to: "  我的夜色  ")
        #expect(h.themes.theme(withID: theme.id)?.displayName == "我的夜色")
    }

    // MARK: E2E-02

    #if DEBUG_PANEL
    @Test func importingNeverTouchesPlayback() async throws {
        let h = ImportHarness()
        let auth = MusicAuthService(log: h.log, initialStatus: .notDetermined)
        auth.simulate(.authorizedSubscribed)
        let engine = MockPlaybackEngine(tickInterval: 3600, autoAdvance: false)
        let player = PlayerCoordinator(
            engine: engine,
            repository: MockMusicRepository(latency: .zero),
            auth: auth,
            store: JSONFileStore(directory: h.directory.appending(path: "Player", directoryHint: .isDirectory)),
            log: h.log,
            scheduler: ManualPlayerScheduler()
        )
        let tracks = (1 ... 3).map { number in
            TrackItem(
                id: "t\(number)",
                ref: TrackRef(catalogId: "c\(number)")!,
                title: "Song \(number)",
                artistName: "Artist",
                duration: 200,
                source: .catalog
            )
        }
        await player.play(tracks, startAt: 1)
        player.seek(to: 42)
        try #require(player.status == .playing)
        await Task.yield()
        let before = PlaybackSnapshot(player, engine)

        // 失败的导入、成功的导入并应用，播放都不受影响。
        await h.coordinator.beginImport(from: ThemePackages.fixture("err-corrupt-truncated"))
        #expect(h.coordinator.phase.failure != nil)
        let theme = try await h.install(ThemePackages.dist("Noir"))
        #expect(h.coordinator.applyImported())
        #expect(h.themes.activeThemeID == theme.id)
        await Task.yield()
        #expect(PlaybackSnapshot(player, engine) == before)
    }
    #endif
}

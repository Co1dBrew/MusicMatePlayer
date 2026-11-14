import Foundation
import MusicMateCore
import SwiftUI
import Testing
import UIKit
@testable import MusicMate

// MARK: 诊断信息

@MainActor
struct DiagnosticsReportTests {
    private func makeReport(
        authorization: MusicAuthService.Authorization = .authorized,
        subscription: MusicAuthService.Subscription = .active(hasCloudLibraryEnabled: true),
        isPro: Bool = true,
        isProDetermined: Bool = true
    ) -> DiagnosticsReport {
        DiagnosticsReport(
            version: AppVersionInfo(version: "1.2.3", build: "45"),
            configuration: "Release",
            device: DeviceInfo(model: "iPhone18,1", system: "iOS 26.1"),
            authorization: authorization,
            subscription: subscription,
            themeID: "app.musicmate.noir",
            isPro: isPro,
            isProDetermined: isProDetermined
        )
    }

    @Test func containsEveryWhitelistedFieldInOrder() {
        let report = makeReport()
        #expect(report.fields.map(\.key) == DiagnosticsReport.Key.allCases)
        #expect(report.value(for: .version) == "1.2.3")
        #expect(report.value(for: .build) == "45")
        #expect(report.value(for: .configuration) == "Release")
        #expect(report.value(for: .device) == "iPhone18,1")
        #expect(report.value(for: .system) == "iOS 26.1")
        #expect(report.value(for: .authorization) == "已授权")
        #expect(report.value(for: .subscription) == "已订阅（已开启同步资料库）")
        #expect(report.value(for: .theme) == "app.musicmate.noir")
        #expect(report.value(for: .pro) == "已解锁")
    }

    @Test func describesUnverifiedProAndUnauthorizedSubscription() {
        let report = makeReport(authorization: .denied, subscription: .unknown, isPro: false, isProDetermined: false)
        #expect(report.value(for: .authorization) == "已拒绝")
        #expect(report.value(for: .subscription) == "授权后可查看")
        #expect(report.value(for: .pro) == "未解锁（尚未核对）")
    }

    @Test func exportTextHasOnlyWhitelistedFieldsThenLog() throws {
        let report = makeReport()
        let log = AppLog(capacity: 10)
        log.info(.theme, "theme applied")
        let export = DiagnosticsExport(report: report, log: log)
        let text = export.text

        let parts = text.components(separatedBy: "\n\n")
        try #require(parts.count == 2)
        let header = parts[0].components(separatedBy: "\n")
        #expect(header.first == DiagnosticsReport.title)
        let fieldLines = Array(header.dropFirst())
        #expect(fieldLines.count == DiagnosticsReport.Key.allCases.count)
        let expected = report.fields.map { "\($0.title): \($0.value)" }
        #expect(fieldLines == expected)
        let titles = Set(DiagnosticsReport.Key.allCases.map(\.title))
        for line in fieldLines {
            let title = try #require(line.components(separatedBy: ": ").first)
            #expect(titles.contains(title), "非白名单字段：\(line)")
        }
        #expect(parts[1].hasPrefix(DiagnosticsReport.logHeader))
        #expect(parts[1].contains("theme applied"))
    }

    @Test func emptyLogIsMarked() {
        let text = makeReport().exportText(log: "")
        #expect(text.hasSuffix("\(DiagnosticsReport.logHeader)\n（暂无日志）\n"))
    }

    @Test func deviceModelPrefersSimulatedIdentifier() {
        #expect(DeviceInfo.modelIdentifier(environment: ["SIMULATOR_MODEL_IDENTIFIER": "iPhone18,1"]) == "iPhone18,1 (Simulator)")
        #expect(!DeviceInfo.modelIdentifier(environment: [:]).isEmpty)
    }

    @Test func versionInfoReadsInfoDictionary() {
        let info = AppVersionInfo.from(infoDictionary: ["CFBundleShortVersionString": "1.0.0", "CFBundleVersion": "7"])
        #expect(info.displayText == "1.0.0 (7)")
        #expect(AppVersionInfo.from(infoDictionary: nil).displayText == "— (—)")
    }
}

// MARK: 设置页

@MainActor
struct SettingsTests {
    private let directory = URL.temporaryDirectory.appending(
        path: "SettingsTests/\(UUID().uuidString)", directoryHint: .isDirectory
    )

    private var storeDirectory: URL { directory.appending(path: "Store", directoryHint: .isDirectory) }

    @Test func musicActionFollowsAuthorizationAndSubscription() {
        #expect(SettingsMusicAction.resolve(authorization: .notDetermined, subscription: .unknown) == .requestAuthorization)
        #expect(SettingsMusicAction.resolve(authorization: .denied, subscription: .unknown) == .openSystemSettings)
        #expect(SettingsMusicAction.resolve(authorization: .restricted, subscription: .unknown) == .openSystemSettings)
        #expect(
            SettingsMusicAction.resolve(authorization: .authorized, subscription: .notSubscribed(canBecomeSubscriber: true))
                == .learnAboutAppleMusic
        )
        #expect(SettingsMusicAction.resolve(authorization: .authorized, subscription: .notSubscribed(canBecomeSubscriber: false)) == nil)
        #expect(SettingsMusicAction.resolve(authorization: .authorized, subscription: .active(hasCloudLibraryEnabled: false)) == nil)
        #expect(SettingsMusicAction.resolve(authorization: .authorized, subscription: .unknown) == nil)
    }

    @Test func appearanceModePickerWritesBackToThemeStore() {
        #expect(AppearanceMode.allCases.map(\.settingsTitle) == ["跟随系统", "浅色", "深色"])
        let store = JSONFileStore(directory: storeDirectory)
        let log = AppLog()
        let themes = ThemeStore(store: store, log: log)
        let binding = themes.appearanceModeBinding

        binding.wrappedValue = .dark
        #expect(themes.appearanceMode == .dark)
        #expect(binding.wrappedValue == .dark)
        binding.wrappedValue = .light
        #expect(themes.appearanceMode == .light)
        // 已保存到 ActiveAppearance：重启后读回。
        #expect(ThemeStore(store: store, log: log).appearanceMode == .light)
    }

    @Test func clearingCachesKeepsImportedThemesAndActiveAppearance() async throws {
        // 已导入、正在使用的主题（主题包目录在磁盘上），外观模式改为深色。
        let packageDirectory = directory.appending(path: "Themes/sunset", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: packageDirectory, withIntermediateDirectories: true)
        let manifestFile = packageDirectory.appending(path: "theme.json")
        try Data("{}".utf8).write(to: manifestFile)
        let sunset = ThemeDefinition(
            manifest: ThemeManifest(
                id: "com.example.theme.sunset", name: "Sunset", appearance: .dark,
                lightColors: nil, darkColors: PartialThemeColors(DefaultTheme.darkColors)
            ),
            origin: .imported(directory: packageDirectory)
        )
        let store = JSONFileStore(directory: storeDirectory)
        let log = AppLog()
        let themes = ThemeStore(store: store, log: log)
        themes.register(installed: [sunset])
        #expect(themes.apply(themeID: sunset.id))
        themes.setAppearanceMode(.dark)

        // 缓存里有一张解码好的主题图片。
        let imageURL = packageDirectory.appending(path: "background.png")
        let png = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        try png.write(to: imageURL)
        let loader = ThemeImageLoader()
        let request = ThemeImageLoader.Request(url: imageURL, targetPixelWidth: 8, targetPixelHeight: 8, covers: true)
        let image = await loader.image(for: request)
        #expect(image != nil)
        #expect(loader.cachedByteCount > 0)
        let urlCache = URLCache(
            memoryCapacity: 1 << 20, diskCapacity: 1 << 20,
            directory: directory.appending(path: "URLCache", directoryHint: .isDirectory)
        )
        let cache = CacheMaintenance(imageLoader: loader, urlCache: urlCache)
        #expect(cache.usage() >= Int64(loader.cachedByteCount))

        cache.clear()

        #expect(loader.cachedByteCount == 0)
        #expect(loader.cachedImage(for: request) == nil)
        // 已导入主题、当前主题与外观模式不变，主题包文件还在。
        #expect(themes.installedThemes.map(\.id) == [sunset.id])
        #expect(themes.activeThemeID == sunset.id)
        #expect(themes.appearanceMode == .dark)
        #expect(FileManager.default.fileExists(atPath: manifestFile.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: imageURL.path(percentEncoded: false)))
        // 保存的 ActiveAppearance 不变：重启后读回同样的选择。
        let relaunched = ThemeStore(store: store, log: log)
        #expect(relaunched.appearanceMode == .dark)
        relaunched.register(installed: [sunset])
        #expect(relaunched.activeThemeID == sunset.id)
    }
}

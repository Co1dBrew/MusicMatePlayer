import Foundation
import MusicMateCore
import SwiftUI
import Testing
@testable import MusicMate

/// 立即返回“没有匹配”、记下被调了几次的识别器。
@MainActor
private final class CountingRecognizer: MusicRecognizing {
    private(set) var callCount = 0

    func recognize() async throws -> RecognizedSong? {
        callCount += 1
        return nil
    }

    func cancel() {}
}

/// 全局听歌识曲入口（`AppRouter.startRecognition(with:)`）。
@MainActor
struct MusicRecognitionEntryTests {
    private let router: AppRouter
    private let recognizer = CountingRecognizer()
    private let recognition: MusicRecognitionService

    init() {
        let directory = URL.temporaryDirectory
            .appending(path: "MusicRecognitionEntryTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        router = AppRouter(store: JSONFileStore(directory: directory), log: AppLog())
        recognition = MusicRecognitionService(recognizer: recognizer, log: AppLog())
    }

    @Test func repeatedStartWhilePanelIsOpenDoesNotRestart() async {
        router.startRecognition(with: recognition)
        await recognition.waitUntilFinished()
        #expect(recognition.phase == .noMatch)

        // 面板还开着：竖条按钮、气泡再点都不重新开始，也不叠第二个面板。
        router.startRecognition(with: recognition)

        #expect(router.isRecognitionPresented)
        #expect(recognition.phase == .noMatch)
        await recognition.waitUntilFinished()
        #expect(recognizer.callCount == 1)
    }

    @Test func startAfterPanelClosedBeginsNewRecognition() async {
        router.startRecognition(with: recognition)
        await recognition.waitUntilFinished()

        // 面板关闭：绑定写回 false，宿主 onDismiss 停止识别。
        router.isRecognitionPresented = false
        recognition.reset()
        router.startRecognition(with: recognition)

        #expect(router.isRecognitionPresented)
        #expect(recognition.phase == .listening)
        await recognition.waitUntilFinished()
        #expect(recognizer.callCount == 2)
    }

    @Test func dismissPresentationsClosesRecognitionPanel() {
        router.startRecognition(with: recognition)
        router.dismissPresentations()

        #expect(!router.isRecognitionPresented)
    }

    // MARK: 标签栏里的识曲圆钮（`AppTab.recognize`，TabView 选中绑定 → `selectTab(_:recognition:)`）

    @Test func selectingRecognitionTabStartsRecognitionAndKeepsSelectedTab() async {
        router.selectedTab = .library
        router.selectTab(.recognize, recognition: recognition)

        #expect(router.isRecognitionPresented)
        #expect(recognition.phase == .listening)
        #expect(router.selectedTab == .library)
        await recognition.waitUntilFinished()
        #expect(recognizer.callCount == 1)

        // 面板开着时再点：不重新开始，选中的页面标签仍不变。
        router.selectTab(.recognize, recognition: recognition)
        #expect(router.selectedTab == .library)
        await recognition.waitUntilFinished()
        #expect(recognizer.callCount == 1)
    }

    @Test func selectingPageTabSwitchesWithoutRecognition() {
        for tab in AppTab.pages {
            router.selectTab(tab, recognition: recognition)
            #expect(router.selectedTab == tab)
        }
        #expect(!router.isRecognitionPresented)
        #expect(recognition.phase == .idle)
    }

    @Test func selectingRecognitionTabWithoutServiceDoesNothing() {
        router.selectedTab = .search
        router.selectTab(.recognize, recognition: nil)

        #expect(!router.isRecognitionPresented)
        #expect(router.selectedTab == .search)
    }
}

/// 识曲入口放在哪（纯函数）：iOS 27+、没有竖向标签栏，并且是 iPhone 类设备（不看尺寸类别）或横向 compact 时，
/// 是标签栏右侧的圆钮；否则是竖条里的按钮或侧边气泡。
struct MusicRecognitionEntryPolicyTests {
    private func showsTab(
        iOS27: Bool = true, phone: Bool, sizeClass: UserInterfaceSizeClass?, verticalTabBar: Bool = false
    ) -> Bool {
        MusicRecognitionEntryPolicy.showsRecognitionTab(
            iOS27Available: iOS27, isPhoneIdiom: phone, horizontalSizeClass: sizeClass, hasVerticalTabBar: verticalTabBar
        )
    }

    @Test func iPhoneWithoutVerticalTabBarShowsTabInAnySizeClass() {
        // Duo 内屏竖持（约 669 pt）、大屏 iPhone 横持：regular，但系统仍用底部浮动标签栏。
        #expect(showsTab(phone: true, sizeClass: .regular))
        // 普通 iPhone 竖持 / 一般横持、Duo 外屏：compact。
        #expect(showsTab(phone: true, sizeClass: .compact))
        // 尺寸类别还没传下来时也按 iPhone 式标签栏。
        #expect(showsTab(phone: true, sizeClass: nil))
    }

    @Test func iPhoneWithVerticalTabBarUsesStripButton() {
        // Duo 内屏横持：竖向栏，识曲在竖条里，标签栏里没有圆钮。
        #expect(!showsTab(phone: true, sizeClass: .regular, verticalTabBar: true))
        #expect(!showsTab(phone: true, sizeClass: .compact, verticalTabBar: true))
    }

    @Test func iPadShowsTabOnlyInCompactWidth() {
        // iPad 宽布局（顶部标签栏 / 侧边栏）：侧边气泡。
        #expect(!showsTab(phone: false, sizeClass: .regular))
        // iPad 窄布局（横向 compact）：iPhone 式底部标签栏，圆钮。
        #expect(showsTab(phone: false, sizeClass: .compact))
        // 尺寸类别未知：不显示。
        #expect(!showsTab(phone: false, sizeClass: nil))
    }

    @Test func belowIOS27NeverShowsTab() {
        // iOS 26：没有 `.prominent`，用侧边气泡（或竖条按钮）。
        #expect(!showsTab(iOS27: false, phone: true, sizeClass: .compact))
        #expect(!showsTab(iOS27: false, phone: true, sizeClass: .regular))
        #expect(!showsTab(iOS27: false, phone: false, sizeClass: .compact))
    }
}

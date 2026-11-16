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

/// 识曲入口放在哪（纯函数）：只有 iOS 27+、横向 compact、没有竖向标签栏时是标签栏右侧的圆钮。
struct MusicRecognitionEntryPolicyTests {
    @Test func showsRecognitionTabOnlyForIPhoneStyleTabBarOnIOS27() {
        // iOS 27+ 的 iPhone（竖持 / 一般横持）：标签栏圆钮。
        #expect(MusicRecognitionEntryPolicy.showsRecognitionTab(iOS27Available: true, horizontalSizeClass: .compact, hasVerticalTabBar: false))
        // iOS 26：没有 `.prominent`，用侧边气泡。
        #expect(!MusicRecognitionEntryPolicy.showsRecognitionTab(iOS27Available: false, horizontalSizeClass: .compact, hasVerticalTabBar: false))
        // iPad 宽度 / 侧边栏 / 大屏 iPhone 横持（regular）：侧边气泡。
        #expect(!MusicRecognitionEntryPolicy.showsRecognitionTab(iOS27Available: true, horizontalSizeClass: .regular, hasVerticalTabBar: false))
        // Duo 竖向栏：竖条里的圆按钮。
        #expect(!MusicRecognitionEntryPolicy.showsRecognitionTab(iOS27Available: true, horizontalSizeClass: .compact, hasVerticalTabBar: true))
        #expect(!MusicRecognitionEntryPolicy.showsRecognitionTab(iOS27Available: true, horizontalSizeClass: .regular, hasVerticalTabBar: true))
        // 尺寸类别未知时不显示。
        #expect(!MusicRecognitionEntryPolicy.showsRecognitionTab(iOS27Available: true, horizontalSizeClass: nil, hasVerticalTabBar: false))
    }
}

import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// musicmate:// 深链的处理（FR-WX-13：小组件点按）：开播情境、法律说明、回首页，冷启动时先存着。
@MainActor
struct DeepLinkHandlerTests {
    @Test func playsGivenScene() async {
        let recorder = DeepLinkRecorder()
        recorder.scene = .sunny
        await run(.playScene(.rainy), recorder)
        #expect(recorder.played == [.rainy])
        #expect(recorder.homeCount == 0)
    }

    @Test func playsCurrentSceneOrGoesHome() async {
        let recorder = DeepLinkRecorder()
        recorder.scene = .snowy
        await run(.playScene(nil), recorder)
        #expect(recorder.played == [.snowy])
        // 没有天气（还没设位置）：回首页，卡片引导选城市。
        recorder.scene = nil
        await run(.playScene(nil), recorder)
        #expect(recorder.played == [.snowy])
        #expect(recorder.homeCount == 1)
    }

    @Test func opensLegalPageOrGoesHome() async {
        let recorder = DeepLinkRecorder()
        let legal = URL(string: "https://weatherkit.apple.com/legal-attribution.html")!
        recorder.legalURL = legal
        await run(.weatherLegal, recorder)
        #expect(recorder.opened == [legal])
        #expect(recorder.homeCount == 0)
        recorder.legalURL = nil
        await run(.weatherLegal, recorder)
        #expect(recorder.opened == [legal])
        #expect(recorder.homeCount == 1)
    }

    @Test func weatherHomeShowsHome() async {
        let recorder = DeepLinkRecorder()
        recorder.scene = .rainy
        await run(.weatherHome, recorder)
        #expect(recorder.homeCount == 1)
        #expect(recorder.played.isEmpty)
    }

    /// 只认 musicmate://weather…；主题包文件等其他 URL 交回调用方。
    @Test func recognizesOnlyMusicMateLinks() {
        let handler = DeepLinkHandler()
        #expect(handler.handle(MusicMateDeepLink.weatherHome.url))
        #expect(!handler.handle(URL(fileURLWithPath: "/tmp/Inbox/theme.mtheme")))
        #expect(!handler.handle(URL(string: "musicmate://unknown/path")!))
        #expect(!handler.handle(URL(string: "musicmate://weather/play?scene=no-such-scene")!))
    }

    /// 冷启动：接上之前收到的链接先存着（只留最后一个），接上后再处理；之后的直接处理。
    @Test func coldStartLinkWaitsForAttach() async {
        let recorder = DeepLinkRecorder()
        recorder.scene = .overcast
        let handler = DeepLinkHandler()
        #expect(handler.handle(URL(string: "musicmate://weather/play?scene=rainy")!))
        #expect(handler.handle(MusicMateDeepLink.playScene(nil).url))
        #expect(handler.pending == .playScene(nil))
        #expect(recorder.played.isEmpty)

        await handler.attach(recorder.actions)?.value
        #expect(recorder.played == [.overcast])
        #expect(handler.pending == nil)

        await handler.handle(.weatherHome)?.value
        #expect(recorder.homeCount == 1)
        #expect(recorder.played == [.overcast])
    }

    private func run(_ link: MusicMateDeepLink, _ recorder: DeepLinkRecorder) async {
        let handler = DeepLinkHandler()
        handler.attach(recorder.actions)
        await handler.handle(link)?.value
    }
}

/// 记录深链触发了哪些操作。
@MainActor
final class DeepLinkRecorder {
    var scene: WeatherScene?
    var legalURL: URL?
    private(set) var played: [WeatherScene] = []
    private(set) var homeCount = 0
    private(set) var opened: [URL] = []

    var actions: DeepLinkHandler.Actions {
        DeepLinkHandler.Actions(
            currentScene: { self.scene },
            playScene: { self.played.append($0) },
            showHome: { self.homeCount += 1 },
            legalPageURL: { self.legalURL },
            openURL: { self.opened.append($0) }
        )
    }
}

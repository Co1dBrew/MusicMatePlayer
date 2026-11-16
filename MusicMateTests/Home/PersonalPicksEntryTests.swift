import Testing
@testable import MusicMate

/// 首页与“为你推荐”页共用的“猜你喜欢”卡片：点按调用开播入口（测试注入），开播中不重复开播。
@MainActor
struct PersonalPicksEntryTests {
    /// 记录开播入口的调用；每次开播挂起到 `finish()`。
    @MainActor
    private final class StreamStarts {
        private(set) var calls = 0
        private var gate: CheckedContinuation<Void, Never>?

        func start() -> Task<Void, Never> {
            calls += 1
            return Task { await withCheckedContinuation { self.gate = $0 } }
        }

        func finish() async {
            while gate == nil { await Task.yield() }
            gate?.resume()
            gate = nil
        }
    }

    @Test func guessYouLikeCardStartsStreamOnceWhileStarting() async throws {
        let starter = GuessYouLikeStarter()
        let starts = StreamStarts()
        #expect(!starter.isStarting)

        let first = try #require(starter.start { starts.start() })
        #expect(starter.isStarting)
        #expect(starts.calls == 1)
        // 开播中连点：不再调用开播入口。
        #expect(starter.start { starts.start() } == nil)
        #expect(starts.calls == 1)

        await starts.finish()
        await first.value
        #expect(!starter.isStarting)

        // 开播完成后再点：重新开播（新的挑歌会话）。
        let second = try #require(starter.start { starts.start() })
        #expect(starts.calls == 2)
        await starts.finish()
        await second.value
        #expect(!starter.isStarting)
    }

    @Test func guessYouLikeSubtitleDescribesContinuousPlay() {
        #expect(PersonalPicksText.guessYouLikeSubtitle == "根据你的喜好连续播放")
    }
}

import Foundation
import Testing
@testable import MusicMate

// 首页“为你推荐”区块（N1c）：`RecommendationsModel` 只加载 Apple Music 推荐 + `HomeRecommendationsContent` 取第一个有条目的货架。

private func stationItems(_ prefix: String, count: Int) -> [RecommendedItem] {
    (0 ..< count).map { .station(StationItem(id: "\(prefix)-\($0)", name: "电台 \($0)")) }
}

private func shelf(_ id: String, title: String? = nil, items: Int) -> RecommendationShelf {
    RecommendationShelf(id: id, title: title, items: stationItems(id, count: items))
}

/// 可控的推荐数据源：货架结果可改，可以扣住货架请求；记录各请求次数（首页不应请求种子、相似艺人、电台）。
@MainActor
private final class FakeHomeRecommendations {
    var shelves: Result<[RecommendationShelf], MusicDataError> = .success([])
    var isHeld = false
    private(set) var shelfCalls = 0
    private(set) var seededCalls = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var waitingCount: Int { waiting.count }

    func release() {
        isHeld = false
        let pending = waiting
        waiting = []
        pending.forEach { $0.resume() }
    }

    var loaders: RecommendationsLoaders {
        RecommendationsLoaders(
            personalRecommendations: { [self] in
                shelfCalls += 1
                let result = shelves
                if isHeld {
                    await withCheckedContinuation { waiting.append($0) }
                }
                return try result.get()
            },
            seeds: { [self] in
                seededCalls += 1
                return RecommendationSeeds()
            },
            similarArtists: { [self] _ in
                seededCalls += 1
                return []
            },
            artistStation: { [self] _ in
                seededCalls += 1
                return nil
            },
            trackStation: { [self] _ in
                seededCalls += 1
                return nil
            }
        )
    }
}

@MainActor
struct HomeRecommendationsTests {
    // MARK: 纯数据

    @Test func picksFirstShelfWithItemsAndCapsItems() throws {
        let shelves = [shelf("empty", items: 0), shelf("first", title: "精选", items: 14), shelf("second", items: 3)]
        let content = HomeRecommendationsContent(phase: .loaded(shelves))
        guard case let .shelf(picked) = content else {
            Issue.record("应显示货架，实际 \(content)")
            return
        }
        #expect(picked.id == "first")
        #expect(picked.items.count == HomeRecommendationsContent.maxItems)
        #expect(picked.items == Array(shelves[1].items.prefix(HomeRecommendationsContent.maxItems)))
        #expect(HomeRecommendationsContent.shelfCaption(for: picked) == "精选")

        let short = HomeRecommendationsContent(phase: .loaded([shelf("short", title: "为你推荐", items: 3)]))
        guard case let .shelf(shortShelf) = short else {
            Issue.record("应显示货架，实际 \(short)")
            return
        }
        #expect(shortShelf.items.count == 3)
        // 与区块标题相同、或没有标题时不重复显示
        #expect(HomeRecommendationsContent.shelfCaption(for: shortShelf) == nil)
        #expect(HomeRecommendationsContent.shelfCaption(for: shelf("untitled", items: 1)) == nil)
    }

    @Test func mapsLoadingEmptyAndFailure() {
        #expect(HomeRecommendationsContent(phase: .idle) == .loading)
        #expect(HomeRecommendationsContent(phase: .loading) == .loading)
        #expect(HomeRecommendationsContent(phase: .empty) == .empty)
        // 货架都没有条目也按空处理
        #expect(HomeRecommendationsContent(phase: .loaded([shelf("a", items: 0)])) == .empty)
        #expect(HomeRecommendationsContent(phase: .loaded([])) == .empty)
        #expect(HomeRecommendationsContent(phase: .failed("网络不好")) == .failed("网络不好"))
    }

    @Test func emptyMessageDoesNotBlameUserPreferences() {
        let message = HomeRecommendationsContent.emptyMessage
        #expect(message.contains("Apple Music"))
        #expect(!message.contains("没有偏好"))
        #expect(!message.contains("你还没有"))
    }

    // MARK: 状态（RecommendationsModel 只加载 Apple 推荐）

    @Test func loadsOnlyAppleRecommendationsAndShowsFirstShelf() async {
        let fake = FakeHomeRecommendations()
        fake.shelves = .success([shelf("empty", items: 0), shelf("picks", items: 5)])
        let model = RecommendationsModel(loaders: fake.loaders)

        await model.loadAppleIfNeeded()
        guard case let .shelf(picked) = HomeRecommendationsContent(phase: model.applePhase) else {
            Issue.record("应显示货架")
            return
        }
        #expect(picked.id == "picks")
        #expect(fake.shelfCalls == 1)
        // 首页不读种子、不请求相似艺人与电台；那两块保持 idle，整页自己加载
        #expect(fake.seededCalls == 0)
        #expect(model.similarArtistsPhase == .idle)
        #expect(model.stationsPhase == .idle)

        // 已有结果：再次出现不重复请求
        await model.loadAppleIfNeeded()
        #expect(fake.shelfCalls == 1)
    }

    @Test func emptyAndFailureThenRetry() async {
        let fake = FakeHomeRecommendations()
        let model = RecommendationsModel(loaders: fake.loaders)
        await model.loadAppleIfNeeded()
        #expect(HomeRecommendationsContent(phase: model.applePhase) == .empty)

        let failing = FakeHomeRecommendations()
        failing.shelves = .failure(.network)
        let failingModel = RecommendationsModel(loaders: failing.loaders)
        await failingModel.loadAppleIfNeeded()
        let reason = RecommendationsModel.failureMessage(for: MusicDataError.network)
        #expect(HomeRecommendationsContent(phase: failingModel.applePhase) == .failed(reason))
        // 失败不会因为再次出现而自动重试，点“重试”才重新请求
        await failingModel.loadAppleIfNeeded()
        #expect(failing.shelfCalls == 1)

        failing.shelves = .success([shelf("back", items: 2)])
        await failingModel.retryApple()
        #expect(HomeRecommendationsContent(phase: failingModel.applePhase) == .shelf(shelf("back", items: 2)))
        #expect(failing.seededCalls == 0)
    }

    @Test func refreshKeepsShelfUntilNewResultArrives() async {
        let fake = FakeHomeRecommendations()
        let old = shelf("old", items: 3)
        fake.shelves = .success([old])
        let model = RecommendationsModel(loaders: fake.loaders)
        await model.loadAppleIfNeeded()
        #expect(HomeRecommendationsContent(phase: model.applePhase) == .shelf(old))

        let new = shelf("new", items: 4)
        fake.shelves = .success([shelf("blank", items: 0), new])
        fake.isHeld = true
        let refreshing = Task { await model.refreshApple() }
        for _ in 0 ..< 200 where fake.waitingCount == 0 {
            await Task.yield()
        }
        #expect(fake.waitingCount == 1)
        // 刷新进行中仍显示旧货架
        #expect(HomeRecommendationsContent(phase: model.applePhase) == .shelf(old))

        fake.release()
        await refreshing.value
        #expect(HomeRecommendationsContent(phase: model.applePhase) == .shelf(new))
        #expect(fake.shelfCalls == 2)
        #expect(fake.seededCalls == 0)

        // 刷新失败：与整页一致，显示原因 + 重试
        fake.shelves = .failure(.network)
        await model.refreshApple()
        #expect(HomeRecommendationsContent(phase: model.applePhase) == .failed(RecommendationsModel.failureMessage(for: MusicDataError.network)))
    }
}

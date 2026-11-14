import Foundation
import MusicKit
import MusicMateCore
import Testing
@testable import MusicMate

private let proID = EntitlementStore.defaultProductID

/// 假的 StoreKit：权益、购买 / 恢复结果由测试设定；`emit` 模拟交易更新（退款、撤销、“询问购买”获批）。
@MainActor
private final class FakeStoreClient: StoreClient {
    var products = [StoreProduct(id: proID, displayName: "MusicMate Pro", displayPrice: "$2.99")]
    var productsError: (any Error)?
    /// 当前拥有的商品（= currentEntitlements 里已验证、未撤销的交易）。
    var entitled: Set<String> = []
    var purchaseResult: Result<StorePurchaseResult, any Error> = .success(.purchased)
    var syncError: (any Error)?
    /// 恢复购买时从 App Store 拉回的商品（模拟删除重装、换机）。
    var entitledAfterSync: Set<String>?
    private(set) var purchaseCount = 0
    private(set) var syncCount = 0
    private let updates: AsyncStream<StoreTransactionUpdate>
    private let continuation: AsyncStream<StoreTransactionUpdate>.Continuation

    init() {
        let pair = AsyncStream.makeStream(of: StoreTransactionUpdate.self)
        updates = pair.stream
        continuation = pair.continuation
    }

    func products(for ids: [String]) async throws -> [StoreProduct] {
        if let productsError { throw productsError }
        return products.filter { ids.contains($0.id) }
    }

    func purchase(productID: String) async throws -> StorePurchaseResult {
        purchaseCount += 1
        let result = try purchaseResult.get()
        if result == .purchased { entitled.insert(productID) }
        return result
    }

    func currentEntitlements() async -> Set<String> { entitled }

    func transactionUpdates() -> AsyncStream<StoreTransactionUpdate> { updates }

    func sync() async throws {
        syncCount += 1
        if let syncError { throw syncError }
        if let entitledAfterSync { entitled = entitledAfterSync }
    }

    func emit(revoked: Bool = false) {
        continuation.yield(StoreTransactionUpdate(productID: proID, isVerified: true, isRevoked: revoked))
    }
}

/// 临时目录里的 EntitlementStore；记录 `onDeterminedChange` 的回调。
@MainActor
private final class Harness {
    let store: JSONFileStore
    let log = AppLog()
    let client = FakeStoreClient()
    let entitlements: EntitlementStore
    private(set) var reports: [Bool] = []

    init(cachedPro: Bool? = nil) throws {
        store = JSONFileStore(directory: URL.temporaryDirectory.appending(
            path: "EntitlementStoreTests/\(UUID().uuidString)", directoryHint: .isDirectory
        ))
        if let cachedPro {
            try store.save(ProEntitlement(isPro: cachedPro, lastVerifiedAt: Date()), forKey: .proEntitlement)
        }
        entitlements = EntitlementStore(client: client, store: store, log: log)
        entitlements.onDeterminedChange = { [unowned self] isPro in self.reports.append(isPro) }
    }

    var cached: ProEntitlement? { store.load(ProEntitlement.self, forKey: .proEntitlement) }
}

/// 真实的 AppEnvironment（真实 ThemeStore、临时目录），只把 StoreKit 换成假的：验证权益与主题回退的接线。
@MainActor
private func makeEnvironment(cachedPro: Bool?, client: FakeStoreClient) throws -> AppEnvironment {
    let store = JSONFileStore(directory: URL.temporaryDirectory.appending(
        path: "EntitlementStoreTests/\(UUID().uuidString)", directoryHint: .isDirectory
    ))
    if let cachedPro {
        try store.save(ProEntitlement(isPro: cachedPro, lastVerifiedAt: Date()), forKey: .proEntitlement)
    }
    let log = AppLog()
    return AppEnvironment(
        store: store,
        log: log,
        auth: MusicAuthService(log: log, initialStatus: .notDetermined),
        liveRepository: MusicKitRepository(log: log),
        storeClient: client
    )
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0 ..< 400 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("等待的条件没有成立")
}

@MainActor
struct EntitlementStoreTests {
    // MARK: 购买

    @Test func purchaseSuccessUnlocksProAndUpdatesCache() async throws {
        let h = try Harness()
        await h.entitlements.start()
        #expect(h.entitlements.isDetermined)
        #expect(!h.entitlements.isPro)
        #expect(h.entitlements.product == StoreProduct(id: proID, displayName: "MusicMate Pro", displayPrice: "$2.99"))

        await h.entitlements.purchase()

        #expect(h.entitlements.isPro)
        #expect(h.entitlements.purchaseState == .idle)
        #expect(h.client.purchaseCount == 1)
        #expect(h.cached?.isPro == true)
        #expect(h.cached?.lastVerifiedAt != nil)
        #expect(h.reports == [false, true])
    }

    @Test func pendingPurchaseUnlocksWhenApproved() async throws {
        let h = try Harness()
        await h.entitlements.start()
        h.client.purchaseResult = .success(.pending)

        await h.entitlements.purchase()
        #expect(h.entitlements.purchaseState == .pending)
        #expect(!h.entitlements.isPro)

        // “询问购买”获批：交易更新送达后重新核对。
        h.client.entitled = [proID]
        h.client.emit()
        try await waitUntil { h.entitlements.isPro }
        #expect(h.entitlements.purchaseState == .idle)
        #expect(h.reports == [false, true])
    }

    @Test(arguments: [false, true])
    func userCancelKeepsIdleWithoutMessage(thrown: Bool) async throws {
        let h = try Harness()
        await h.entitlements.start()
        h.client.purchaseResult = thrown ? .failure(StoreClientError.userCancelled) : .success(.userCancelled)

        await h.entitlements.purchase()

        #expect(h.entitlements.purchaseState == .idle)
        #expect(!h.entitlements.isPro)
        #expect(h.reports == [false])
    }

    @Test func failedPurchaseShowsMessageAndRetryCanSucceed() async throws {
        let h = try Harness()
        await h.entitlements.start()
        h.client.purchaseResult = .failure(StoreClientError.network)

        await h.entitlements.purchase()
        guard case .failed(let message) = h.entitlements.purchaseState else {
            Issue.record("应为 failed，实际 \(h.entitlements.purchaseState)")
            return
        }
        #expect(!message.isEmpty)
        #expect(!h.entitlements.isPro)

        h.client.purchaseResult = .success(.purchased)
        await h.entitlements.purchase()
        #expect(h.entitlements.isPro)
        #expect(h.entitlements.purchaseState == .idle)
        #expect(h.client.purchaseCount == 2)
    }

    @Test func unverifiedPurchaseDoesNotUnlock() async throws {
        let h = try Harness()
        await h.entitlements.start()
        h.client.purchaseResult = .success(.unverified)

        await h.entitlements.purchase()

        guard case .failed = h.entitlements.purchaseState else {
            Issue.record("应为 failed，实际 \(h.entitlements.purchaseState)")
            return
        }
        #expect(!h.entitlements.isPro)
        #expect(h.cached?.isPro == false)
    }

    // MARK: 退款 / 撤销与缓存

    @Test func refundRevokesProAndRevertsProThemeOnlyAfterDetermination() async throws {
        let client = FakeStoreClient()
        client.entitled = [proID]
        let env = try makeEnvironment(cachedPro: true, client: client)
        #expect(env.themes.apply(themeID: BuiltInThemes.vinylID))
        #expect(env.entitlements.isPro)
        #expect(!env.entitlements.isDetermined)

        await env.entitlements.start()
        #expect(env.entitlements.isDetermined)
        #expect(env.entitlements.isPro)
        #expect(env.themes.activeThemeID == BuiltInThemes.vinylID)
        #expect(env.themes.notice == nil)

        // 退款：currentEntitlements 不再包含它，交易更新（revocationDate 非空）送达。
        client.entitled = []
        client.emit(revoked: true)
        try await waitUntil { !env.entitlements.isPro }

        #expect(env.entitlements.isDetermined)
        #expect(env.themes.activeThemeID == BuiltInThemes.defaultID)
        #expect(env.themes.notice == .proThemeRevoked(themeName: BuiltInThemes.vinyl.displayName))
        #expect(env.store.load(ProEntitlement.self, forKey: .proEntitlement)?.isPro == false)
    }

    @Test func cachedNonProIsDisplayOnlyAndNeverReverts() async throws {
        // 缓存说不是 Pro、却选着 Pro 主题（例如上次核对后才在别的设备买的）：核对前不回退，核对确认是 Pro 后也不回退。
        let client = FakeStoreClient()
        let env = try makeEnvironment(cachedPro: false, client: client)
        #expect(env.themes.apply(themeID: BuiltInThemes.neonID))
        #expect(!env.entitlements.isPro)
        #expect(!env.entitlements.isDetermined)
        #expect(!env.entitlements.isUnlocked(.premiumThemes))
        #expect(env.themes.activeThemeID == BuiltInThemes.neonID)

        client.entitled = [proID]
        await env.entitlements.start()

        #expect(env.entitlements.isPro)
        #expect(env.themes.activeThemeID == BuiltInThemes.neonID)
        #expect(env.themes.notice == nil)
    }

    @Test func cachedProIsDisplayedUntilVerificationSaysOtherwise() async throws {
        let client = FakeStoreClient()
        let env = try makeEnvironment(cachedPro: true, client: client)
        #expect(env.themes.apply(themeID: BuiltInThemes.paperID))
        #expect(env.entitlements.isPro)
        #expect(env.entitlements.isUnlocked(.alternateIcons))
        #expect(env.themes.activeThemeID == BuiltInThemes.paperID)

        await env.entitlements.start()

        #expect(env.entitlements.isDetermined)
        #expect(!env.entitlements.isPro)
        #expect(env.themes.activeThemeID == BuiltInThemes.defaultID)
        #expect(env.themes.notice == .proThemeRevoked(themeName: BuiltInThemes.paper.displayName))
    }

    // MARK: 恢复购买

    @Test func restoreUnlocksPreviousPurchase() async throws {
        let h = try Harness()
        await h.entitlements.start()
        h.client.entitledAfterSync = [proID]

        await h.entitlements.restore()

        #expect(h.client.syncCount == 1)
        #expect(h.entitlements.isPro)
        #expect(h.entitlements.restoreMessage == nil)
        #expect(!h.entitlements.isRestoring)
        #expect(h.cached?.isPro == true)
        #expect(h.reports == [false, true])
    }

    @Test func restoreWithoutPurchaseExplains() async throws {
        let h = try Harness()
        await h.entitlements.start()

        await h.entitlements.restore()

        #expect(!h.entitlements.isPro)
        #expect(h.entitlements.restoreMessage?.isEmpty == false)
        #expect(!h.entitlements.isRestoring)
    }

    @Test func restoreCancelledIsSilentAndFailureExplains() async throws {
        let h = try Harness()
        await h.entitlements.start()

        h.client.syncError = StoreClientError.userCancelled
        await h.entitlements.restore()
        #expect(h.entitlements.restoreMessage == nil)

        h.client.syncError = StoreClientError.network
        await h.entitlements.restore()
        #expect(h.entitlements.restoreMessage?.isEmpty == false)
        #expect(!h.entitlements.isRestoring)
        #expect(!h.entitlements.isPro)
    }

    // MARK: 功能门控与商品

    @Test func isUnlockedFollowsProForEveryFeature() async throws {
        let h = try Harness()
        await h.entitlements.start()
        for feature in ProFeature.allCases {
            #expect(!h.entitlements.isUnlocked(feature), "\(feature)")
            #expect(!feature.title.isEmpty && !feature.detail.isEmpty, "\(feature)")
        }

        await h.entitlements.purchase()

        for feature in ProFeature.allCases {
            #expect(h.entitlements.isUnlocked(feature), "\(feature)")
        }
    }

    @Test func productIDIsBundleIDPlusPro() {
        #expect(proID == (Bundle.main.bundleIdentifier ?? "") + ".pro")
        #expect(proID.hasSuffix(".musicmate.pro"))
    }

    @Test func productLoadFailureCanBeRetried() async throws {
        let h = try Harness()
        h.client.productsError = StoreClientError.network
        await h.entitlements.start()
        #expect(h.entitlements.product == nil)
        #expect(h.entitlements.isProductUnavailable)

        h.client.productsError = nil
        await h.entitlements.loadProduct()
        #expect(h.entitlements.product?.displayPrice == "$2.99")
        #expect(!h.entitlements.isProductUnavailable)
    }

    #if DEBUG_PANEL
    @Test func simulatedProOverridesWithoutTouchingCache() throws {
        let h = try Harness()
        h.entitlements.simulatedPro = true
        #expect(h.entitlements.isPro)
        #expect(h.entitlements.isDetermined)
        h.entitlements.simulatedPro = false
        #expect(!h.entitlements.isPro)
        #expect(h.reports == [true, false])

        h.entitlements.simulatedPro = nil
        #expect(!h.entitlements.isDetermined)
        #expect(h.cached == nil)
    }
    #endif
}

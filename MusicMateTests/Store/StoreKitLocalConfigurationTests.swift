import Foundation
import MusicMateCore
import StoreKit
import StoreKitTest
import Testing
@testable import MusicMate

// E2E-16（1.0 完成标准“模拟器里走通 StoreKit 本地配置购买”）：用仓库里的本地 StoreKit 配置
// `Config/Products.storekit`（SKTestSession）驱动**真实的** `StoreKitClient` + `EntitlementStore`：
// 取商品、购买、询问购买、退款、清空交易（删除重装后没有购买）。只在 App 单测的宿主进程里跑（模拟器）；
// 真实沙盒账户、TestFlight 与系统购买弹窗不在这里，仍待真机（M0 S1–S9）。
//
// 已知环境问题：xcodebuild 命令行跑测试时，不会在启动测试宿主之前把 .storekit 同步给模拟器的 storekitd
// （Apple 开发者论坛 thread/826971，FB22237318）。实测：首个宿主进程里 SKTestSession 能取商品、能管理交易，
// 但 App 内购买落到正式 App Store（会拉起账户登录），一直不返回；宿主进程重启后（storekitd 里已有 SKTestSession
// 写入的配置）购买、询问购买、退款、清空交易都实际跑通过。所以购买最多等 10 秒，不返回就记为已知问题、结束该用例，
// 同一进程里后面的用例不再发起购买（避免挂起的购买一个个堆到时间上限、连带重启宿主）。

/// 仓库里的本地 StoreKit 配置（scheme 的运行动作引用的也是它）。
private let storeKitConfigurationURL = URL(filePath: #filePath)
    .deletingLastPathComponent() // MusicMateTests/Store
    .deletingLastPathComponent() // MusicMateTests
    .deletingLastPathComponent() // 仓库根目录
    .appending(path: "Config/Products.storekit")

/// 配置文件里声明的商品 ID（Bundle ID 前缀改过而配置没跟着改时，失败信息直接指出来）。
private func configuredProductIDs() throws -> [String] {
    let data = try Data(contentsOf: storeKitConfigurationURL)
    let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    let products = json?["products"] as? [[String: Any]] ?? []
    return products.compactMap { $0["productID"] as? String }
}

/// 真实 StoreKit（`StoreKitClient`）+ 临时目录里的 EntitlementStore（每个实例一个新目录，相当于全新安装的 App 容器）；
/// 记录 `onDeterminedChange` 的回调。
@MainActor
private final class LiveHarness {
    let entitlements: EntitlementStore
    private(set) var reports: [Bool] = []

    init() {
        let store = JSONFileStore(directory: URL.temporaryDirectory.appending(
            path: "StoreKitLocalConfigurationTests/\(UUID().uuidString)", directoryHint: .isDirectory
        ))
        entitlements = EntitlementStore(client: StoreKitClient(), store: store, log: AppLog())
        entitlements.onDeterminedChange = { [unowned self] isPro in self.reports.append(isPro) }
    }

    var productID: String { entitlements.productID }
}

/// 直接监听 `Transaction.updates`（不经产品代码），记下这个商品是否收到带撤销日期的交易更新：
/// 用来区分“StoreKit 没有推送”与“产品代码没有处理”。
@MainActor
private final class RevocationProbe {
    private(set) var didReceiveRevocation = false
    private var listener: Task<Void, Never>?

    func start(productID: String) {
        listener = Task { [weak self] in
            for await result in StoreKit.Transaction.updates {
                let transaction = result.unsafePayloadValue
                guard transaction.productID == productID, transaction.revocationDate != nil else { continue }
                self?.didReceiveRevocation = true
            }
        }
    }

    func stop() {
        listener?.cancel()
    }
}

/// 只在主线程上读写的结果盒：单独的任务把异步调用的结果放进来，测试轮询它。
@MainActor
private final class ResultBox<Value> {
    var value: Value?
}

/// 轮询等待条件成立（交易更新经 `Transaction.updates` 异步送达）：每 20 ms 查一次，超时记一条失败。
@MainActor
private func waitUntil(
    _ description: String,
    timeout: Duration = .seconds(10),
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while true {
        if condition() { return }
        if clock.now >= deadline { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    Issue.record("等待超时（\(timeout)）：\(description)", sourceLocation: sourceLocation)
}

/// 在单独的任务里跑一次异步 StoreKit 查询并轮询等它返回；超时记一条失败（指出卡在哪一步）并返回 nil。
@MainActor
private func awaitWithTimeout<T>(
    _ step: String,
    timeout: Duration = .seconds(10),
    sourceLocation: SourceLocation = #_sourceLocation,
    _ operation: @escaping @MainActor @Sendable () async -> T
) async throws -> T? {
    let box = ResultBox<T>()
    let task = Task { @MainActor in box.value = await operation() }
    try await waitUntil("\(step)没有返回", timeout: timeout, sourceLocation: sourceLocation) { box.value != nil }
    if box.value == nil { task.cancel() }
    return box.value
}

/// 本进程里 App 内购买是否已判定不可用（见文件开头的已知环境问题）。判定一次后，后面的用例不再发起购买。
@MainActor private var purchaseUnavailableInThisProcess = false

/// 经 `EntitlementStore.purchase()`（真实 `StoreKitClient`）发起购买，最多等 10 秒。
/// 返回 false 时已记为已知问题，调用方结束用例（后面的检查都依赖这笔购买）。
@MainActor
private func purchaseOrRecordKnownIssue(
    _ h: LiveHarness,
    sourceLocation: SourceLocation = #_sourceLocation
) async -> Bool {
    if !purchaseUnavailableInThisProcess {
        let finished = ResultBox<Bool>()
        Task { @MainActor in
            await h.entitlements.purchase()
            finished.value = true
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        while finished.value == nil, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        if finished.value != nil { return true }
        purchaseUnavailableInThisProcess = true
    }
    await withKnownIssue(
        "本宿主进程里 App 内购买不可用：xcodebuild 命令行没有先把 .storekit 同步给 storekitd，购买落到正式 App Store（FB22237318）",
        sourceLocation: sourceLocation
    ) {
        Issue.record("购买 10 秒内没有返回（或本进程已判定购买不可用），依赖这笔购买的检查没有执行", sourceLocation: sourceLocation)
    }
    return false
}

/// SKTestSession 是进程级的全局状态：用例依次执行（`.serialized`），每个用例开始时重置设置、关掉弹窗、清空交易。
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct StoreKitLocalConfigurationTests {
    let session: SKTestSession

    init() throws {
        session = try SKTestSession(contentsOf: storeKitConfigurationURL)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
    }

    /// 本地会话里这个商品的交易。
    private func sessionTransactions(for productID: String) -> [SKTestTransaction] {
        session.allTransactions().filter { $0.productIdentifier == productID }
    }

    // MARK: ① 商品

    @Test func loadsProProductMatchingBundleID() async throws {
        let h = LiveHarness()
        let bundleID = try #require(Bundle.main.bundleIdentifier)
        #expect(h.productID == bundleID + ".pro")
        let configured = try configuredProductIDs()
        #expect(
            configured.contains(h.productID),
            "Config/Products.storekit 里没有 \(h.productID)（BUNDLE_ID_PREFIX 改过而配置没跟着改？）"
        )

        await h.entitlements.start()

        #expect(h.entitlements.isDetermined)
        #expect(!h.entitlements.isPro)
        #expect(!h.entitlements.isProductUnavailable)
        let product = try #require(h.entitlements.product)
        #expect(product.id == h.productID)
        #expect(product.displayName == "MusicMate Pro")
        #expect(product.displayPrice.contains("2.99"), "displayPrice = \(product.displayPrice)")
    }

    // MARK: ② 购买

    @Test func purchaseIsVerifiedAndUnlocksPro() async throws {
        let h = LiveHarness()
        await h.entitlements.start()
        try #require(h.entitlements.isDetermined && !h.entitlements.isPro)

        guard await purchaseOrRecordKnownIssue(h) else { return }

        // StoreKitClient 只在交易通过验证、未撤销时返回 .purchased；没通过验证会是 .failed，不解锁。
        #expect(h.entitlements.purchaseState == .idle)
        #expect(h.entitlements.isPro)
        #expect(h.reports == [false, true])
        #expect(sessionTransactions(for: h.productID).count == 1)

        // 交易本身：StoreKit 验证通过、未撤销、非消耗型。
        let productID = h.productID
        let latestResult = try await awaitWithTimeout("Transaction.latest(for:)") {
            await StoreKit.Transaction.latest(for: productID)
        }
        let latest = try #require(latestResult.flatMap { $0 })
        guard case .verified(let transaction) = latest else {
            Issue.record("这笔购买没有通过 StoreKit 验证")
            return
        }
        #expect(transaction.productType == .nonConsumable)
        #expect(transaction.revocationDate == nil)

        // 启动时的核对路径（Transaction.currentEntitlements）同样认它。
        await h.entitlements.refresh()
        #expect(h.entitlements.isPro)
    }

    // MARK: ③ 询问购买

    @Test func askToBuyIsPendingUntilApprovedThenUnlocksViaTransactionUpdates() async throws {
        session.askToBuyEnabled = true
        let h = LiveHarness()
        await h.entitlements.start()

        guard await purchaseOrRecordKnownIssue(h) else { return }

        #expect(h.entitlements.purchaseState == .pending)
        #expect(!h.entitlements.isPro)
        // 待批准的交易不算拥有：重新核对仍是非 Pro。
        await h.entitlements.refresh()
        #expect(!h.entitlements.isPro)

        var request: SKTestTransaction?
        try await waitUntil("本地会话里出现待批准的询问购买") {
            request = sessionTransactions(for: h.productID).first { $0.pendingAskToBuyConfirmation }
            return request != nil
        }
        let pending = try #require(request)
        try session.approveAskToBuyTransaction(identifier: pending.identifier)

        // 获批的交易经 Transaction.updates 送达 → EntitlementStore 重新核对 → Pro。
        try await waitUntil("询问购买获批后经交易更新变为 Pro") { h.entitlements.isPro }
        #expect(h.entitlements.purchaseState == .idle)
        #expect(h.reports == [false, true])
    }

    // MARK: ④ 退款

    @Test func refundRevokesPro() async throws {
        let h = LiveHarness()
        let probe = RevocationProbe()
        probe.start(productID: h.productID)
        defer { probe.stop() }
        await h.entitlements.start()
        guard await purchaseOrRecordKnownIssue(h) else { return }
        try #require(h.entitlements.isPro)
        let purchase = try #require(sessionTransactions(for: h.productID).first)

        // 非消耗型用退款（expireSubscription 只适用于自动续期订阅）。
        try session.refundTransaction(identifier: purchase.identifier)

        // 真机上退款经 Transaction.updates 推送，EntitlementStore 随即重新核对、回到非 Pro。
        // 本地会话的退款推送不稳定：同一宿主进程里先跑过询问购买时，曾 10 秒内收不到推送；新进程里先跑时收到了。
        await withKnownIssue("SKTestSession 的退款有时不经 Transaction.updates 推送", isIntermittent: true) {
            try await waitUntil("退款经 Transaction.updates 送达（直接监听）", timeout: .seconds(5)) {
                probe.didReceiveRevocation
            }
        }
        if probe.didReceiveRevocation {
            // StoreKit 推送了退款：EntitlementStore 必须经交易更新自己回到非 Pro（产品逻辑，不算已知问题）。
            try await waitUntil("退款后 EntitlementStore 经交易更新回到非 Pro") { !h.entitlements.isPro }
        }

        // 启动时 / 恢复购买后的核对路径（Transaction.currentEntitlements）不再认这笔交易 → 非 Pro；最新交易带撤销日期。
        await h.entitlements.refresh()
        #expect(!h.entitlements.isPro)
        #expect(h.reports == [false, true, false])
        let productID = h.productID
        let latestResult = try await awaitWithTimeout("Transaction.latest(for:)") {
            await StoreKit.Transaction.latest(for: productID)
        }
        #expect(latestResult.flatMap { $0 }?.unsafePayloadValue.revocationDate != nil)
    }

    // MARK: ⑤ 清空交易（删除重装后没有购买）

    @Test func clearedTransactionsMeanNotProAfterReinstall() async throws {
        let installed = LiveHarness()
        await installed.entitlements.start()
        guard await purchaseOrRecordKnownIssue(installed) else { return }
        try #require(installed.entitlements.isPro)

        session.clearTransactions()
        #expect(sessionTransactions(for: installed.productID).isEmpty)

        // 重装：新的 App 容器（没有权益缓存）、新的 StoreKitClient，启动核对 → 已确定、非 Pro。
        let reinstalled = LiveHarness()
        await reinstalled.entitlements.start()
        #expect(reinstalled.entitlements.isDetermined)
        #expect(!reinstalled.entitlements.isPro)
        #expect(reinstalled.reports == [false])
        // 仍在运行的旧实例重新核对也得到非 Pro。
        await installed.entitlements.refresh()
        #expect(!installed.entitlements.isPro)
    }
}

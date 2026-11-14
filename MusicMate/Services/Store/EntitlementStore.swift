import Foundation
import MusicMateCore
import Observation

/// Pro 权益（PRD 1.4：一次性买断的非消耗型内购，StoreKit 2）。AppEnvironment 持有唯一实例。
///
/// - 唯一的 Pro 状态源。门控只出现在自有增值功能（`ProFeature`）的入口，用 `isUnlocked(_:)`；
///   **播放链路（授权、搜索、播放、队列、资料库浏览）不得引用本类型，也不得出现付费墙**（审核条款 4.5.2(i)）。
/// - 本次启动首次核对 StoreKit 之前（`isDetermined == false`），`isPro` 取上次缓存的 `ProEntitlement`，只用于显示；
///   回退类操作（主题、图标）只在权益已确定后经 `onDeterminedChange` 触发。
/// - 只认已验证且未撤销的交易：退款 / 撤销经交易更新送达后重新核对，`isPro` 随即变为 false。
/// - 经 `StoreClient` 访问 StoreKit（实时实现 `StoreKitClient`，单测注入假的）。
@MainActor
@Observable
final class EntitlementStore {
    nonisolated enum PurchaseState: Hashable, Sendable {
        case idle
        /// 购买进行中（系统购买弹窗）。
        case purchasing
        /// 等待批准（家长“询问购买”、需要额外验证的付款），获批后经交易更新自动解锁。
        case pending
        /// 购买没有完成；关联值是界面文案。
        case failed(String)
    }

    /// Pro 的商品 ID：`<Bundle ID>.pro`。
    let productID: String
    /// 商品信息（显示名、本地化价格）；加载前或加载失败时为 nil。
    private(set) var product: StoreProduct?
    /// 商品信息加载失败（离线、商店不可用），界面提供重试（`loadProduct()`）。
    private(set) var isProductUnavailable = false
    private(set) var purchaseState: PurchaseState = .idle
    /// 恢复购买进行中。
    private(set) var isRestoring = false
    /// 恢复购买的结果提示（没有找到可恢复的购买、失败原因）；解锁或再次恢复时清空。
    private(set) var restoreMessage: String?

    /// 本次启动 StoreKit 核对（或已验证的购买）的结果；nil 表示尚未核对。
    private var verifiedIsPro: Bool?
    /// 上次核对结果的缓存，只在尚未核对时用于显示。
    private var cachedIsPro: Bool

    /// 权益已确定后回调当前的 `isPro`：首次确定时一次，之后每次变化一次。缓存不算确定。
    /// AppEnvironment 用它回退需要 Pro 的主题（与图标）。
    @ObservationIgnored var onDeterminedChange: (@MainActor (Bool) -> Void)?

    @ObservationIgnored private let client: any StoreClient
    @ObservationIgnored private let store: JSONFileStore
    @ObservationIgnored private let log: AppLog
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    /// 每次核对 / 购买成功递增；结果回来时已不是最新的核对就丢弃，避免旧结果覆盖新结果。
    @ObservationIgnored private var verificationGeneration = 0
    @ObservationIgnored private var lastReported: Bool?

    /// 默认商品 ID：`Bundle.main.bundleIdentifier + ".pro"`。
    nonisolated static var defaultProductID: String {
        (Bundle.main.bundleIdentifier ?? "com.example.musicmate") + ".pro"
    }

    init(client: any StoreClient, store: JSONFileStore, log: AppLog, productID: String = EntitlementStore.defaultProductID) {
        self.client = client
        self.store = store
        self.log = log
        self.productID = productID
        self.cachedIsPro = store.load(ProEntitlement.self, forKey: .proEntitlement)?.isPro ?? false
    }

    // MARK: 状态

    /// 是否拥有 Pro。尚未确定时为上次缓存的结果（只用于显示）。
    var isPro: Bool {
        #if DEBUG_PANEL
        if let simulatedPro { return simulatedPro }
        #endif
        return verifiedIsPro ?? cachedIsPro
    }

    /// 本次启动是否已经核对过 StoreKit（DEBUG_PANEL 下模拟 Pro / 非 Pro 也算已确定）。
    var isDetermined: Bool {
        #if DEBUG_PANEL
        if simulatedPro != nil { return true }
        #endif
        return verifiedIsPro != nil
    }

    /// 该功能当前是否可用。全部增值功能随 Pro 一次解锁。
    func isUnlocked(_ feature: ProFeature) -> Bool {
        switch feature {
        case .importThemes, .premiumThemes, .alternateIcons, .smartRules: isPro
        }
    }

    // MARK: 生命周期

    /// 启动时调用一次（AppEnvironment.start）：先开始监听交易更新（其他设备购买、退款 / 撤销、“询问购买”获批），
    /// 再核对当前权益、加载商品信息。
    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        let updates = client.transactionUpdates()
        updatesTask = Task { [weak self] in
            for await update in updates {
                guard let self else { return }
                await self.handle(update)
            }
        }
        await refresh()
        await loadProduct()
    }

    /// 重新核对当前权益（只认已验证、未撤销的交易），结果写回缓存。
    func refresh() async {
        verificationGeneration += 1
        let generation = verificationGeneration
        let owned = await client.currentEntitlements()
        guard generation == verificationGeneration else { return }
        applyVerified(owned.contains(productID))
    }

    /// 加载商品信息（显示名、本地化价格）。已加载过则不再请求。
    func loadProduct() async {
        guard product == nil else { return }
        isProductUnavailable = false
        do {
            product = try await client.products(for: [productID]).first { $0.id == productID }
            if product == nil {
                isProductUnavailable = true
                log.error(.store, "pro product not found")
            }
        } catch {
            isProductUnavailable = true
            log.error(.store, "load product failed: \(AppLog.code(of: error))")
        }
    }

    // MARK: 购买与恢复

    /// 购买 Pro。结果反映在 `purchaseState` 与 `isPro`；用户取消不提示。
    func purchase() async {
        guard purchaseState != .purchasing, !isRestoring else { return }
        purchaseState = .purchasing
        restoreMessage = nil
        do {
            switch try await client.purchase(productID: productID) {
            case .purchased:
                log.info(.store, "purchase completed")
                verificationGeneration += 1
                applyVerified(true)
                purchaseState = .idle
            case .pending:
                log.info(.store, "purchase pending")
                purchaseState = .pending
            case .userCancelled:
                log.info(.store, "purchase cancelled")
                purchaseState = .idle
            case .unverified:
                log.error(.store, "purchase unverified")
                purchaseState = .failed(String(localized: "无法验证这笔购买。请稍后点“恢复购买”再试。"))
            }
        } catch StoreClientError.userCancelled {
            log.info(.store, "purchase cancelled")
            purchaseState = .idle
        } catch {
            log.error(.store, "purchase failed: \(AppLog.code(of: error))")
            purchaseState = .failed(Self.message(for: error, fallback: String(localized: "购买没有完成，请稍后重试。")))
        }
    }

    /// 恢复购买：与 App Store 同步交易（可能要求登录 Apple 账户），再核对权益。
    func restore() async {
        guard !isRestoring, purchaseState != .purchasing else { return }
        isRestoring = true
        restoreMessage = nil
        defer { isRestoring = false }
        do {
            try await client.sync()
        } catch StoreClientError.userCancelled {
            log.info(.store, "restore cancelled")
            return
        } catch {
            log.error(.store, "restore failed: \(AppLog.code(of: error))")
            restoreMessage = Self.message(for: error, fallback: String(localized: "恢复购买没有完成，请稍后重试。"))
            return
        }
        await refresh()
        if verifiedIsPro == true {
            log.info(.store, "restore completed")
        } else {
            log.info(.store, "restore found no purchase")
            restoreMessage = String(localized: "没有找到可恢复的 Pro 购买。请确认登录的是当初购买时使用的 Apple 账户。")
        }
    }

    // MARK: 内部

    private func handle(_ update: StoreTransactionUpdate) async {
        guard update.productID == productID else { return }
        log.info(.store, "transaction update: verified=\(update.isVerified) revoked=\(update.isRevoked)")
        await refresh()
    }

    /// 记下 StoreKit 确认的权益、写回缓存，必要时回调。
    private func applyVerified(_ isPro: Bool) {
        if verifiedIsPro != isPro {
            log.info(.store, "entitlement verified: pro=\(isPro)")
        }
        verifiedIsPro = isPro
        cachedIsPro = isPro
        if isPro {
            if purchaseState != .purchasing { purchaseState = .idle }
            restoreMessage = nil
        }
        do {
            try store.save(ProEntitlement(isPro: isPro, lastVerifiedAt: Date()), forKey: .proEntitlement)
        } catch {
            log.error(.store, "save pro entitlement failed: \(AppLog.code(of: error))")
        }
        reportIfNeeded()
    }

    /// 权益已确定且与上次回调不同（含首次确定）时回调。
    private func reportIfNeeded() {
        guard isDetermined else { return }
        let current = isPro
        guard current != lastReported else { return }
        lastReported = current
        onDeterminedChange?(current)
    }

    private static func message(for error: any Error, fallback: String) -> String {
        switch error as? StoreClientError {
        case .productUnavailable?: String(localized: "暂时无法获取 Pro 的商品信息，请稍后重试。")
        case .purchaseNotAllowed?: String(localized: "这台设备不允许 App 内购买（可能受“屏幕使用时间”限制）。")
        case .network?: String(localized: "网络连接不可用，请检查网络后重试。")
        default: fallback
        }
    }

    // MARK: 调试

    #if DEBUG_PANEL
    @ObservationIgnored private var simulatedProStorage: Bool?

    /// 调试面板：模拟 Pro（true）/ 非 Pro（false），nil 用真实状态。模拟值视为已确定（会触发主题回退），不写缓存。
    var simulatedPro: Bool? {
        get {
            access(keyPath: \.simulatedPro)
            return simulatedProStorage
        }
        set {
            withMutation(keyPath: \.simulatedPro) { simulatedProStorage = newValue }
            log.debug(.debug, "simulated pro: \(newValue.map { String($0) } ?? "off")")
            reportIfNeeded()
        }
    }
    #endif
}

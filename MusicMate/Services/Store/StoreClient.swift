import Foundation
import StoreKit

// MARK: - 抽象（EntitlementStore 只经它访问 StoreKit，单测注入假的实现）

/// 商品信息（只取界面需要的部分；与 StoreKit 的 `Product` 解耦，单测可直接构造）。
nonisolated struct StoreProduct: Hashable, Sendable {
    let id: String
    let displayName: String
    /// 本地化价格（含货币符号）。
    let displayPrice: String
}

/// 一次购买的结果。
nonisolated enum StorePurchaseResult: Hashable, Sendable {
    /// 交易已通过验证且未被撤销（已 finish）。
    case purchased
    /// 等待批准（家长“询问购买”、需要额外验证的付款），获批后经交易更新送达。
    case pending
    /// 用户在系统购买弹窗里取消。
    case userCancelled
    /// 交易没有通过 StoreKit 验证，不解锁。
    case unverified
}

/// 交易更新（其他设备购买、退款 / 撤销、“询问购买”获批、上次未完成的交易）。只含状态，不含用户信息。
nonisolated struct StoreTransactionUpdate: Hashable, Sendable {
    let productID: String
    let isVerified: Bool
    /// `revocationDate != nil`：已退款或被撤销。
    let isRevoked: Bool
}

/// StoreKit 错误的归类（界面文案、日志都用它）。
nonisolated enum StoreClientError: Error, Hashable, Sendable {
    case userCancelled
    case productUnavailable
    /// 设备不允许 App 内购买（屏幕使用时间等）。
    case purchaseNotAllowed
    case network
    /// 其他错误；`code` 只含错误码（`AppLog.code(of:)`）。
    case other(code: String)
}

/// StoreKit 2 的最小抽象。
@MainActor
protocol StoreClient: AnyObject {
    /// 按 ID 取商品信息；不存在的 ID 不在结果里。
    func products(for ids: [String]) async throws -> [StoreProduct]
    /// 发起购买（系统购买弹窗）。用户取消可能返回 `.userCancelled`，也可能抛 `StoreClientError.userCancelled`。
    func purchase(productID: String) async throws -> StorePurchaseResult
    /// 当前拥有的商品 ID：只含已验证且 `revocationDate == nil` 的交易（退款 / 撤销即不再包含）。
    func currentEntitlements() async -> Set<String>
    /// 交易更新流。整个进程只取一次（EntitlementStore.start），要尽早开始监听。
    func transactionUpdates() -> AsyncStream<StoreTransactionUpdate>
    /// 恢复购买：与 App Store 同步交易（`AppStore.sync()`，可能要求登录）。
    func sync() async throws
}

// MARK: - StoreKit 2 实现

/// 实时实现。创建时不访问 StoreKit；单测下 AppEnvironment 不会调用它。
@MainActor
final class StoreKitClient: StoreClient {
    private var loadedProducts: [String: Product] = [:]

    func products(for ids: [String]) async throws -> [StoreProduct] {
        let products: [Product]
        do {
            products = try await Product.products(for: ids)
        } catch {
            throw Self.map(error)
        }
        for product in products {
            loadedProducts[product.id] = product
        }
        return products.map { StoreProduct(id: $0.id, displayName: $0.displayName, displayPrice: $0.displayPrice) }
    }

    func purchase(productID: String) async throws -> StorePurchaseResult {
        if loadedProducts[productID] == nil {
            _ = try await products(for: [productID])
        }
        guard let product = loadedProducts[productID] else { throw StoreClientError.productUnavailable }
        let result: Product.PurchaseResult
        do {
            result = try await product.purchase()
        } catch {
            throw Self.map(error)
        }
        switch result {
        case .success(let verification):
            guard case .verified(let transaction) = verification else { return .unverified }
            await transaction.finish()
            return transaction.revocationDate == nil ? .purchased : .unverified
        case .pending:
            return .pending
        case .userCancelled:
            return .userCancelled
        @unknown default:
            // 未知结果按“未完成”处理；若实际已成交，会经交易更新送达。
            return .userCancelled
        }
    }

    func currentEntitlements() async -> Set<String> {
        var owned: Set<String> = []
        for await result in Transaction.currentEntitlements {
            // 只认通过验证、没有被退款 / 撤销的交易。
            guard case .verified(let transaction) = result, transaction.revocationDate == nil else { continue }
            owned.insert(transaction.productID)
        }
        return owned
    }

    func transactionUpdates() -> AsyncStream<StoreTransactionUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: StoreTransactionUpdate.self)
        let task = Task {
            for await result in Transaction.updates {
                let transaction = result.unsafePayloadValue
                var isVerified = false
                if case .verified = result {
                    isVerified = true
                    await transaction.finish()
                }
                continuation.yield(StoreTransactionUpdate(
                    productID: transaction.productID,
                    isVerified: isVerified,
                    isRevoked: transaction.revocationDate != nil
                ))
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    func sync() async throws {
        do {
            try await AppStore.sync()
        } catch {
            throw Self.map(error)
        }
    }

    /// StoreKit / 购买错误 → `StoreClientError`。
    static func map(_ error: any Error) -> StoreClientError {
        if let error = error as? StoreClientError { return error }
        if let error = error as? StoreKitError {
            switch error {
            case .userCancelled: return .userCancelled
            case .networkError: return .network
            case .notAvailableInStorefront: return .productUnavailable
            default: return .other(code: AppLog.code(of: error))
            }
        }
        if let error = error as? Product.PurchaseError {
            switch error {
            case .purchaseNotAllowed: return .purchaseNotAllowed
            case .productUnavailable: return .productUnavailable
            default: return .other(code: AppLog.code(of: error))
            }
        }
        if error is URLError { return .network }
        return .other(code: AppLog.code(of: error))
    }
}

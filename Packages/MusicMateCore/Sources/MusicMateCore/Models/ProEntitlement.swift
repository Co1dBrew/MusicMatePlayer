import Foundation

/// Pro 权益的本地缓存（PRD 12.2）。真实状态以 StoreKit 为准；这里只记上次验证的结果，
/// 供 StoreKit 返回前先行显示。只经 `EntitlementStore` 读写，播放链路不得读取。
public struct ProEntitlement: Sendable, Hashable, Codable {
    /// 未购买、从未验证。
    ///
    /// 在可选值上下文里（如 `ProEntitlement?`）请写全 `ProEntitlement.none`，
    /// 单写 `.none` 会被当成 `Optional.none`。
    public static let none = ProEntitlement(isPro: false, lastVerifiedAt: nil)

    /// 是否拥有 Pro。
    public var isPro: Bool
    /// 上次经 StoreKit 验证的时间；`nil` 表示从未验证。
    public var lastVerifiedAt: Date?

    public init(isPro: Bool, lastVerifiedAt: Date? = nil) {
        self.isPro = isPro
        self.lastVerifiedAt = lastVerifiedAt
    }
}

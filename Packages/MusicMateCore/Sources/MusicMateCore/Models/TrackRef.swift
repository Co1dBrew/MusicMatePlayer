import Foundation

/// 曲目引用（PRD 12.2）。同一首歌在资料库（library）与曲库（catalog）中有两套 ID，
/// 所有引用曲目的地方都用 `TrackRef`。
///
/// - 至少一个 ID 有效：构造时不满足返回 `nil`，解码时不满足抛 `DecodingError`。
/// - 判断是否同一首歌请用 ``match(_:)``（比对顺序 ISRC → catalogId → libraryId）。
///   `==` 是逐字段相等：同一首歌的两个引用若 ID 补全程度不同，并不相等。
public struct TrackRef: Sendable, Hashable, Codable {
    /// 资料库 ID（如 `i.AbC123`），已去首尾空白。
    public let libraryId: String?
    /// 曲库 ID（如 `1440857781`），已去首尾空白。
    public let catalogId: String?
    /// 规范化后的 ISRC：12 位大写字母数字，不含空白与连字符。
    public let isrc: String?

    /// 规范化各 ID 后构造；没有任何有效 ID 时返回 `nil`。
    ///
    /// - `libraryId` / `catalogId`：去首尾空白，为空视为缺失。
    /// - `isrc`：去掉空白与连字符、字母转大写后须符合 `^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$`，否则视为缺失。
    public init?(libraryId: String? = nil, catalogId: String? = nil, isrc: String? = nil) {
        let libraryId = Self.normalizedID(libraryId)
        let catalogId = Self.normalizedID(catalogId)
        let isrc = Self.normalizedISRC(isrc)
        guard libraryId != nil || catalogId != nil || isrc != nil else { return nil }
        self.init(validLibraryId: libraryId, catalogId: catalogId, isrc: isrc)
    }

    /// 直接使用已规范化的值；调用方保证至少一个非 `nil`。
    private init(validLibraryId libraryId: String?, catalogId: String?, isrc: String?) {
        self.libraryId = libraryId
        self.catalogId = catalogId
        self.isrc = isrc
    }

    /// 判断两个引用是否指向同一首歌。
    ///
    /// 按 ISRC → catalogId → libraryId 的顺序，取**第一个双方都有的 ID 种类**比较：
    /// 相等为 `.same`，不等为 `.different`，其后的种类不再参与；没有共同的 ID 种类时为 `.undetermined`。
    public func match(_ other: TrackRef) -> TrackMatch {
        if let isrc, let otherISRC = other.isrc {
            return isrc == otherISRC ? .same : .different
        }
        if let catalogId, let otherCatalogId = other.catalogId {
            return catalogId == otherCatalogId ? .same : .different
        }
        if let libraryId, let otherLibraryId = other.libraryId {
            return libraryId == otherLibraryId ? .same : .different
        }
        return .undetermined
    }

    /// 用作字典键：按 ISRC → catalogId → libraryId 取第一个存在的 ID，
    /// 形如 `isrc:USAB12600001`、`catalog:1440857781`、`library:i.AbC123`。
    ///
    /// 注意：同一首歌两边拿到的 ID 种类不同时（如一边只有 libraryId、另一边只有 catalogId），
    /// key 也不同。去重请用 ``match(_:)``。
    public var preferredKey: String {
        if let isrc { return "isrc:" + isrc }
        if let catalogId { return "catalog:" + catalogId }
        // 不变式保证此时 libraryId 非空。
        return "library:" + (libraryId ?? "")
    }

    /// 合并补全 ID：每种 ID 优先用自身已有的值，缺失的才取 `other` 的。
    ///
    /// 不检查两者是否同一首歌，调用前应先确认 `match(other) != .different`。
    public func merged(with other: TrackRef) -> TrackRef {
        TrackRef(
            validLibraryId: libraryId ?? other.libraryId,
            catalogId: catalogId ?? other.catalogId,
            isrc: isrc ?? other.isrc
        )
    }

    // MARK: - 规范化

    /// 去首尾空白；为空返回 `nil`。
    private static func normalizedID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// ISRC 规范化：去掉所有空白与连字符（含 Unicode 破折号类字符），字母转大写；
    /// 结果须符合 `^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$`，否则返回 `nil`。
    /// 只接受 ASCII，避免 `ß` 之类字符大写后“变成”合法 ISRC。
    static func normalizedISRC(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(12)
        for scalar in raw.unicodeScalars {
            if scalar.properties.isWhitespace || scalar.properties.generalCategory == .dashPunctuation {
                continue
            }
            guard scalar.isASCII else { return nil }
            let byte = UInt8(scalar.value)
            bytes.append(isASCIILowercase(byte) ? byte - 0x20 : byte)
        }
        guard bytes.count == 12,
              bytes[0..<2].allSatisfy(isASCIIUppercase),
              bytes[2..<5].allSatisfy({ isASCIIUppercase($0) || isASCIIDigit($0) }),
              bytes[5..<12].allSatisfy(isASCIIDigit)
        else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func isASCIIUppercase(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
    }

    private static func isASCIILowercase(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
    }

    private static func isASCIIDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case libraryId, catalogId, isrc
    }

    /// 与构造器同样规范化与校验；没有任何有效 ID 时抛 `DecodingError.dataCorrupted`。
    /// 编码时缺失的 ID 不写出。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let ref = try TrackRef(
            libraryId: container.decodeIfPresent(String.self, forKey: .libraryId),
            catalogId: container.decodeIfPresent(String.self, forKey: .catalogId),
            isrc: container.decodeIfPresent(String.self, forKey: .isrc)
        )
        guard let ref else {
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "TrackRef 至少需要一个有效 ID（libraryId / catalogId / isrc）"
            ))
        }
        self = ref
    }
}

/// ``TrackRef/match(_:)`` 的比对结果。
public enum TrackMatch: Sendable, Hashable {
    /// 第一个双方都有的 ID 种类相等：同一首歌。
    case same
    /// 第一个双方都有的 ID 种类不等：不是同一首歌。
    case different
    /// 双方没有共同的 ID 种类，无法判断。
    case undetermined
}

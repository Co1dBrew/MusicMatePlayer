import Foundation

/// 用 JSON 文件存取小型本地数据：每个 ``StoreKey`` 对应目录下一个 `<key>.json`。
///
/// - 写入原子化（`.atomic`）；JSON 按键排序，日期为 ISO 8601（只到秒），读写用同一配置。
/// - 读取绝不崩溃：文件不存在或读不了返回 `nil`；内容解码失败时把文件改名为
///   `<key>.corrupt-<UTC 时间戳>.json` 隔离后返回 `nil`。
/// - 同步文件 I/O，自身无可变状态；同一 key 的并发读写请由调用方串行化。
public struct JSONFileStore: Sendable {
    /// 存放文件的目录；不存在时在写入时创建。
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// 默认目录 `Application Support/MusicMate/Store`，不存在则创建。
    public static func defaultDirectory() throws -> URL {
        let fileManager = FileManager.default
        let directory = try fileManager
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "MusicMate/Store", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// 读取并解码 `key` 对应的文件。
    ///
    /// 文件不存在或无法读取（如设备尚未解锁）时返回 `nil`，文件保持原样；
    /// 解码失败时把文件隔离为 `<key>.corrupt-<UTC 时间戳>.json` 并返回 `nil`。
    public func load<T: Decodable>(_ type: T.Type, forKey key: StoreKey) -> T? {
        let url = fileURL(forKey: key)
        // 读取失败不代表内容损坏，不隔离。
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try Self.makeDecoder().decode(type, from: data)
        } catch {
            quarantine(url, key: key)
            return nil
        }
    }

    /// 编码后原子写入 `key` 对应的文件（目录不存在时先创建）。失败时抛错，原文件保持不变。
    ///
    /// `excludedFromBackup` 为 `true` 时，写入后把这个文件标记为不随 iCloud 或电脑备份（`isExcludedFromBackup`）。
    /// 原子写入会换掉原文件、标记随之丢失，所以要每次写入都传；标记失败不影响写入结果。
    public func save<T: Encodable>(_ value: T, forKey key: StoreKey, excludedFromBackup: Bool = false) throws {
        let data = try Self.makeEncoder().encode(value)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var url = fileURL(forKey: key)
        try data.write(to: url, options: .atomic)
        guard excludedFromBackup else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// 删除 `key` 对应的文件；文件本就不存在时不报错。
    public func remove(forKey key: StoreKey) throws {
        let fileManager = FileManager.default
        let url = fileURL(forKey: key)
        do {
            try fileManager.removeItem(at: url)
        } catch {
            if fileManager.fileExists(atPath: url.path(percentEncoded: false)) { throw error }
        }
    }

    /// 删除目录下全部 `.json` 文件（含已隔离的损坏文件），其他文件不动；目录不存在时什么也不做。
    /// 某个文件删除失败时继续删其余的，最后抛出第一个错误。
    public func removeAll() throws {
        let fileManager = FileManager.default
        let urls: [URL]
        do {
            urls = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch {
            if fileManager.fileExists(atPath: directory.path(percentEncoded: false)) { throw error }
            return
        }
        var firstError: (any Error)?
        for url in urls where url.pathExtension == "json" {
            do {
                try fileManager.removeItem(at: url)
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
    }

    /// `key` 对应的文件是否存在（不检查内容是否有效）。
    public func exists(forKey key: StoreKey) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(forKey: key).path(percentEncoded: false))
    }

    // MARK: - 内部

    /// `key` 对应的文件位置：`<directory>/<文件名主干>.json`。
    func fileURL(forKey key: StoreKey) -> URL {
        directory.appending(path: Self.fileStem(for: key) + ".json", directoryHint: .notDirectory)
    }

    /// 文件名主干：`rawValue` 中字母、数字、`.`、`-`、`_` 以外的字符（含 `/`）替换为 `_`，
    /// 保证文件落在 ``directory`` 内。
    static func fileStem(for key: StoreKey) -> String {
        String(key.rawValue.unicodeScalars.map { scalar -> Character in
            switch scalar {
            case "a"..."z", "A"..."Z", "0"..."9", ".", "-", "_": Character(scalar)
            default: "_"
            }
        })
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// 隔离文件名中的时间戳，形如 `20261112T081530Z`（UTC）。
    private static let quarantineTimestampStyle = Date.ISO8601FormatStyle(
        dateSeparator: .omitted,
        timeSeparator: .omitted,
        timeZone: .gmt
    )

    /// 把损坏文件改名隔离，留作排查；同名已存在时追加随机后缀。改名失败时静默放弃（下次读取会再试）。
    private func quarantine(_ url: URL, key: StoreKey) {
        let fileManager = FileManager.default
        let stem = "\(Self.fileStem(for: key)).corrupt-\(Date.now.formatted(Self.quarantineTimestampStyle))"
        var destination = directory.appending(path: stem + ".json", directoryHint: .notDirectory)
        if fileManager.fileExists(atPath: destination.path(percentEncoded: false)) {
            destination = directory.appending(
                path: "\(stem)-\(UUID().uuidString.prefix(8)).json",
                directoryHint: .notDirectory
            )
        }
        try? fileManager.moveItem(at: url, to: destination)
    }
}

/// ``JSONFileStore`` 的存储键，`rawValue` 用作文件名（`<rawValue>.json`）。
///
/// `rawValue` 应只含字母、数字、`.`、`-`、`_`（其他字符落盘时替换为 `_`）。新键用 extension 添加：
/// `extension StoreKey { static let smartRules = StoreKey(rawValue: "smartRules") }`。
public struct StoreKey: RawRepresentable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// 播放队列快照（``QueueSnapshot``）。
    public static let queueSnapshot = StoreKey(rawValue: "queueSnapshot")
    /// 当前外观（``ActiveAppearance``）。
    public static let activeAppearance = StoreKey(rawValue: "activeAppearance")
    /// Pro 权益缓存（``ProEntitlement``）。
    public static let proEntitlement = StoreKey(rawValue: "proEntitlement")
    /// 偏好设置（``AppPreferences``）。
    public static let preferences = StoreKey(rawValue: "preferences")
}

import Foundation

/// 播放队列快照（PRD 12.2），用于冷启动恢复。只存本机，不同步、不上传。
///
/// 读出后先调用 ``normalized()`` 再使用；恢复后保持暂停，不得自动开播。
public struct QueueSnapshot: Sendable, Hashable, Codable {
    /// 当前格式版本。
    public static let currentVersion = 1
    /// ``normalized()`` 最多保留的条目数。
    public static let maxEntries = 500

    /// 写入时的格式版本。
    public var version: Int
    /// 队列条目，按播放顺序。
    public var entries: [Entry]
    /// 当前曲目在 ``entries`` 中的下标；`nil` 表示没有当前曲目。
    public var currentIndex: Int?
    /// 当前曲目的播放位置（秒）。
    public var positionSeconds: Double
    /// 是否随机播放。
    public var shuffle: Bool
    /// 重复模式。
    public var repeatMode: RepeatMode
    /// 快照保存时间。
    public var savedAt: Date

    public init(
        version: Int = QueueSnapshot.currentVersion,
        entries: [Entry] = [],
        currentIndex: Int? = nil,
        positionSeconds: Double = 0,
        shuffle: Bool = false,
        repeatMode: RepeatMode = .off,
        savedAt: Date = .now
    ) {
        self.version = version
        self.entries = entries
        self.currentIndex = currentIndex
        self.positionSeconds = positionSeconds
        self.shuffle = shuffle
        self.repeatMode = repeatMode
        self.savedAt = savedAt
    }

    /// 队列条目：曲目引用加上展示用的元数据，让迷你播放条在曲目解析完成前就能显示上次的曲目。
    public struct Entry: Sendable, Hashable, Codable {
        /// 曲目引用。
        public var ref: TrackRef
        /// 曲名。
        public var title: String
        /// 艺人名；`nil` 表示未知。
        public var artistName: String?
        /// 专辑名；`nil` 表示未知。
        public var albumTitle: String?
        /// 时长（秒）；`nil` 表示未知。
        public var durationSeconds: Double?
        /// 封面地址；`nil` 表示没有。
        public var artworkURL: URL?

        public init(
            ref: TrackRef,
            title: String,
            artistName: String? = nil,
            albumTitle: String? = nil,
            durationSeconds: Double? = nil,
            artworkURL: URL? = nil
        ) {
            self.ref = ref
            self.title = title
            self.artistName = artistName
            self.albumTitle = albumTitle
            self.durationSeconds = durationSeconds
            self.artworkURL = artworkURL
        }
    }

    /// 当前曲目；`currentIndex` 为 `nil` 或越界时为 `nil`。
    public var currentEntry: Entry? {
        guard let currentIndex, entries.indices.contains(currentIndex) else { return nil }
        return entries[currentIndex]
    }

    /// 队列是否为空。
    public var isEmpty: Bool { entries.isEmpty }

    /// 返回规范化后的副本：
    /// - `entries` 为空时 `currentIndex` 置 `nil`；否则非 `nil` 的 `currentIndex` 钳到有效范围（`nil` 保持 `nil`）。
    /// - 超过 ``maxEntries`` 条时以当前曲目为中心截取 ``maxEntries`` 条（没有当前曲目时保留开头），
    ///   并相应修正 `currentIndex`，当前曲目保持不变。
    /// - 非有限或 ≤ 0 的 `durationSeconds` 视为未知，置 `nil`。
    /// - `positionSeconds` 非有限时置 0、负数置 0；当前曲目时长已知时不超过时长。
    public func normalized() -> QueueSnapshot {
        var result = self

        if entries.isEmpty {
            result.currentIndex = nil
        } else if let index = currentIndex {
            result.currentIndex = min(max(index, 0), entries.count - 1)
        }

        if result.entries.count > Self.maxEntries {
            var start = 0
            if let index = result.currentIndex {
                start = min(max(index - Self.maxEntries / 2, 0), result.entries.count - Self.maxEntries)
            }
            result.entries = Array(result.entries[start..<(start + Self.maxEntries)])
            result.currentIndex = result.currentIndex.map { $0 - start }
        }

        for index in result.entries.indices {
            result.entries[index].durationSeconds = result.entries[index].durationSeconds
                .flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        }

        var position = positionSeconds.isFinite ? max(positionSeconds, 0) : 0
        if let duration = result.currentEntry?.durationSeconds {
            position = min(position, duration)
        }
        result.positionSeconds = position

        return result
    }
}

/// 重复模式。
public enum RepeatMode: String, Sendable, Hashable, Codable, CaseIterable {
    /// 不重复。
    case off
    /// 单曲循环。
    case one
    /// 列表循环。
    case all
}

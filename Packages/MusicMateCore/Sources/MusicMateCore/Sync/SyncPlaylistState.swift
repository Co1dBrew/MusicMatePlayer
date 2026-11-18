import Foundation

/// 歌单条目的内容：与 App 本机歌单条目的字段对应（不含条目 id 与加入时间）。
public struct SyncTrackPayload: Sendable, Hashable, Codable {
    /// 本机播放用的 ID（另一台设备上不一定能用，按 `ref` 对应，见 ``SyncTrackResolver``）。
    public var trackID: String
    public var ref: TrackRef
    public var title: String
    public var artistName: String
    public var albumTitle: String?
    public var durationSeconds: TimeInterval?
    public var artworkURL: URL?

    public init(
        trackID: String,
        ref: TrackRef,
        title: String,
        artistName: String,
        albumTitle: String? = nil,
        durationSeconds: TimeInterval? = nil,
        artworkURL: URL? = nil
    ) {
        self.trackID = trackID
        self.ref = ref
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.durationSeconds = durationSeconds
        self.artworkURL = artworkURL
    }
}

/// 建立 / 追加条目用的原始数据（App 从本机歌单条目换过来）。
public struct SyncPlaylistEntrySeed: Sendable, Hashable {
    public var id: UUID
    public var payload: SyncTrackPayload
    public var addedAt: Date

    public init(id: UUID, payload: SyncTrackPayload, addedAt: Date) {
        self.id = id
        self.payload = payload
        self.addedAt = addedAt
    }
}

/// 歌单里的一条（含已删除的墓碑）。
///
/// 条目按 UUID 识别：删除后永远是删除状态（再加同一首歌是一条新条目）；删除后只留墓碑与加入时间，
/// 内容与排序键清掉以节省记录空间。
public struct SyncPlaylistEntry: Sendable, Hashable, Codable {
    public let id: UUID
    /// 加入时间（毫秒）。两边不一致时取较早的。
    public internal(set) var addedAt: Date
    /// 条目内容（LWW）；已删除为 `nil`。
    public internal(set) var content: LWWRegister<SyncTrackPayload>?
    /// 排序键（LWW，升序即显示顺序）；已删除为 `nil`。默认见 ``SyncPlaylistState/defaultPosition(for:)``。
    public internal(set) var position: LWWRegister<Double>?
    public internal(set) var deleted: SyncTombstone?

    init(id: UUID, payload: SyncTrackPayload, addedAt: Date, position: Double, origin: String) {
        self.id = id
        self.addedAt = SyncTime.normalized(addedAt)
        content = LWWRegister(payload, modifiedAt: addedAt, origin: origin)
        self.position = LWWRegister(position, modifiedAt: addedAt, origin: origin)
        deleted = nil
    }

    /// 只有墓碑的条目（删除了本机还不知道内容的条目）。
    init(id: UUID, addedAt: Date, deleted: SyncTombstone) {
        self.id = id
        self.addedAt = SyncTime.normalized(addedAt)
        content = nil
        position = nil
        self.deleted = deleted
    }

    public var isDeleted: Bool { deleted != nil }

    /// 条目内容；已删除为 `nil`。
    public var payload: SyncTrackPayload? {
        deleted == nil ? content?.value : nil
    }

    /// 合并同一条目（`id` 不同时原样返回自己）：墓碑优先；否则内容与排序键各自 LWW。
    public func merged(with other: SyncPlaylistEntry) -> SyncPlaylistEntry {
        guard other.id == id else { return self }
        var result = self
        result.addedAt = min(addedAt, other.addedAt)
        result.deleted = syncJoin(deleted, other.deleted)
        if result.deleted == nil {
            result.content = syncJoin(content, other.content)
            result.position = syncJoin(position, other.position)
        } else {
            result.content = nil
            result.position = nil
        }
        return result
    }

    func deleting(with tombstone: SyncTombstone) -> SyncPlaylistEntry {
        var copy = self
        copy.deleted = syncJoin(deleted, tombstone)
        copy.content = nil
        copy.position = nil
        return copy
    }

    private enum CodingKeys: String, CodingKey {
        case id, addedAt, content, position, deleted
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        addedAt = try SyncTime.date(milliseconds: container.decode(Int64.self, forKey: .addedAt))
        deleted = try container.decodeIfPresent(SyncTombstone.self, forKey: .deleted)
        if deleted == nil {
            content = try container.decodeIfPresent(LWWRegister<SyncTrackPayload>.self, forKey: .content)
            position = try container.decodeIfPresent(LWWRegister<Double>.self, forKey: .position)
        } else {
            content = nil
            position = nil
        }
    }

    /// `addedAt` 写成整数毫秒；已删除的条目不写内容与排序键。
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(SyncTime.milliseconds(addedAt), forKey: .addedAt)
        try container.encodeIfPresent(content, forKey: .content)
        try container.encodeIfPresent(position, forKey: .position)
        try container.encodeIfPresent(deleted, forKey: .deleted)
    }
}

/// 一个 MusicMate 歌单的可合并状态（FR-SYNC-01：歌单按条目合并，删除要同步到其他设备）。
///
/// - 名字：LWW。
/// - 条目：按条目 UUID 合并；条目删除用墓碑，墓碑胜出（删掉的不会因为另一边没动它而回来）。
/// - 歌单删除：**删除胜出**——哪怕另一边在删除之后离线加了歌、改了名，合并后仍是删除状态，条目清空只留墓碑。
/// - 显示：``liveEntries``（去掉墓碑与重复，按排序键）。
public struct SyncPlaylistState: Sendable, Hashable, Codable {
    /// 显示用的一条（存活、已去重）。
    public struct LiveEntry: Sendable, Hashable {
        public let id: UUID
        public let payload: SyncTrackPayload
        public let addedAt: Date
        public let position: Double
    }

    public let id: UUID
    /// 创建时间（毫秒）。两边不一致时取较早的。
    public private(set) var createdAt: Date
    public private(set) var name: LWWRegister<String>
    /// 歌单的墓碑；有就是已删除（删除胜出）。
    public private(set) var deleted: SyncTombstone?
    /// 全部条目（含墓碑），按条目 UUID。
    public private(set) var entries: [UUID: SyncPlaylistEntry]

    /// 新建的空歌单；名字的修改时间取创建时间。
    public init(id: UUID, name: String, createdAt: Date, origin: String) {
        self.id = id
        self.createdAt = SyncTime.normalized(createdAt)
        self.name = LWWRegister(name, modifiedAt: createdAt, origin: origin)
        deleted = nil
        entries = [:]
    }

    /// 从本机已有的歌单建初始状态。
    ///
    /// `entries` 按本机的显示顺序（新加的在前）。名字的修改时间取创建时间，条目的修改时间取加入时间
    /// （本机没有更细的修改记录）。排序键按加入时间算，并保证不打乱给定的顺序（加入时间相同也不乱）。
    public static func fromLocal(
        id: UUID,
        name: String,
        createdAt: Date,
        entries: [SyncPlaylistEntrySeed],
        origin: String
    ) -> SyncPlaylistState {
        var state = SyncPlaylistState(id: id, name: name, createdAt: createdAt, origin: origin)
        state.addEntries(entries, origin: origin)
        return state
    }

    public var isDeleted: Bool { deleted != nil }

    /// 默认排序键：加入时间（毫秒）取负，升序排列即新加的在前。手动排序时取相邻两条的中间值即可。
    public static func defaultPosition(for addedAt: Date) -> Double {
        -Double(SyncTime.milliseconds(addedAt))
    }

    // MARK: 本机修改（歌单已删除时都不起作用）

    public mutating func rename(to newName: String, at date: Date, origin: String) {
        guard deleted == nil else { return }
        name.set(newName, at: date, origin: origin)
    }

    /// 加一条，排在最前（默认排序键）。修改时间取加入时间。
    public mutating func addEntry(_ seed: SyncPlaylistEntrySeed, origin: String) {
        addEntries([seed], origin: origin)
    }

    /// 一次加多条，`seeds` 按显示顺序（在前的排前面）；加入时间相同也保持给定顺序。
    public mutating func addEntries(_ seeds: [SyncPlaylistEntrySeed], origin: String) {
        guard deleted == nil else { return }
        var previous: Double?
        for seed in seeds {
            var position = Self.defaultPosition(for: seed.addedAt)
            if let previous, position <= previous {
                position = previous + 1
            }
            previous = position
            let entry = SyncPlaylistEntry(
                id: seed.id,
                payload: seed.payload,
                addedAt: seed.addedAt,
                position: position,
                origin: origin
            )
            entries[seed.id] = entries[seed.id].map { $0.merged(with: entry) } ?? entry
        }
    }

    /// 从歌单移除一条：打墓碑。与它是同一首歌（`TrackRef.match == .same`）的其他存活条目一起打墓碑——
    /// 两边离线加了同一首时 ``liveEntries`` 只显示一条，删掉它时被隐藏的那条不能冒出来。
    /// 本机不认识的条目 ID 也记一个墓碑（之后合并进来的这条照样是删除状态）。
    public mutating func removeEntry(id entryID: UUID, at date: Date, origin: String) {
        guard deleted == nil else { return }
        let tombstone = SyncTombstone(deletedAt: date, origin: origin)
        var targets = [entryID]
        if let ref = entries[entryID]?.payload?.ref {
            targets += entries.values
                .filter { $0.id != entryID && $0.payload?.ref.match(ref) == .same }
                .map(\.id)
        }
        for target in targets {
            let entry = entries[target] ?? SyncPlaylistEntry(id: target, addedAt: date, deleted: tombstone)
            entries[target] = entry.deleting(with: tombstone)
        }
    }

    /// 手动排序：改一条的排序键（LWW）。
    public mutating func moveEntry(id entryID: UUID, to position: Double, at date: Date, origin: String) {
        guard deleted == nil else { return }
        entries[entryID]?.position?.set(position, at: date, origin: origin)
    }

    /// 改一条的内容（如补全了曲目 ID）（LWW）。
    public mutating func updateEntry(id entryID: UUID, payload: SyncTrackPayload, at date: Date, origin: String) {
        guard deleted == nil else { return }
        entries[entryID]?.content?.set(payload, at: date, origin: origin)
    }

    /// 删除歌单：打墓碑，条目清空。
    public mutating func delete(at date: Date, origin: String) {
        deleted = syncJoin(deleted, SyncTombstone(deletedAt: date, origin: origin))
        entries = [:]
    }

    // MARK: 合并

    /// 合并同一歌单的两个状态（`id` 不同时原样返回自己）。
    public func merged(with other: SyncPlaylistState) -> SyncPlaylistState {
        guard other.id == id else { return self }
        var result = self
        result.createdAt = min(createdAt, other.createdAt)
        result.name = name.merged(with: other.name)
        result.deleted = syncJoin(deleted, other.deleted)
        result.entries = result.deleted == nil ? entries.merging(other.entries) { $0.merged(with: $1) } : [:]
        return result
    }

    public mutating func merge(_ other: SyncPlaylistState) {
        self = merged(with: other)
    }

    // MARK: 显示

    /// 存活条目，按显示顺序：排序键升序，相同时加入时间新的在前，再按条目 UUID。
    ///
    /// 去重：两条存活条目是同一首歌（`TrackRef.match == .same`）时只留一条——加入时间较早的，
    /// 相同再取 UUID 字符串较小的。规则只看合并后的状态，所以每台设备留下的是同一条。
    public var liveEntries: [LiveEntry] {
        guard deleted == nil else { return [] }
        let candidates = entries.values
            .compactMap { entry -> LiveEntry? in
                guard entry.deleted == nil, let payload = entry.content?.value else { return nil }
                let position = entry.position?.value ?? Self.defaultPosition(for: entry.addedAt)
                return LiveEntry(id: entry.id, payload: payload, addedAt: entry.addedAt, position: position)
            }
            .sorted { lhs, rhs in
                lhs.addedAt != rhs.addedAt ? lhs.addedAt < rhs.addedAt : lhs.id.uuidString < rhs.id.uuidString
            }

        // 同一首歌必然有一种 ID 的值相同，按各 ID 建索引，只和可能重复的条目比。
        var kept: [LiveEntry] = []
        var keptIndexes: [String: [Int]] = [:]
        for candidate in candidates {
            let ref = candidate.payload.ref
            let keys = Self.idKeys(of: ref)
            let isDuplicate = keys.contains { key in
                keptIndexes[key, default: []].contains { kept[$0].payload.ref.match(ref) == .same }
            }
            if isDuplicate { continue }
            for key in keys {
                keptIndexes[key, default: []].append(kept.count)
            }
            kept.append(candidate)
        }

        return kept.sorted { lhs, rhs in
            if lhs.position != rhs.position { return lhs.position < rhs.position }
            if lhs.addedAt != rhs.addedAt { return lhs.addedAt > rhs.addedAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private static func idKeys(of ref: TrackRef) -> [String] {
        var keys: [String] = []
        if let isrc = ref.isrc { keys.append("isrc:" + isrc) }
        if let catalogId = ref.catalogId { keys.append("catalog:" + catalogId) }
        if let libraryId = ref.libraryId { keys.append("library:" + libraryId) }
        return keys
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case id, createdAt, name, deleted, entries
    }

    /// 解码容错：解不开的条目跳过；已删除的歌单不读条目。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        createdAt = try SyncTime.date(milliseconds: container.decode(Int64.self, forKey: .createdAt))
        name = try container.decode(LWWRegister<String>.self, forKey: .name)
        deleted = try container.decodeIfPresent(SyncTombstone.self, forKey: .deleted)
        var entries: [UUID: SyncPlaylistEntry] = [:]
        if deleted == nil {
            let decoded = try container.decodeIfPresent([SyncLossy<SyncPlaylistEntry>].self, forKey: .entries) ?? []
            for entry in decoded.compactMap(\.value) {
                entries[entry.id] = entries[entry.id].map { $0.merged(with: entry) } ?? entry
            }
        }
        self.entries = entries
    }

    /// `createdAt` 写成整数毫秒；条目写成按 UUID 排序的数组（输出确定）。
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(SyncTime.milliseconds(createdAt), forKey: .createdAt)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(deleted, forKey: .deleted)
        try container.encode(entries.values.sorted { $0.id.uuidString < $1.id.uuidString }, forKey: .entries)
    }
}

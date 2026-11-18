import Foundation

/// 端侧收听日志（PRD FR-REC-01、12.2 ListeningEvent）。
///
/// - **只存本机、从不上传**：本类型不做任何网络访问，目录标记为不参与备份。
///   日志只反映本 App 内观察到的播放，不代表其他客户端（PRD 15 R7）。
/// - 是否记录由调用方按 ``AppPreferences/listeningLogEnabled``（默认关闭）决定，关闭时不要 ``append(_:)``。
/// - 存放：``directory`` 下按事件开始时间的 UTC 年月分文件（如 `2026-11.jsonl`），JSON Lines，
///   每行一个事件，追加写入。
/// - 上限：只保留最近 ``retentionDays`` 天（按 UTC 自然日计）且最多 ``maxEventCount`` 条，超出删最旧的。
/// - 容错：读不了的文件、解不开的行一律跳过，不崩溃；文件末尾缺换行（上次写到一半）时先补换行再追加，
///   坏行不会连累新行。目录里不认识的文件不碰（``clearAll()`` 除外）。
public actor ListeningLogStore {
    /// 默认保留天数。
    public static let defaultRetentionDays = 365
    /// 默认最多保留条数。
    public static let defaultMaxEventCount = 50_000

    /// 存放日志文件的目录；首次写入时创建。
    public nonisolated let directory: URL
    /// 保留最近多少天（按 UTC 自然日计）。
    public nonisolated let retentionDays: Int
    /// 最多保留条数。
    public nonisolated let maxEventCount: Int

    private let now: @Sendable () -> Date
    private let encoder: JSONEncoder
    private let decoder = JSONDecoder()
    /// 条数摘要：首次访问时扫描文件得到，之后增量维护；`nil` 表示需要重新扫描。
    private var summary: Summary?

    public init(
        directory: URL,
        retentionDays: Int = ListeningLogStore.defaultRetentionDays,
        maxEventCount: Int = ListeningLogStore.defaultMaxEventCount,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.directory = directory
        self.retentionDays = max(1, retentionDays)
        self.maxEventCount = max(1, maxEventCount)
        self.now = now
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        self.encoder = encoder
    }

    /// 默认目录 `Application Support/MusicMate/ListeningLog`；这里不创建，首次写入时创建。
    public static func defaultDirectory() throws -> URL {
        try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "MusicMate/ListeningLog", directoryHint: .isDirectory)
    }

    // MARK: - 公开操作

    /// 追加一条事件。开始时间早于保留期限的事件直接丢弃；超出条数上限时删除最旧的。
    public func append(_ event: ListeningEvent) throws {
        let cutoff = retentionCutoff()
        guard event.startAt >= cutoff else { return }
        var current = refreshedSummary(cutoff: cutoff)
        var line = try encoder.encode(event)
        line.append(Self.newline)
        try prepareDirectory()
        try appendLine(line, to: directory.appending(path: Self.fileName(for: event.startAt)))
        current.count += 1
        current.oldestStartAt = min(current.oldestStartAt ?? event.startAt, event.startAt)
        summary = current
        guard current.count > maxEventCount else { return }
        do {
            current.oldestStartAt = try removeOldest(current.count - maxEventCount)
            current.count = maxEventCount
            summary = current
        } catch {
            summary = nil // 裁剪失败：事件已写入，下次访问时重新扫描
        }
    }

    /// 开始时间不早于 `start`（且在保留期限内）的事件，按开始时间升序。
    public func events(since start: Date) -> [ListeningEvent] {
        let lowerBound = max(start, retentionCutoff())
        var collected: [ListeningEvent] = []
        for file in monthFiles() where file.end > lowerBound {
            collected += readEvents(at: file.url).filter { $0.startAt >= lowerBound }
        }
        // 同一时间保持文件内顺序，结果确定。
        return collected.enumerated()
            .sorted { ($0.element.startAt, $0.offset) < ($1.element.startAt, $1.offset) }
            .map(\.element)
    }

    /// 保留期限内的事件条数。
    public var count: Int {
        refreshedSummary(cutoff: retentionCutoff()).count
    }

    /// 彻底删除全部日志（连同目录）。目录不存在时什么也不做。
    public func clearAll() throws {
        summary = nil
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: directory.path(percentEncoded: false)) {
            try fileManager.removeItem(at: directory)
        }
        summary = Summary(count: 0, oldestStartAt: nil, cutoff: retentionCutoff())
    }

    // MARK: - iCloud 同步（FR-SYNC-01）

    /// 写入别的设备同步来的事件：本机已有同一 `syncID` 的跳过（同一批里重复的也只写一条）；开始时间早于保留期限的不写；
    /// 超出条数上限时照旧删最旧的。返回实际写入的条数。
    @discardableResult
    public func appendSynced(_ events: [ListeningEvent]) throws -> Int {
        let cutoff = retentionCutoff()
        let candidates = events.filter { $0.startAt >= cutoff }
        guard !candidates.isEmpty else { return 0 }
        var current = refreshedSummary(cutoff: cutoff)
        var written = 0
        let byFile = Dictionary(grouping: candidates) { Self.fileName(for: $0.startAt) }
        for (name, group) in byFile.sorted(by: { $0.key < $1.key }) {
            let url = directory.appending(path: name)
            var known = Set(readEvents(at: url).map(\.syncID))
            var lines = Data()
            for event in group.sorted(by: { $0.startAt < $1.startAt }) where known.insert(event.syncID).inserted {
                lines.append(try encoder.encode(event))
                lines.append(Self.newline)
                current.count += 1
                current.oldestStartAt = min(current.oldestStartAt ?? event.startAt, event.startAt)
                written += 1
            }
            guard !lines.isEmpty else { continue }
            try prepareDirectory()
            try appendLine(lines, to: url)
            summary = current
        }
        guard current.count > maxEventCount else { return written }
        do {
            current.oldestStartAt = try removeOldest(current.count - maxEventCount)
            current.count = maxEventCount
            summary = current
        } catch {
            summary = nil // 裁剪失败：事件已写入，下次访问时重新扫描
        }
        return written
    }

    /// 删除开始时间早于 `date` 的事件（别的设备清除了收听日志）；之后的写入不受影响。
    public func removeEvents(before date: Date) throws {
        summary = nil // 下次访问时重新扫描
        try removeExpired(before: date)
    }

    // MARK: - 摘要与清理

    private struct Summary {
        /// 保留期限内的有效事件数。
        var count: Int
        /// 全部有效事件中最早的开始时间。
        var oldestStartAt: Date?
        /// 按此期限统计（并清理过）；期限前移（跨过 UTC 日）后再检查一次。
        var cutoff: Date
    }

    /// 保留期限：UTC 今天零点往前 ``retentionDays`` 天。
    private func retentionCutoff() -> Date {
        let calendar = Self.calendar
        return calendar.date(byAdding: .day, value: -retentionDays, to: calendar.startOfDay(for: now())) ?? .distantPast
    }

    /// 取得摘要：首次访问时扫描；期限前移且有过期事件时先清理再重新扫描（每个期限至多一次）。
    private func refreshedSummary(cutoff: Date) -> Summary {
        if let summary, summary.cutoff == cutoff { return summary }
        // 期限后移（系统时间被往回调）时旧摘要不可信，重新扫描。
        var current = summary.flatMap { $0.cutoff < cutoff ? $0 : nil } ?? scanSummary(cutoff: cutoff)
        if let oldest = current.oldestStartAt, oldest < cutoff {
            try? removeExpired(before: cutoff) // 尽力而为；没删掉的过期事件也不计数、不返回
            current = scanSummary(cutoff: cutoff)
        }
        current.cutoff = cutoff
        summary = current
        return current
    }

    /// 扫描全部文件：统计期限内的有效事件数与最早开始时间。
    private func scanSummary(cutoff: Date) -> Summary {
        var result = Summary(count: 0, oldestStartAt: nil, cutoff: cutoff)
        for file in monthFiles() {
            for event in readEvents(at: file.url) {
                if event.startAt >= cutoff { result.count += 1 }
                if result.oldestStartAt.map({ event.startAt < $0 }) ?? true {
                    result.oldestStartAt = event.startAt
                }
            }
        }
        return result
    }

    /// 删除开始时间早于 `cutoff` 的事件：整月过期的文件直接删除，跨期限的那个月重写。
    private func removeExpired(before cutoff: Date) throws {
        for file in monthFiles() where file.start < cutoff {
            if file.end <= cutoff {
                try FileManager.default.removeItem(at: file.url)
                continue
            }
            let events = readEvents(at: file.url)
            let kept = events.filter { $0.startAt >= cutoff }
            if kept.count != events.count { try write(kept, to: file.url) }
        }
    }

    /// 删除最旧的 `excess` 条事件（按月份从旧到新、月内按开始时间），返回剩余事件中最早的开始时间。
    private func removeOldest(_ excess: Int) throws -> Date? {
        var remaining = excess
        for file in monthFiles() {
            var events = readEvents(at: file.url).sorted { $0.startAt < $1.startAt }
            if remaining > 0 {
                if events.count <= remaining {
                    try FileManager.default.removeItem(at: file.url)
                    remaining -= events.count
                    continue
                }
                events.removeFirst(remaining)
                remaining = 0
                try write(events, to: file.url)
            }
            if let first = events.first { return first.startAt }
        }
        return nil
    }

    // MARK: - 文件

    private struct MonthFile {
        let url: URL
        let start: Date
        let end: Date
    }

    private static let newline = UInt8(ascii: "\n")

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// 目录下的月份文件，按月份升序；不认识的文件忽略。
    private func monthFiles() -> [MonthFile] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap(Self.monthFile).sorted { $0.start < $1.start }
    }

    private static func monthFile(_ url: URL) -> MonthFile? {
        let name = url.lastPathComponent
        guard name.hasSuffix(".jsonl") else { return nil }
        let parts = name.dropLast(6).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 4, parts[1].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), (1...12).contains(month),
              let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let end = calendar.date(byAdding: .month, value: 1, to: start)
        else { return nil }
        return MonthFile(url: url, start: start, end: end)
    }

    /// 事件开始时间所在 UTC 年月的文件名，如 `2026-11.jsonl`。
    private static func fileName(for date: Date) -> String {
        let components = calendar.dateComponents([.year, .month], from: date)
        return padded(components.year ?? 0, width: 4) + "-" + padded(components.month ?? 1, width: 2) + ".jsonl"
    }

    private static func padded(_ value: Int, width: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }

    /// 读取一个文件里的有效事件；文件读不了返回空，坏行跳过。
    private func readEvents(at url: URL) -> [ListeningEvent] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return data.split(separator: Self.newline).compactMap { line in
            try? decoder.decode(ListeningEvent.self, from: Data(line))
        }
    }

    /// 整个重写一个文件（原子写入）；没有事件时删除文件。
    private func write(_ events: [ListeningEvent], to url: URL) throws {
        guard !events.isEmpty else {
            try FileManager.default.removeItem(at: url)
            return
        }
        var data = Data()
        for event in events {
            data.append(try encoder.encode(event))
            data.append(Self.newline)
        }
        try data.write(to: url, options: .atomic)
    }

    /// 追加一行；文件末尾缺换行（上次写到一半）时先补一个换行，坏行不连累新行。
    private func appendLine(_ line: Data, to url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            try line.write(to: url, options: .atomic)
            return
        }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        var payload = line
        let end = try handle.seekToEnd()
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1)?.first != Self.newline {
                payload.insert(Self.newline, at: payload.startIndex)
            }
            try handle.seekToEnd()
        }
        try handle.write(contentsOf: payload)
    }

    /// 创建目录并标记为不参与备份（日志只存本机）。
    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = directory
        try? url.setResourceValues(values)
    }
}

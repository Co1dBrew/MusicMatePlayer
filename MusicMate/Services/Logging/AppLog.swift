import Foundation
import os
import Synchronization

/// App 唯一的日志入口：写系统日志（`os.Logger`），同时在内存里保留最近 1000 条，供诊断页查看与导出。
///
/// **调用约定（隐私）**：消息只写事件类型、状态与错误码（如 `"librarySongs failed: network"`）。
/// 不得写入歌曲名、艺人名、专辑名、歌单名、搜索词、资料库内容或听歌记录，
/// 也不要直接插值 `error.localizedDescription`（可能带内容）；错误用 ``AppLog/code(of:)`` 或
/// `MusicDataError.logCode` 转成错误码再写。因为遵守这条约定，消息以 public 级别写入系统日志。
///
/// 线程安全，可在任意线程 / 隔离域调用。
nonisolated final class AppLog: Sendable {
    /// 日志分类，对应 `os.Logger` 的 category。
    nonisolated enum Category: String, CaseIterable, Hashable, Sendable {
        case app, auth, music, player, listening, theme, store, icons, weather, sync, debug
    }

    /// 日志级别。
    nonisolated enum Level: String, CaseIterable, Hashable, Sendable {
        case debug, info, error
    }

    /// 内存中的一条日志。
    nonisolated struct Entry: Hashable, Sendable {
        let date: Date
        let level: Level
        let category: Category
        let message: String
    }

    static let defaultCapacity = 1000

    /// 环形缓冲区容量。
    let capacity: Int

    private let loggers: [Category: Logger]
    private let buffer: Mutex<RingBuffer>

    init(capacity: Int = AppLog.defaultCapacity, subsystem: String = Bundle.main.bundleIdentifier ?? "MusicMate") {
        let capacity = max(1, capacity)
        self.capacity = capacity
        var loggers: [Category: Logger] = [:]
        for category in Category.allCases {
            loggers[category] = Logger(subsystem: subsystem, category: category.rawValue)
        }
        self.loggers = loggers
        self.buffer = Mutex(RingBuffer(capacity: capacity))
    }

    // MARK: 写入

    func log(_ level: Level, _ category: Category, _ message: String) {
        // 在锁内取时间，保证缓冲区里的条目按时间排列。
        buffer.withLock { $0.append(Entry(date: .now, level: level, category: category, message: message)) }
        guard let logger = loggers[category] else { return }
        switch level {
        case .debug: logger.debug("\(message, privacy: .public)")
        case .info: logger.info("\(message, privacy: .public)")
        case .error: logger.error("\(message, privacy: .public)")
        }
    }

    func debug(_ category: Category, _ message: String) {
        log(.debug, category, message)
    }

    func info(_ category: Category, _ message: String) {
        log(.info, category, message)
    }

    func error(_ category: Category, _ message: String) {
        log(.error, category, message)
    }

    // MARK: 读取与导出

    /// 内存中的日志，按时间从旧到新。
    func entries() -> [Entry] {
        buffer.withLock { $0.ordered() }
    }

    /// 导出为纯文本：每条一行，`<ISO 8601 本地时间，含毫秒> [级别] [分类] 消息`。
    func exportText() -> String {
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current)
        return entries()
            .map { "\($0.date.formatted(style)) [\($0.level.rawValue)] [\($0.category.rawValue)] \($0.message)" }
            .joined(separator: "\n")
    }

    /// 清空内存中的日志（系统日志不受影响）。
    func clear() {
        buffer.withLock { $0.removeAll() }
    }

    /// 把任意错误转成不含内容的错误码 `<domain>#<code>`，供写日志。
    static func code(of error: any Error) -> String {
        if let error = error as? MusicDataError { return error.logCode }
        let nsError = error as NSError
        return "\(nsError.domain)#\(nsError.code)"
    }
}

/// 固定容量的环形缓冲区，满了覆盖最旧的一条。
private nonisolated struct RingBuffer: Sendable {
    let capacity: Int
    private var storage: [AppLog.Entry] = []
    /// 已满时最旧一条的位置。
    private var head = 0

    init(capacity: Int) {
        self.capacity = capacity
        storage.reserveCapacity(capacity)
    }

    mutating func append(_ entry: AppLog.Entry) {
        if storage.count < capacity {
            storage.append(entry)
        } else {
            storage[head] = entry
            head = (head + 1) % capacity
        }
    }

    func ordered() -> [AppLog.Entry] {
        Array(storage[head...] + storage[..<head])
    }

    mutating func removeAll() {
        storage.removeAll(keepingCapacity: true)
        head = 0
    }
}

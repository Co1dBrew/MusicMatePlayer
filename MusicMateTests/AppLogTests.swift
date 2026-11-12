import Foundation
import Testing
@testable import MusicMate

struct AppLogTests {
    @Test func ringBufferKeepsNewestEntriesInOrder() {
        let log = AppLog(capacity: 3, subsystem: "MusicMateTests")
        for index in 1 ... 5 {
            log.info(.app, "event \(index)")
        }
        #expect(log.entries().map(\.message) == ["event 3", "event 4", "event 5"])

        log.clear()
        #expect(log.entries().isEmpty)
        log.error(.music, "after clear")
        #expect(log.entries().map(\.message) == ["after clear"])
        #expect(AppLog().capacity == AppLog.defaultCapacity)
    }

    @Test func exportUsesOneLinePerEntry() throws {
        let log = AppLog(capacity: 10, subsystem: "MusicMateTests")
        log.debug(.auth, "request: authorized")
        log.error(.music, "librarySongs failed: network")

        let lines = log.exportText().split(separator: "\n").map(String.init)
        #expect(lines.count == 2)
        let pattern = try Regex(#"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}(Z|[+-]\d{2}:?\d{2}) \[(debug|info|error)\] \[[a-z]+\] .+$"#)
        for line in lines {
            #expect(line.wholeMatch(of: pattern) != nil, "\(line)")
        }
        #expect(lines.first?.hasSuffix("[debug] [auth] request: authorized") == true)
        #expect(lines.last?.hasSuffix("[error] [music] librarySongs failed: network") == true)
    }

    @Test func concurrentWritesAreAllRecorded() async {
        let log = AppLog(capacity: 500, subsystem: "MusicMateTests")
        await withTaskGroup(of: Void.self) { group in
            for worker in 0 ..< 8 {
                group.addTask {
                    for index in 0 ..< 100 {
                        log.info(.player, "worker \(worker) event \(index)")
                    }
                }
            }
        }
        // 800 条写入，容量 500：只保留最新的 500 条，不重复；同一 worker 的条目保持写入顺序。
        let entries = log.entries()
        #expect(entries.count == 500)
        #expect(Set(entries.map(\.message)).count == 500)
        var lastIndexByWorker: [Substring: Int] = [:]
        var keepsOrder = true
        for entry in entries {
            let parts = entry.message.split(separator: " ")
            guard parts.count == 4, let index = Int(parts[3]) else {
                keepsOrder = false
                continue
            }
            if let last = lastIndexByWorker[parts[1]], last >= index { keepsOrder = false }
            lastIndexByWorker[parts[1]] = index
        }
        #expect(keepsOrder)
    }

    @Test func errorCodesCarryNoContent() {
        #expect(AppLog.code(of: MusicDataError.notFound) == "notFound")
        #expect(AppLog.code(of: MusicDataError.unknown("api.500.x")) == "unknown(api.500.x)")
        #expect(AppLog.code(of: NSError(domain: "TestDomain", code: 42, userInfo: [NSLocalizedDescriptionKey: "歌名"])) == "TestDomain#42")
    }
}

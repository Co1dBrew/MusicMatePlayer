#if DEBUG_PANEL
import Foundation
import Testing
@testable import MusicMate

struct HiddenTapCounterTests {
    /// 从 `start` 开始每隔 `interval` 秒点一次，返回每次点按的结果。
    private func tap(_ counter: inout HiddenTapCounter, times: Int, from start: TimeInterval, every interval: TimeInterval) -> [Bool] {
        (0..<times).map { counter.registerTap(at: start + Double($0) * interval) }
    }

    @Test func sevenTapsWithinThreeSecondsTrigger() {
        var counter = HiddenTapCounter()
        let results = tap(&counter, times: 7, from: 100, every: 0.4)
        #expect(results == Array(repeating: false, count: 6) + [true])
    }

    @Test func sixTapsDoNotTrigger() {
        var counter = HiddenTapCounter()
        #expect(tap(&counter, times: 6, from: 0, every: 0.2).allSatisfy { !$0 })
        #expect(counter.count == 6)
    }

    @Test func boundaryOfWindowIsInclusive() {
        // 第 1 次在 0 秒、第 7 次刚好在 3 秒：仍算“3 秒内”。
        var counter = HiddenTapCounter()
        #expect(tap(&counter, times: 7, from: 0, every: 0.5).last == true)
    }

    @Test func tapsSpreadBeyondWindowDoNotTrigger() {
        // 每 0.6 秒一次：第 7 次在 3.6 秒，最早一次已滑出 3 秒窗口。
        var counter = HiddenTapCounter()
        #expect(tap(&counter, times: 7, from: 0, every: 0.6).allSatisfy { !$0 })
        #expect(counter.count == 6)
    }

    @Test func pauseLongerThanWindowResets() {
        var counter = HiddenTapCounter()
        _ = tap(&counter, times: 6, from: 0, every: 0.2)
        // 停了 4 秒：之前的 6 次作废，从 1 重新计。
        #expect(counter.registerTap(at: 5) == false)
        #expect(counter.count == 1)
        #expect(tap(&counter, times: 6, from: 5.2, every: 0.2) == Array(repeating: false, count: 5) + [true])
    }

    @Test func triggeringResetsCount() {
        var counter = HiddenTapCounter()
        #expect(tap(&counter, times: 7, from: 0, every: 0.1).last == true)
        #expect(counter.count == 0)
        // 紧接着再点 6 次不会再次触发，要重新凑满 7 次。
        #expect(tap(&counter, times: 6, from: 0.8, every: 0.1).allSatisfy { !$0 })
        #expect(counter.registerTap(at: 1.5) == true)
        #expect(counter.count == 0)
    }

    @Test func clockGoingBackwardsDiscardsLaterTaps() {
        var counter = HiddenTapCounter()
        _ = tap(&counter, times: 5, from: 10, every: 0.1)
        #expect(counter.registerTap(at: 1) == false)
        #expect(counter.count == 1)
    }
}
#endif

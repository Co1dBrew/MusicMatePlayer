#if DEBUG_PANEL
import Foundation

/// 设置页版本号行的隐藏点按计数（只在 DEBUG_PANEL 构建里编译；纯值类型，便于单测）：
/// `window` 秒内连点 `requiredTaps` 次触发，触发后清零重来。超出窗口的点按不再计数（滑动窗口）。
/// 时间用单调时钟的秒数（视图里传 `ProcessInfo.systemUptime`），不受修改系统时间影响。
nonisolated struct HiddenTapCounter: Equatable, Sendable {
    static let defaultRequiredTaps = 7
    static let defaultWindow: TimeInterval = 3

    let requiredTaps: Int
    let window: TimeInterval
    /// 窗口内的点按时刻（升序）。
    private(set) var recentTaps: [TimeInterval] = []

    init(requiredTaps: Int = HiddenTapCounter.defaultRequiredTaps, window: TimeInterval = HiddenTapCounter.defaultWindow) {
        self.requiredTaps = max(1, requiredTaps)
        self.window = window
    }

    /// 当前窗口内已计的点按次数。
    var count: Int { recentTaps.count }

    /// 记一次点按；返回 true 表示刚好凑够次数（随即清零）。
    mutating func registerTap(at time: TimeInterval) -> Bool {
        recentTaps.removeAll { time - $0 > window || $0 > time }
        recentTaps.append(time)
        guard recentTaps.count >= requiredTaps else { return false }
        recentTaps.removeAll()
        return true
    }

    mutating func reset() {
        recentTaps.removeAll()
    }
}
#endif

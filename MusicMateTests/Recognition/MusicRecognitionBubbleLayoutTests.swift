import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 听歌识曲侧边气泡：竖直范围、比例换算、吸附边、拖动中的截取、半藏位置，以及位置的解码与保存 / 重新读取。
@MainActor
struct MusicRecognitionBubbleLayoutTests {
    private typealias L = MusicRecognitionBubbleLayout

    @Test func verticalRangeStaysBelowNavigationBarAndAboveTabBar() {
        // iPhone 竖屏：安全区上边是状态栏 62，下边是标签栏 + 迷你播放条 + 主屏指示条 150。
        let range = L.verticalRange(containerHeight: 874, safeTop: 62, safeBottom: 150)
        #expect(range.lowerBound == 62 + L.topClearance + L.expandedDiameter / 2)
        #expect(range.lowerBound == 144)
        #expect(range.upperBound == 874 - 150 - L.bottomClearance - L.expandedDiameter / 2)
        #expect(range.upperBound == 686)
    }

    @Test func verticalRangeCollapsesWhenContainerIsTooShort() {
        // 上端 20 + 56 + 26 = 102，下端 150 - 40 - 12 - 26 = 72 → 收成正中 87。
        let range = L.verticalRange(containerHeight: 150, safeTop: 20, safeBottom: 40)
        #expect(range.lowerBound == 87)
        #expect(range.upperBound == 87)
        #expect(L.centerY(fraction: 0.9, in: range) == 87)
        #expect(L.fraction(centerY: 87, in: range) == nil)
    }

    @Test func fractionAndCenterRoundTripAndClamp() {
        let range: ClosedRange<CGFloat> = 100...500
        #expect(L.centerY(fraction: 0, in: range) == 100)
        #expect(L.centerY(fraction: 1, in: range) == 500)
        #expect(L.centerY(fraction: 0.25, in: range) == 200)
        #expect(L.centerY(fraction: -3, in: range) == 100)
        #expect(L.centerY(fraction: 7, in: range) == 500)
        #expect(L.centerY(fraction: .nan, in: range) == L.centerY(fraction: L.defaultFraction, in: range))
        #expect(L.fraction(centerY: 200, in: range) == 0.25)
        #expect(L.fraction(centerY: 20, in: range) == 0)
        #expect(L.fraction(centerY: 900, in: range) == 1)
    }

    @Test func snapsToNearestEdgeUsingPredictedEnd() {
        #expect(L.snappedSide(predictedX: 120, containerWidth: 402) == .left)
        #expect(L.snappedSide(predictedX: 300, containerWidth: 402) == .right)
        // 正中算右边；甩出屏幕外的预估落点按所在一边。
        #expect(L.snappedSide(predictedX: 201, containerWidth: 402) == .right)
        #expect(L.snappedSide(predictedX: -80, containerWidth: 402) == .left)
        #expect(L.snappedSide(predictedX: 640, containerWidth: 402) == .right)
    }

    @Test func expandedCircleFollowsFingerButStaysInside() {
        let range: ClosedRange<CGFloat> = 144...686
        #expect(L.expandedCenter(finger: CGPoint(x: 200, y: 400), containerWidth: 402, range: range) == CGPoint(x: 200, y: 400))
        #expect(L.expandedCenter(finger: CGPoint(x: 2, y: 30), containerWidth: 402, range: range) == CGPoint(x: 26, y: 144))
        #expect(L.expandedCenter(finger: CGPoint(x: 401, y: 860), containerWidth: 402, range: range) == CGPoint(x: 376, y: 686))
        // 容器比圆还窄时放在正中。
        #expect(L.expandedCenter(finger: CGPoint(x: 40, y: 300), containerWidth: 40, range: range) == CGPoint(x: 20, y: 300))
    }

    @Test func restingBubbleHugsItsEdgeShowingHalfACircle() {
        let range: ClosedRange<CGFloat> = 100...500
        let right = L.restingCenter(position: .init(side: .right, verticalFraction: 0.5), containerWidth: 402, range: range)
        #expect(right == CGPoint(x: 402 - L.peekSize.width / 2, y: 300))
        let left = L.restingCenter(position: .init(side: .left, verticalFraction: 0), containerWidth: 402, range: range)
        #expect(left == CGPoint(x: L.peekSize.width / 2, y: 100))
        // 露出的是 44 pt 圆的一半，宽度不超过页面常见的 16–20 pt 边距太多；拖动时是 52 pt 的完整圆。
        #expect(L.peekSize == CGSize(width: 22, height: 44))
        #expect(L.expandedDiameter == 52)
    }

    @Test func positionDecodingFallsBackFieldByField() throws {
        let decoder = JSONDecoder()
        let empty = try decoder.decode(MusicRecognitionBubblePosition.self, from: Data("{}".utf8))
        #expect(empty == .default)
        #expect(empty == MusicRecognitionBubblePosition(side: .right, verticalFraction: 0.85))
        let odd = try decoder.decode(
            MusicRecognitionBubblePosition.self, from: Data(#"{"side":"top","verticalFraction":3}"#.utf8)
        )
        #expect(odd == MusicRecognitionBubblePosition(side: .right, verticalFraction: 1))
        let original = MusicRecognitionBubblePosition(side: .left, verticalFraction: 0.62)
        #expect(try decoder.decode(MusicRecognitionBubblePosition.self, from: JSONEncoder().encode(original)) == original)
        #expect(MusicRecognitionBubblePosition(side: .left, verticalFraction: -1).verticalFraction == 0)
    }

    @Test func settingsPersistPositionAcrossLaunches() {
        let directory = URL.temporaryDirectory.appending(
            path: "MusicRecognitionBubbleLayoutTests-\(UUID().uuidString)", directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = AppLog(capacity: 10, subsystem: "MusicMateTests")
        let first = MusicRecognitionBubbleSettings(store: JSONFileStore(directory: directory), log: log)
        #expect(first.position == .default)

        let moved = MusicRecognitionBubblePosition(side: .left, verticalFraction: 0.8)
        first.update(moved)
        #expect(first.position == moved)

        let relaunched = MusicRecognitionBubbleSettings(store: JSONFileStore(directory: directory), log: log)
        #expect(relaunched.position == moved)
    }
}

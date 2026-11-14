import CoreGraphics
import Foundation
import MusicMateCore
import SwiftUI
import Testing
@testable import MusicMate

@MainActor
@Suite("vinyl 模板")
struct VinylNowPlayingTests {
    // MARK: 旋转

    @Test("由累计时长算角度：8 秒一圈")
    func degreesFromElapsed() {
        #expect(VinylSpinClock.degrees(forElapsed: 0) == 0)
        #expect(abs(VinylSpinClock.degrees(forElapsed: 2) - 90) < 1e-9)
        #expect(abs(VinylSpinClock.degrees(forElapsed: 10) - 90) < 1e-9)
        #expect(VinylSpinClock.degrees(forElapsed: -3) == 0)
        #expect(VinylSpinClock.degrees(forElapsed: .infinity) == 0)
    }

    @Test("暂停保持角度，继续时从该角度接着转")
    func pauseKeepsAngle() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        var clock = VinylSpinClock()
        clock.setRunning(true, at: t0)
        #expect(abs(clock.degrees(at: t0.addingTimeInterval(1)) - 45) < 1e-9)
        clock.setRunning(false, at: t0.addingTimeInterval(3))
        let paused = clock.degrees(at: t0.addingTimeInterval(3))
        #expect(abs(paused - 135) < 1e-9)
        #expect(clock.degrees(at: t0.addingTimeInterval(60)) == paused)
        clock.setRunning(false, at: t0.addingTimeInterval(61))
        #expect(clock.degrees(at: t0.addingTimeInterval(80)) == paused)
        clock.setRunning(true, at: t0.addingTimeInterval(100))
        #expect(clock.degrees(at: t0.addingTimeInterval(100)) == paused)
        #expect(clock.degrees(at: t0.addingTimeInterval(99)) == paused, "早于本段开始的时刻不倒退")
        #expect(abs(clock.degrees(at: t0.addingTimeInterval(102)) - 225) < 1e-9)
        clock.setRunning(true, at: t0.addingTimeInterval(150))
        #expect(abs(clock.degrees(at: t0.addingTimeInterval(102)) - 225) < 1e-9, "重复开始不重置")
    }

    @Test("减少动态效果、动效关闭、示例内容或暂停时不转，角度不变")
    func reduceMotionFreezesAngle() {
        #expect(VinylSpinClock.shouldSpin(isPlaying: true, motionEnabled: true, reduceMotion: false, isSample: false))
        #expect(!VinylSpinClock.shouldSpin(isPlaying: true, motionEnabled: true, reduceMotion: true, isSample: false))
        #expect(!VinylSpinClock.shouldSpin(isPlaying: true, motionEnabled: false, reduceMotion: false, isSample: false))
        #expect(!VinylSpinClock.shouldSpin(isPlaying: true, motionEnabled: true, reduceMotion: false, isSample: true))
        #expect(!VinylSpinClock.shouldSpin(isPlaying: false, motionEnabled: true, reduceMotion: false, isSample: false))

        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        var clock = VinylSpinClock()
        let spin = VinylSpinClock.shouldSpin(isPlaying: true, motionEnabled: true, reduceMotion: true, isSample: false)
        clock.setRunning(spin, at: t0)
        #expect(clock.degrees(at: t0.addingTimeInterval(30)) == clock.degrees(at: t0))
        #expect(!clock.isRunning)
        // 主题在 Reduce Motion 时 motion 为 none，`theme.motion.isEnabled` 同样挡住旋转。
        #expect(!Theme(tokens: Theme.defaultLight.tokens, reduceMotion: true).motion.isEnabled)
    }

    // MARK: 分区

    private static let phone = CGSize(width: 402, height: 778)
    private static let tablet = CGSize(width: 1180, height: 780)

    @Test("compact / wide：唱片在页面与唱片区内，不与控件区重叠", arguments: [false, true])
    func compactAndWideRegions(accessibility: Bool) {
        for (form, size) in [(NowPlayingForm.compact, Self.phone), (.wide, Self.tablet)] {
            let plan = VinylLayoutPlan(form: form, container: size, margin: 20, spacing: 16, isAccessibilitySize: accessibility)
            #expect(plan.discDiameter >= 96)
            #expect(CGRect(origin: .zero, size: size).contains(plan.discFrame))
            #expect(plan.discRegion.contains(plan.discFrame))
            #expect(!plan.discFrame.intersects(plan.controlsRegion))
            #expect(plan.controlsRegion.height > 0)
        }
    }

    @Test("halfFold：控件区与唱片都不压折痕（HalfFoldLayout）", arguments: [false, true])
    func halfFoldAvoidsCrease(vertical: Bool) {
        let size = vertical ? Self.tablet : Self.phone
        let crease = vertical
            ? CGRect(x: size.width / 2 - 12, y: 0, width: 24, height: size.height)
            : CGRect(x: 0, y: size.height / 2 - 12, width: size.width, height: 24)
        let fold = HalfFoldInfo(creaseFrame: crease, orientation: vertical ? .vertical : .horizontal)
        let layout = HalfFoldLayout(container: size, fold: fold)
        for accessibility in [false, true] {
            let plan = VinylLayoutPlan(form: .halfFold(fold), container: size, margin: 20, spacing: 16, isAccessibilitySize: accessibility)
            #expect(plan.discRegion == layout.artworkRegion)
            #expect(plan.controlsRegion == layout.controlsRegion)
            #expect(!plan.controlsRegion.intersects(crease))
            #expect(!plan.discFrame.intersects(crease))
            #expect(plan.discRegion.contains(plan.discFrame))
            #expect(!plan.discFrame.intersects(plan.controlsRegion))
            #expect(plan.discDiameter > 200)
        }
    }

    // MARK: 动态封面配色（App 侧）

    @Test("封面主色：占位图确定、远程图片取不到")
    func dominantColor() {
        let color = ArtworkSource.placeholder(seed: "track-1").dominantColor
        #expect(color != nil)
        #expect(color == ArtworkSource.placeholder(seed: "track-1").dominantColor)
        #expect(ArtworkSource.url(URL(string: "https://example.com/a.jpg")!).dominantColor == nil)
    }

    @Test("只有开了 dynamicArtworkColors 的主题才派生；语义色不变、对比度达标")
    func themeAppliesArtworkColors() {
        let plain = Theme.defaultLight
        #expect(plain.applyingArtworkColors(from: .placeholder(seed: "track-1")) == plain)

        var tokens = plain.tokens
        tokens.dynamicArtworkColors = true
        let dynamic = Theme(tokens: tokens)
        #expect(dynamic.applyingArtworkColors(from: nil) == dynamic)
        for seed in ["track-1", "track-2", "album-7"] {
            let derived = dynamic.applyingArtworkColors(from: .placeholder(seed: seed))
            #expect(derived.tokens.colors.textPrimary == tokens.colors.textPrimary)
            #expect(derived.tokens.colors.textSecondary == tokens.colors.textSecondary)
            #expect(derived.tokens.colors.danger == tokens.colors.danger)
            #expect(derived.tokens.colors.onAccent == tokens.colors.onAccent)
            #expect(DynamicArtworkPalette.meetsRequirements(derived.tokens.colors))
            #expect(derived.motion == dynamic.motion)
            #expect(derived.layoutId == dynamic.layoutId)
        }
    }
}

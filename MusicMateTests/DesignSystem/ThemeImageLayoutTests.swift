import CoreGraphics
import MusicMateCore
import SwiftUI
import Testing
@testable import MusicMate

/// 背景图 cover 裁切（焦点尽量居中、不露边）、fit 位置与解码尺寸计算。
struct ThemeImageLayoutTests {
    private static let containers = [
        CGSize(width: 390, height: 846), // iPhone 竖屏
        CGSize(width: 846, height: 390), // iPhone 横屏
        CGSize(width: 700, height: 980), // 折叠屏内屏竖向
        CGSize(width: 980, height: 700),
        CGSize(width: 100, height: 100),
    ]
    private static let images = [
        CGSize(width: 2048, height: 2048),
        CGSize(width: 3000, height: 1000),
        CGSize(width: 1290, height: 2796),
    ]
    private static let focuses = [
        ThemeFocusPoint(x: 0, y: 0), ThemeFocusPoint(x: 1, y: 0), ThemeFocusPoint(x: 0, y: 1), ThemeFocusPoint(x: 1, y: 1),
        ThemeFocusPoint(x: 0.5, y: 0.5), ThemeFocusPoint(x: 0.1, y: 0.85),
    ]
    private static let epsilon: CGFloat = 1e-9

    @Test func coverNeverExposesEdges() {
        for container in Self.containers {
            for image in Self.images {
                for focus in Self.focuses {
                    let frame = ThemeImageLayout.coverFrame(imageSize: image, containerSize: container, focus: focus)
                    let label = "\(image) in \(container) focus (\(focus.x), \(focus.y)): \(frame)"
                    #expect(frame.minX <= Self.epsilon && frame.minY <= Self.epsilon, "\(label)")
                    #expect(frame.maxX >= container.width - Self.epsilon, "\(label)")
                    #expect(frame.maxY >= container.height - Self.epsilon, "\(label)")
                    // 等比缩放，且刚好盖住：至少一边与容器相等。
                    #expect(abs(frame.width / frame.height - image.width / image.height) < 1e-9, "\(label)")
                    #expect(frame.width == container.width || frame.height == container.height, "\(label)")
                }
            }
        }
    }

    @Test func cornerFocusSnapsImageToThatCorner() {
        let image = CGSize(width: 2048, height: 2048)
        let portrait = CGSize(width: 390, height: 846)
        let topLeft = ThemeImageLayout.coverFrame(imageSize: image, containerSize: portrait, focus: ThemeFocusPoint(x: 0, y: 0))
        #expect(topLeft.minX == 0 && topLeft.minY == 0)
        let bottomRight = ThemeImageLayout.coverFrame(imageSize: image, containerSize: portrait, focus: ThemeFocusPoint(x: 1, y: 1))
        #expect(abs(bottomRight.maxX - portrait.width) < Self.epsilon)
        #expect(abs(bottomRight.maxY - portrait.height) < Self.epsilon)
    }

    @Test func focusIsCenteredWhenThereIsRoom() {
        // 2000×1000 盖住 100×100 → 200×100；焦点 x = 0.4 × 200 = 80，居中需要左移 30。
        let frame = ThemeImageLayout.coverFrame(
            imageSize: CGSize(width: 2000, height: 1000),
            containerSize: CGSize(width: 100, height: 100),
            focus: ThemeFocusPoint(x: 0.4, y: 0.9)
        )
        #expect(abs(frame.minX + 30) < Self.epsilon)
        #expect(abs(frame.minX + 0.4 * frame.width - 50) < Self.epsilon)
        // 高度刚好贴合，y 方向没有可移动的余地。
        #expect(frame.minY == 0 && frame.height == 100)
    }

    @Test func matchesThemeSpecVisibleRanges() {
        // ThemeSpec 7.3 的 Vinyl 示例：2048² 背景、focus (0.5, 0.42)。
        let image = CGSize(width: 2048, height: 2048)
        let focus = ThemeFocusPoint(x: 0.5, y: 0.42)

        let portrait = CGSize(width: 100, height: 217) // iPhone 竖屏 1:2.17：可见 x 0.27–0.73
        let p = ThemeImageLayout.coverFrame(imageSize: image, containerSize: portrait, focus: focus)
        #expect(abs(-p.minX / p.width - 0.27) < 0.005)
        #expect(abs((portrait.width - p.minX) / p.width - 0.73) < 0.005)

        let landscape = CGSize(width: 217, height: 100) // iPhone 横屏 2.17:1：可见 y 0.19–0.65
        let l = ThemeImageLayout.coverFrame(imageSize: image, containerSize: landscape, focus: focus)
        #expect(abs(-l.minY / l.height - 0.19) < 0.005)
        #expect(abs((landscape.height - l.minY) / l.height - 0.65) < 0.005)

        let duo = CGSize(width: 140, height: 100) // Duo 内屏横向 1.4:1：可见 y 0.06–0.78
        let d = ThemeImageLayout.coverFrame(imageSize: image, containerSize: duo, focus: focus)
        #expect(abs(-d.minY / d.height - 0.06) < 0.005)
        #expect(abs((duo.height - d.minY) / d.height - 0.78) < 0.005)
    }

    @Test func degenerateSizesFillContainer() {
        let container = CGSize(width: 300, height: 200)
        #expect(ThemeImageLayout.coverFrame(imageSize: .zero, containerSize: container, focus: .center) == CGRect(origin: .zero, size: container))
        #expect(ThemeImageLayout.fitFrame(imageSize: .zero, containerSize: container, alignment: .center) == .zero)
    }

    @Test func fitFrameAlignsInsideContainer() {
        let wide = CGSize(width: 200, height: 100)
        let square = CGSize(width: 100, height: 100)
        #expect(ThemeImageLayout.fitFrame(imageSize: wide, containerSize: square, alignment: .bottomTrailing)
            == CGRect(x: 0, y: 50, width: 100, height: 50))
        #expect(ThemeImageLayout.fitFrame(imageSize: wide, containerSize: square, alignment: .center)
            == CGRect(x: 0, y: 25, width: 100, height: 50))
        #expect(ThemeImageLayout.fitFrame(imageSize: CGSize(width: 50, height: 100), containerSize: square, alignment: .topLeading)
            == CGRect(x: 0, y: 0, width: 50, height: 100))
    }

    @Test func requiredPixelSizeFollowsDisplayAndNeverUpscales() {
        let image = CGSize(width: 3000, height: 2000)
        let target = CGSize(width: 300, height: 300)
        // cover：按较大的缩放比 0.15 → 450×300。
        #expect(ThemeImageLayout.maxPixelSize(imageSize: image, targetPixelSize: target, covers: true) == 450)
        // fit：按较小的缩放比 0.1 → 300×200。
        #expect(ThemeImageLayout.maxPixelSize(imageSize: image, targetPixelSize: target, covers: false) == 300)
        // 显示区域比原图大：保持原尺寸。
        #expect(ThemeImageLayout.maxPixelSize(imageSize: image, targetPixelSize: CGSize(width: 8000, height: 8000), covers: true) == 3000)
        #expect(ThemeImageLayout.maxPixelSize(imageSize: .zero, targetPixelSize: target, covers: true) == 1)
    }
}

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import MusicMate

/// 导入主题图片：ImageIO 降采样不超过目标像素、不放大、尺寸上限、缓存、包内路径检查。
struct ThemeImageLoaderTests {
    /// 临时目录里用 CoreGraphics 生成一张 PNG。
    private static func makePNG(width: Int, height: Int, in directory: URL, name: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 0.9, green: 0.7, blue: 0.1, alpha: 1))
        context.fillEllipse(in: CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        let image = try #require(context.makeImage())
        let url = directory.appending(path: name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private static func makeDirectory() -> URL {
        URL.temporaryDirectory.appending(path: "ThemeImageLoaderTests/\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    @Test func downsampleNeverExceedsTargetPixels() throws {
        let directory = Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try Self.makePNG(width: 3000, height: 2000, in: directory, name: "big.png")

        #expect(ThemeImageLoader.pixelSize(at: url) == CGSize(width: 3000, height: 2000))
        for target in [64, 300, 512, 1024] {
            let image = try #require(ThemeImageLoader.downsample(at: url, maxPixelSize: target))
            #expect(max(image.width, image.height) <= target)
            #expect(max(image.width, image.height) >= target - 1)
            // 等比：3:2。
            #expect(abs(Double(image.width) / Double(image.height) - 1.5) < 0.02)
        }
        // 目标比原图大：不放大。
        let original = try #require(ThemeImageLoader.downsample(at: url, maxPixelSize: 8000))
        #expect(original.width == 3000 && original.height == 2000)
    }

    @Test func loaderDecodesOnlyWhatTheDisplayNeedsAndCaches() async throws {
        let directory = Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try Self.makePNG(width: 3000, height: 2000, in: directory, name: "background.png")
        let loader = ThemeImageLoader(countLimit: 8, totalCostLimit: 64 * 1024 * 1024)

        // cover 300×300 像素的显示区域：需要 450×300。
        let cover = ThemeImageLoader.Request(url: url, targetPixelWidth: 300, targetPixelHeight: 300, covers: true)
        #expect(loader.cachedImage(for: cover) == nil)
        let image = try #require(await loader.image(for: cover))
        #expect(image.width <= 450 && image.height <= 300)
        #expect(image.width >= 449 && image.height >= 299) // 仍能盖住显示区域
        // 第二次直接命中缓存（同一个对象）。
        let cached = try #require(loader.cachedImage(for: cover))
        #expect(cached === image)
        #expect(await loader.image(for: cover) === image)

        // fit 同样的区域：只要 300×200。
        let fit = ThemeImageLoader.Request(url: url, targetPixelWidth: 300, targetPixelHeight: 300, covers: false)
        let fitted = try #require(await loader.image(for: fit))
        #expect(fitted.width <= 300 && fitted.height <= 200)
    }

    @Test func oversizedOrMissingSourcesAreRejected() async throws {
        let directory = Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // 超过 4096 像素（与导入校验 assetTooLarge 一致）：不解码。
        let huge = try Self.makePNG(width: 4100, height: 8, in: directory, name: "huge.png")
        #expect(ThemeImageLoader.pixelSize(at: huge) == nil)
        #expect(ThemeImageLoader.downsample(at: huge, maxPixelSize: 512) == nil)
        let loader = ThemeImageLoader()
        let request = ThemeImageLoader.Request(url: huge, targetPixelWidth: 100, targetPixelHeight: 100, covers: true)
        #expect(await loader.image(for: request) == nil)

        let missing = directory.appending(path: "missing.png")
        #expect(ThemeImageLoader.pixelSize(at: missing) == nil)
        let missingRequest = ThemeImageLoader.Request(url: missing, targetPixelWidth: 100, targetPixelHeight: 100, covers: false)
        #expect(await loader.image(for: missingRequest) == nil)
    }

    @Test func packageFileURLStaysInsidePackage() {
        let directory = URL(filePath: "/tmp/themes/sample", directoryHint: .isDirectory)
        #expect(ThemeImageLoader.fileURL(for: "assets/background.webp", in: directory)?.path(percentEncoded: false)
            == "/tmp/themes/sample/assets/background.webp")
        #expect(ThemeImageLoader.fileURL(for: "../other/assets/x.png", in: directory) == nil)
        #expect(ThemeImageLoader.fileURL(for: "assets/../../x.png", in: directory) == nil)
        // 同前缀的兄弟目录也不算包内。
        #expect(ThemeImageLoader.fileURL(for: "../sample-evil/x.png", in: directory) == nil)
    }
}

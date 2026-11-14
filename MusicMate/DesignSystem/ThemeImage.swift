import CoreGraphics
import Foundation
import ImageIO
import MusicMateCore
import SwiftUI
import Synchronization
import UIKit

/// 主题图片的显示方式。
nonisolated enum ThemeImageFill: Hashable, Sendable {
    /// cover 铺满：等比缩放到刚好盖住容器，焦点尽量居中且不露边（ThemeSpec 7.3）。背景图用。
    case cover(focus: ThemeFocusPoint)
    /// 完整显示在容器内并按 alignment 对齐。装饰图、唱片图、预览图用。
    case fit(alignment: UnitPoint)
    /// 平铺（纹理）：图片按 @2x 计，最长边最多解码到 `ThemeImageLayout.maxTilePixelSize`。
    case tile
}

/// 主题图片的布局与解码尺寸计算（纯函数）。
nonisolated enum ThemeImageLayout {
    /// 纹理平铺时每 pt 对应的图片像素（按 @2x 设计）。
    static let tilePixelsPerPoint: CGFloat = 2
    /// 纹理最多解码到的最长边（像素）。
    static let maxTilePixelSize: CGFloat = 1024

    /// cover 铺满时图片在容器坐标系里的位置和大小：等比缩放到刚好盖住容器；让 focus 落在容器中点，
    /// 但偏移夹在 [容器 − 图片, 0] 之间，所以焦点靠边时图片贴边而不露出底色。
    /// 等价于 ThemeSpec 7.3 的可见范围 `x0 = clamp(fx − w/2, 0, 1 − w)`。
    static func coverFrame(imageSize: CGSize, containerSize: CGSize, focus: ThemeFocusPoint) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let widthScale = containerSize.width / imageSize.width
        let heightScale = containerSize.height / imageSize.height
        // 贴合的一边直接取容器尺寸，避免浮点误差留下细缝。
        let size = widthScale >= heightScale
            ? CGSize(width: containerSize.width, height: imageSize.height * widthScale)
            : CGSize(width: imageSize.width * heightScale, height: containerSize.height)
        return CGRect(
            x: clampedOffset(container: containerSize.width, content: size.width, focus: focus.x),
            y: clampedOffset(container: containerSize.height, content: size.height, focus: focus.y),
            width: size.width,
            height: size.height
        )
    }

    /// 完整显示（fit）时图片在容器里的位置和大小，余下的空间按 alignment 分配。
    static func fitFrame(imageSize: CGSize, containerSize: CGSize, alignment: UnitPoint) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, containerSize.width > 0, containerSize.height > 0 else {
            return .zero
        }
        let widthScale = containerSize.width / imageSize.width
        let heightScale = containerSize.height / imageSize.height
        let size = widthScale <= heightScale
            ? CGSize(width: containerSize.width, height: imageSize.height * widthScale)
            : CGSize(width: imageSize.width * heightScale, height: containerSize.height)
        let x = (containerSize.width - size.width) * min(max(alignment.x, 0), 1)
        let y = (containerSize.height - size.height) * min(max(alignment.y, 0), 1)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// 解码所需的最长边像素：按显示后的像素尺寸（cover 取较大的缩放比，fit 取较小的），不放大原图。
    static func maxPixelSize(imageSize: CGSize, targetPixelSize: CGSize, covers: Bool) -> Int {
        guard imageSize.width > 0, imageSize.height > 0 else { return 1 }
        let widthScale = targetPixelSize.width / imageSize.width
        let heightScale = targetPixelSize.height / imageSize.height
        let scale = min(covers ? max(widthScale, heightScale) : min(widthScale, heightScale), 1)
        let longest = max(imageSize.width, imageSize.height) * scale
        return max(1, Int((longest - 1e-6).rounded(.up)))
    }

    /// 让内容上 focus 处落在容器中点所需的偏移，夹到 [container − content, 0]。
    private static func clampedOffset(container: CGFloat, content: CGFloat, focus: Double) -> CGFloat {
        let unit = CGFloat(min(max(focus, ThemeFocusPoint.range.lowerBound), ThemeFocusPoint.range.upperBound))
        let centered = container / 2 - unit * content
        return min(max(centered, container - content), 0)
    }
}

/// 导入主题包内图片的加载（PRD“图片解码有上限”）：ImageIO 降采样到显示所需的像素尺寸，NSCache 缓存
/// （按数量与字节数设上限），解码在后台进行。
/// NSCache 本身线程安全，其余成员不可变，因此标为 `@unchecked Sendable`。
nonisolated final class ThemeImageLoader: @unchecked Sendable {
    /// 一次加载：文件 + 显示区域的像素尺寸 + 是否 cover（决定所需像素）。
    nonisolated struct Request: Hashable, Sendable {
        var url: URL
        var targetPixelWidth: Int
        var targetPixelHeight: Int
        var covers: Bool
    }

    static let shared = ThemeImageLoader()

    /// 与导入校验一致（ThemeSpec：宽、高都不超过 4096 像素，`assetTooLarge`）；超过的不解码。
    static let maxSourcePixelDimension: CGFloat = 4096

    private nonisolated final class Entry: Sendable {
        let image: CGImage
        let cost: Int
        init(_ image: CGImage, cost: Int) {
            self.image = image
            self.cost = cost
        }
    }

    /// 记下缓存里每张图的字节数（NSCache 不提供当前总量），供“设置 > 存储与缓存”显示；
    /// NSCache 淘汰、移除对象时经代理回调扣除。
    private nonisolated final class CostLedger: NSObject, NSCacheDelegate, Sendable {
        private let costs = Mutex<[ObjectIdentifier: Int]>([:])

        var total: Int { costs.withLock { $0.values.reduce(0, +) } }

        func record(_ entry: Entry) {
            costs.withLock { $0[ObjectIdentifier(entry)] = entry.cost }
        }

        func removeAll() {
            costs.withLock { $0.removeAll() }
        }

        func cache(_ cache: NSCache<AnyObject, AnyObject>, willEvictObject obj: Any) {
            guard let entry = obj as? Entry else { return }
            costs.withLock { $0[ObjectIdentifier(entry)] = nil }
        }
    }

    private let cache = NSCache<NSString, Entry>()
    /// NSCache 的 delegate 是弱引用，由这里持有。
    private let ledger = CostLedger()

    init(countLimit: Int = 24, totalCostLimit: Int = 48 * 1024 * 1024) {
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
        cache.delegate = ledger
    }

    /// 已缓存的结果（同步，视图刷新时先查这里，避免闪烁）。
    func cachedImage(for request: Request) -> CGImage? {
        cache.object(forKey: Self.cacheKey(request))?.image
    }

    /// 缓存中已解码位图的大致字节数（设置 > 存储与缓存）。
    var cachedByteCount: Int { ledger.total }

    /// 清空解码缓存（设置 > 存储与缓存 > 清除缓存）：之后按需重新解码，主题包文件不受影响。
    func removeAll() {
        cache.removeAllObjects()
        ledger.removeAll()
    }

    /// 读尺寸 → 算所需像素 → 降采样解码 → 写缓存。在后台执行；文件缺失、损坏或超过尺寸上限时返回 nil。
    @concurrent
    func image(for request: Request) async -> CGImage? {
        if let cached = cachedImage(for: request) {
            return cached
        }
        guard let source = Self.makeSource(request.url), let size = Self.pixelSize(of: source) else {
            return nil
        }
        let target = CGSize(width: request.targetPixelWidth, height: request.targetPixelHeight)
        let maxPixelSize = ThemeImageLayout.maxPixelSize(imageSize: size, targetPixelSize: target, covers: request.covers)
        guard let image = Self.thumbnail(of: source, maxPixelSize: maxPixelSize) else {
            return nil
        }
        let entry = Entry(image, cost: image.bytesPerRow * image.height)
        ledger.record(entry)  // 先记账：超出上限立即被淘汰时，回调能把它扣掉
        cache.setObject(entry, forKey: Self.cacheKey(request), cost: entry.cost)
        return image
    }

    /// 包内文件的绝对地址；路径越出包根目录时返回 nil（manifest 已做过路径检查，这里再兜一次底）。
    static func fileURL(for path: String, in directory: URL) -> URL? {
        let root = directory.standardizedFileURL.path(percentEncoded: false)
        let prefix = root.hasSuffix("/") ? root : root + "/"
        let url = directory.appending(path: path).standardizedFileURL
        guard url.path(percentEncoded: false).hasPrefix(prefix) else { return nil }
        return url
    }

    /// 原图像素尺寸（只读文件头，不解码；已按 EXIF 方向转正）。读不到或超过尺寸上限时返回 nil。
    static func pixelSize(at url: URL) -> CGSize? {
        makeSource(url).flatMap(pixelSize(of:))
    }

    /// 同步降采样解码：最长边不超过 `maxPixelSize`，不放大原图。调用方负责放到后台。
    static func downsample(at url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = makeSource(url), pixelSize(of: source) != nil else { return nil }
        return thumbnail(of: source, maxPixelSize: maxPixelSize)
    }

    private static func makeSource(_ url: URL) -> CGImageSource? {
        CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    private static func pixelSize(of source: CGImageSource) -> CGSize? {
        guard CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0,
              CGFloat(max(width, height)) <= maxSourcePixelDimension
        else {
            return nil
        }
        // EXIF 方向 5–8 旋转了 90°：显示时宽高互换。
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return (5...8).contains(orientation)
            ? CGSize(width: height, height: width)
            : CGSize(width: width, height: height)
    }

    private static func thumbnail(of source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func cacheKey(_ request: Request) -> NSString {
        let mode = request.covers ? "cover" : "fit"
        return "\(request.url.path(percentEncoded: false))|\(request.targetPixelWidth)x\(request.targetPixelHeight)|\(mode)" as NSString
    }
}

/// 显示一张主题图片；不参与无障碍、不接收点击，铺满父视图给的空间。
/// - `.bundleAsset` 走 asset catalog；
/// - `.packageFile` 需要主题包根目录（通常是 `theme.packageDirectory`），按显示尺寸在后台降采样解码并缓存，
///   解码完成前不显示（动效打开时淡入）。
struct ThemeImageView: View {
    let source: ThemeImageSource
    var packageDirectory: URL?
    var fill: ThemeImageFill

    init(source: ThemeImageSource, packageDirectory: URL? = nil, fill: ThemeImageFill = .fit(alignment: .center)) {
        self.source = source
        self.packageDirectory = packageDirectory
        self.fill = fill
    }

    var body: some View {
        GeometryReader { proxy in
            ThemeImageCanvas(source: source, packageDirectory: packageDirectory, fill: fill, size: proxy.size)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct ThemeImageCanvas: View {
    let source: ThemeImageSource
    let packageDirectory: URL?
    let fill: ThemeImageFill
    let size: CGSize

    @Environment(\.displayScale) private var displayScale
    @Environment(\.theme) private var theme
    @State private var loaded: Loaded?

    private struct Loaded {
        let request: ThemeImageLoader.Request
        let image: CGImage
    }

    var body: some View {
        switch source {
        case .bundleAsset(let name):
            if let image = UIImage(named: name, in: .main, with: nil) {
                bundleImage(image)
            }
        case .packageFile(let path):
            let request = makeRequest(path: path)
            ZStack {
                if let request, let image = currentImage(for: request) {
                    placed(Image(decorative: image, scale: imageScale), imageSize: CGSize(width: image.width, height: image.height))
                        .transition(.opacity)
                }
            }
            .task(id: request) { await load(request) }
        }
    }

    /// 平铺时按 @2x 计；其余情况图片会被缩放到计算出的尺寸，scale 只影响平铺。
    private var imageScale: CGFloat {
        switch fill {
        case .tile: ThemeImageLayout.tilePixelsPerPoint
        case .cover, .fit: displayScale
        }
    }

    @ViewBuilder
    private func bundleImage(_ image: UIImage) -> some View {
        if case .tile = fill, let cgImage = image.cgImage {
            placed(
                Image(decorative: cgImage, scale: ThemeImageLayout.tilePixelsPerPoint),
                imageSize: CGSize(width: cgImage.width, height: cgImage.height)
            )
        } else {
            placed(Image(uiImage: image), imageSize: image.size)
        }
    }

    @ViewBuilder
    private func placed(_ image: Image, imageSize: CGSize) -> some View {
        switch fill {
        case .cover(let focus):
            positioned(image, in: ThemeImageLayout.coverFrame(imageSize: imageSize, containerSize: size, focus: focus))
        case .fit(let alignment):
            positioned(image, in: ThemeImageLayout.fitFrame(imageSize: imageSize, containerSize: size, alignment: alignment))
        case .tile:
            image
                .resizable(resizingMode: .tile)
                .frame(width: size.width, height: size.height)
        }
    }

    private func positioned(_ image: Image, in frame: CGRect) -> some View {
        image
            .resizable()
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
    }

    private func makeRequest(path: String) -> ThemeImageLoader.Request? {
        guard let packageDirectory, size.width > 0, size.height > 0,
              let url = ThemeImageLoader.fileURL(for: path, in: packageDirectory)
        else {
            return nil
        }
        switch fill {
        case .cover:
            return ThemeImageLoader.Request(url: url, targetPixelWidth: pixels(size.width), targetPixelHeight: pixels(size.height), covers: true)
        case .fit:
            return ThemeImageLoader.Request(url: url, targetPixelWidth: pixels(size.width), targetPixelHeight: pixels(size.height), covers: false)
        case .tile:
            let edge = Int(ThemeImageLayout.maxTilePixelSize)
            return ThemeImageLoader.Request(url: url, targetPixelWidth: edge, targetPixelHeight: edge, covers: false)
        }
    }

    private func pixels(_ points: CGFloat) -> Int {
        Int((points * displayScale).rounded(.up))
    }

    /// 优先用与当前尺寸完全匹配的缓存；尺寸变化、重新解码期间先显示同一文件的上一张。
    private func currentImage(for request: ThemeImageLoader.Request) -> CGImage? {
        if let cached = ThemeImageLoader.shared.cachedImage(for: request) {
            return cached
        }
        if let loaded, loaded.request.url == request.url {
            return loaded.image
        }
        return nil
    }

    private func load(_ request: ThemeImageLoader.Request?) async {
        guard let request else { return }
        if let cached = ThemeImageLoader.shared.cachedImage(for: request) {
            loaded = Loaded(request: request, image: cached)
            return
        }
        guard let image = await ThemeImageLoader.shared.image(for: request), !Task.isCancelled else { return }
        withAnimation(theme.motion.animation) {
            loaded = Loaded(request: request, image: image)
        }
    }
}

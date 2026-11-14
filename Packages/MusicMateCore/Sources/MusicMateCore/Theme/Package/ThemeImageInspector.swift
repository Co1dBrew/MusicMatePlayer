import Foundation
import ImageIO
import ZIPFoundation

/// 主题包里的一张图片：格式（按文件头识别，不看扩展名）与像素尺寸。
public struct ThemePackageImage: Sendable, Hashable {
    public enum Format: String, Sendable, Hashable, CaseIterable, Codable {
        case png, jpeg, webp, heic

        public var displayName: String {
            switch self {
            case .png: "PNG"
            case .jpeg: "JPEG"
            case .webp: "WebP"
            case .heic: "HEIC"
            }
        }
    }

    public var format: Format
    public var width: Int
    public var height: Int

    public init(format: Format, width: Int, height: Int) {
        self.format = format
        self.width = width
        self.height = height
    }
}

/// 图片检查，对应 tools/themekit.py 的 `sniff_image`、`image_dimensions` 与 `_pil_decode_problem`。
///
/// - 格式识别与文件头尺寸：与 themekit 逐字节相同（尺寸只读文件头，不解码像素）。
/// - 完整性（themekit 用 Pillow 完整解码）：ImageIO 对截断的图片照样返回图像、不报错，所以这里按 Pillow
///   会失败的情形做结构检查——PNG 校验头部各块的 CRC 并解出全部扫描行（只数字节、检查行过滤类型，不保留像素），
///   JPEG 要有完整的扫描数据和结束标记，WebP 的 RIFF / 块长度不能超出文件。
///   另外用 ImageIO 读像素尺寸（不解码像素）核对文件头，并确认系统解码器能为它创建图像。
/// - HEIC：themekit 只查文件头（Pillow 解不了）；App 另外要求 ImageIO 能识别，且每一帧都不超过 4096×4096。
enum ThemeImageInspector {
    struct HeaderError: Error, Sendable {
        var message: String
    }

    enum DecodeCheck: Equatable, Sendable {
        case ok
        case invalid(String)
        /// 只用于 HEIC：ImageIO 读到的某一帧超过上限（themekit 取 ispe 的最大值，ImageIO 才是 App 实际用的解码器）。
        case tooLarge(width: Int, height: Int)
    }

    // MARK: 格式识别（sniff_image）

    static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let heicBrands: Set<[UInt8]> = Set(["heic", "heix", "heim", "heis", "hevc", "hevx", "hevm", "hevs"].map { Array($0.utf8) })
    private static let genericHEIFBrands: Set<[UInt8]> = Set(["mif1", "msf1"].map { Array($0.utf8) })

    static func sniff(_ data: [UInt8]) -> ThemePackageImage.Format? {
        if data.isEmpty {
            return nil
        }
        if data.starts(with: pngSignature) {
            return .png
        }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) {
            return .jpeg
        }
        if data.count >= 12, data[0..<4].elementsEqual("RIFF".utf8), data[8..<12].elementsEqual("WEBP".utf8) {
            return .webp
        }
        return isHEIC(data) ? .heic : nil
    }

    private static func isHEIC(_ data: [UInt8]) -> Bool {
        guard data.count >= 16, data[4..<8].elementsEqual("ftyp".utf8) else { return false }
        let size = Int(data.be32(at: 0))
        guard size >= 16, size <= min(data.count, 4096) else { return false }
        let major = Array(data[8..<12])
        if heicBrands.contains(major) {
            return true
        }
        guard genericHEIFBrands.contains(major) else { return false }
        var index = 16
        while index < size - 3 {
            if heicBrands.contains(Array(data[index..<(index + 4)])) {
                return true
            }
            index += 4
        }
        return false
    }

    // MARK: 文件头尺寸（image_dimensions）

    static func headerDimensions(
        _ data: [UInt8],
        format: ThemePackageImage.Format
    ) throws(HeaderError) -> (width: Int, height: Int) {
        let size: (width: Int, height: Int)
        switch format {
        case .png: size = try pngSize(data)
        case .jpeg: size = try jpegSize(data)
        case .webp: size = try webpSize(data)
        case .heic: size = try heicSize(data)
        }
        guard size.width > 0, size.height > 0 else { throw HeaderError(message: "文件头里的尺寸为 0") }
        return size
    }

    private static func pngSize(_ data: [UInt8]) throws(HeaderError) -> (width: Int, height: Int) {
        guard data.count >= 33 else { throw HeaderError(message: "PNG 文件头不完整") }
        guard data.be32(at: 8) == 13, data[12..<16].elementsEqual("IHDR".utf8) else {
            throw HeaderError(message: "PNG 第一个块不是 IHDR")
        }
        return (Int(data.be32(at: 16)), Int(data.be32(at: 20)))
    }

    private static let jpegStartOfFrame: Set<UInt8> = [0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF]

    private static func jpegSize(_ data: [UInt8]) throws(HeaderError) -> (width: Int, height: Int) {
        var index = 2
        let count = data.count
        while index < count {
            guard data[index] == 0xFF else { throw HeaderError(message: "JPEG 段结构异常") }
            while index < count && data[index] == 0xFF {
                index += 1
            }
            if index >= count {
                break
            }
            let marker = data[index]
            index += 1
            if marker == 0x01 || (0xD0...0xD8).contains(marker) {
                continue
            }
            if marker == 0xD9 || marker == 0xDA {
                break
            }
            if index + 2 > count {
                break
            }
            let length = Int(data[index]) << 8 | Int(data[index + 1])
            guard length >= 2 else { throw HeaderError(message: "JPEG 段长度异常") }
            if jpegStartOfFrame.contains(marker) {
                if index + 7 > count {
                    break
                }
                let height = Int(data[index + 3]) << 8 | Int(data[index + 4])
                let width = Int(data[index + 5]) << 8 | Int(data[index + 6])
                return (width, height)
            }
            index += length
        }
        throw HeaderError(message: "JPEG 里找不到尺寸信息（SOF 段）")
    }

    private static func webpSize(_ data: [UInt8]) throws(HeaderError) -> (width: Int, height: Int) {
        guard data.count >= 30 else { throw HeaderError(message: "WebP 文件头不完整") }
        let chunk = data[12..<16]
        func le24(_ offset: Int) -> Int {
            Int(data[offset]) | Int(data[offset + 1]) << 8 | Int(data[offset + 2]) << 16
        }
        if chunk.elementsEqual("VP8X".utf8) {
            return (1 + le24(24), 1 + le24(27))
        }
        if chunk.elementsEqual("VP8 ".utf8) {
            guard data[23..<26].elementsEqual([0x9D, 0x01, 0x2A]) else { throw HeaderError(message: "WebP（VP8）起始码错误") }
            return (Int(data.u16(at: 26) & 0x3FFF), Int(data.u16(at: 28) & 0x3FFF))
        }
        if chunk.elementsEqual("VP8L".utf8) {
            guard data[20] == 0x2F else { throw HeaderError(message: "WebP（VP8L）签名错误") }
            let bits = Int(data.u32(at: 21))
            return ((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1)
        }
        throw HeaderError(message: "WebP 缺少 VP8 / VP8L / VP8X 块")
    }

    /// ISO BMFF 盒子遍历（与 themekit 的 `_iter_boxes` 相同：遇到越界或长度异常就停止）。
    private static func boxes(_ data: [UInt8], from start: Int, to end: Int) -> [(type: ArraySlice<UInt8>, start: Int, end: Int)] {
        var result: [(type: ArraySlice<UInt8>, start: Int, end: Int)] = []
        var index = start
        while index + 8 <= end {
            var size = UInt64(data.be32(at: index))
            let type = data[(index + 4)..<(index + 8)]
            var header = 8
            if size == 1 {
                if index + 16 > end {
                    break
                }
                size = UInt64(data.be32(at: index + 8)) << 32 | UInt64(data.be32(at: index + 12))
                header = 16
            } else if size == 0 {
                size = UInt64(end - index)
            }
            guard size >= UInt64(header), size <= UInt64(end - index) else { break }
            result.append((type, index + header, index + Int(size)))
            index += Int(size)
        }
        return result
    }

    /// meta/iprp/ipco 下所有 ispe 的最大宽、高（保守：网格图取整图尺寸）。
    private static func heicSize(_ data: [UInt8]) throws(HeaderError) -> (width: Int, height: Int) {
        var dimensions: [(Int, Int)] = []
        for meta in boxes(data, from: 0, to: data.count) where meta.type.elementsEqual("meta".utf8) {
            // meta 是 full box：跳过 version / flags
            for properties in boxes(data, from: meta.start + 4, to: meta.end) where properties.type.elementsEqual("iprp".utf8) {
                for container in boxes(data, from: properties.start, to: properties.end) where container.type.elementsEqual("ipco".utf8) {
                    for item in boxes(data, from: container.start, to: container.end)
                    where item.type.elementsEqual("ispe".utf8) && item.end - item.start >= 12 {
                        dimensions.append((Int(data.be32(at: item.start + 4)), Int(data.be32(at: item.start + 8))))
                    }
                }
            }
        }
        guard !dimensions.isEmpty else { throw HeaderError(message: "HEIC 里找不到尺寸信息（ispe）") }
        return (dimensions.map(\.0).max()!, dimensions.map(\.1).max()!)
    }

    // MARK: 完整性（对应 _pil_decode_problem；只在尺寸不超限之后调用）

    static func decodeCheck(
        _ bytes: [UInt8],
        data: Data,
        format: ThemePackageImage.Format,
        size: (width: Int, height: Int)
    ) -> DecodeCheck {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options), CGImageSourceGetCount(source) > 0 else {
            return .invalid("系统图片解码器无法识别这张图片")
        }
        func pixelSize(at index: Int) -> (width: Int, height: Int)? {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int
            else { return nil }
            return (width, height)
        }
        if format == .heic {
            for index in 0..<min(CGImageSourceGetCount(source), 64) {
                guard let frame = pixelSize(at: index) else { return .invalid("系统图片解码器读不出图片尺寸") }
                if frame.width > ThemePackageInspector.maxImagePixelSide || frame.height > ThemePackageInspector.maxImagePixelSide {
                    return .tooLarge(width: frame.width, height: frame.height)
                }
            }
        } else {
            guard let decoded = pixelSize(at: 0) else { return .invalid("系统图片解码器读不出图片尺寸") }
            if decoded != size {
                return .invalid("解码得到的尺寸 \(decoded.width)×\(decoded.height) 与文件头 \(size.width)×\(size.height) 不一致")
            }
        }
        guard CGImageSourceCreateImageAtIndex(source, 0, options) != nil else {
            return .invalid("系统图片解码器无法为它创建图像")
        }
        let problem: String? = switch format {
        case .png: pngDataProblem(bytes)
        case .jpeg: jpegDataProblem(bytes)
        case .webp: webpDataProblem(bytes)
        case .heic: nil
        }
        return problem.map { .invalid("图片数据无法完整解码（\($0)）") } ?? .ok
    }

    // MARK: PNG

    private static let adam7: [(x: Int, y: Int, dx: Int, dy: Int)] = [
        (0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2),
    ]

    /// Pillow 打开 PNG 时校验 IDAT 之前各块的 CRC，加载时从连续的 IDAT 块里解出全部扫描行；
    /// 数据够用之后的内容（包括缺失的 IEND）不再读取。这里按同样的范围检查。
    static func pngDataProblem(_ data: [UInt8]) -> String? {
        var position = 8
        while true {
            guard position + 8 <= data.count else { return "图像数据（IDAT）之前文件就结束了" }
            let length = Int(data.be32(at: position))
            let type = data[(position + 4)..<(position + 8)]
            let label = String(decoding: type, as: UTF8.self)
            guard type.allSatisfy(isChunkTypeByte) else { return "块类型无效" }
            if type.elementsEqual("IDAT".utf8) {
                break
            }
            guard length <= data.count - position - 12 else { return "\(label) 块不完整" }
            let stored = data.be32(at: position + 8 + length)
            guard Data(data[(position + 4)..<(position + 8 + length)]).crc32(checksum: 0) == stored else {
                return "\(label) 块校验和错误"
            }
            if type.elementsEqual("IEND".utf8) {
                return "没有图像数据（IDAT）"
            }
            position += 12 + length
        }

        // IHDR 已由文件头检查确认是第一个块且长度为 13
        let width = Int(data.be32(at: 16))
        let height = Int(data.be32(at: 20))
        let depth = Int(data[24])
        let colorType = Int(data[25])
        let channels: Int
        switch (colorType, depth) {
        case (0, 1), (0, 2), (0, 4), (0, 8), (0, 16), (3, 1), (3, 2), (3, 4), (3, 8): channels = 1
        case (2, 8), (2, 16): channels = 3
        case (4, 8), (4, 16): channels = 2
        case (6, 8), (6, 16): channels = 4
        default: return "颜色类型 \(colorType) 与位深 \(depth) 的组合无效"
        }
        guard data[27] == 0 else { return "过滤方法无效" }
        let bitsPerPixel = channels * depth
        func rowLength(_ pixels: Int) -> Int { 1 + (pixels * bitsPerPixel + 7) / 8 }
        var passes: [(rows: Int, length: Int)] = []
        if data[28] == 0 {
            passes = [(height, rowLength(width))]
        } else {
            for pass in adam7 {
                let columns = width > pass.x ? (width - pass.x + pass.dx - 1) / pass.dx : 0
                let rows = height > pass.y ? (height - pass.y + pass.dy - 1) / pass.dy : 0
                if columns > 0 && rows > 0 {
                    passes.append((rows, rowLength(columns)))
                }
            }
        }

        var compressed: [UInt8] = []
        while position + 8 <= data.count, data[(position + 4)..<(position + 8)].elementsEqual("IDAT".utf8) {
            let length = Int(data.be32(at: position))
            let start = position + 8
            compressed += data[start..<min(start + length, data.count)]
            position = start + length + 4  // IDAT 的 CRC 不校验（Pillow 也跳过）
        }
        guard compressed.count >= 2 else { return "图像数据不完整" }
        let cmf = Int(compressed[0])
        let flg = Int(compressed[1])
        guard (cmf << 8 | flg) % 31 == 0 else { return "zlib 头校验失败" }
        guard cmf & 0x0F == 8 else { return "未知的压缩方法" }
        guard cmf >> 4 <= 7 else { return "zlib 窗口大小无效" }
        guard flg & 0x20 == 0 else { return "需要预置字典" }

        var pass = 0
        var row = 0
        var offset = 0
        var complete = false
        var badFilter = false
        let result = compressed.withUnsafeBytes { raw in
            Result { () throws(Inflater.Failure) -> Inflater.Outcome in
                try Inflater.inflate(UnsafeRawBufferPointer(rebasing: raw[2...]), flushBeforeCorruptError: true) { chunk in
                    var index = 0
                    while index < chunk.count {
                        if offset == 0 && chunk[index] > 4 {
                            badFilter = true
                            return false
                        }
                        let step = min(passes[pass].length - offset, chunk.count - index)
                        index += step
                        offset += step
                        if offset == passes[pass].length {
                            offset = 0
                            row += 1
                            if row == passes[pass].rows {
                                row = 0
                                pass += 1
                                if pass == passes.count {
                                    complete = true
                                    return false
                                }
                            }
                        }
                    }
                    return true
                }
            }
        }
        if badFilter {
            return "扫描行的过滤类型无效"
        }
        if complete {
            return nil
        }
        if case .failure(.corrupt(let message)) = result {
            return "像素数据解压失败：\(message)"
        }
        return "像素数据不完整（文件可能被截断）"
    }

    private static func isChunkTypeByte(_ byte: UInt8) -> Bool {
        // Pillow：块类型必须匹配 \w{4}
        (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || byte == 0x5F
    }

    // MARK: JPEG

    /// 扫描数据要完整，并以结束标记（EOI）收尾：Pillow 解码时数据不够会报“图像文件被截断”。
    /// 段之间的杂散字节与 libjpeg 一样跳过。
    static func jpegDataProblem(_ data: [UInt8]) -> String? {
        let truncated = "缺少结束标记，文件可能被截断"
        let count = data.count
        var index = 2
        var sawScan = false
        while true {
            while index < count && data[index] != 0xFF {
                index += 1
            }
            while index < count && data[index] == 0xFF {
                index += 1
            }
            guard index < count else { return truncated }
            let marker = data[index]
            index += 1
            if marker == 0xD9 {
                return sawScan ? nil : "没有扫描数据（SOS）"
            }
            if marker == 0x00 || marker == 0x01 || (0xD0...0xD8).contains(marker) {
                continue
            }
            guard index + 2 <= count else { return truncated }
            let length = Int(data[index]) << 8 | Int(data[index + 1])
            guard length >= 2 else { return "段长度异常" }
            guard index + length <= count else { return truncated }
            index += length
            guard marker == 0xDA else { continue }
            sawScan = true
            // 熵编码数据：0xFF 后面跟 0x00（转义）或 RSTn 时仍在扫描数据里
            while true {
                guard let escape = data[index...].firstIndex(of: 0xFF) else { return truncated }
                var next = escape + 1
                while next < count && data[next] == 0xFF {
                    next += 1
                }
                guard next < count else { return truncated }
                if data[next] == 0x00 || (0xD0...0xD7).contains(data[next]) {
                    index = next + 1
                    continue
                }
                index = escape
                break
            }
        }
    }

    // MARK: WebP

    /// RIFF 长度与各块长度不能超出文件（libwebp 对截断的文件报 NOT_ENOUGH_DATA）。
    static func webpDataProblem(_ data: [UInt8]) -> String? {
        let riffSize = Int(data.u32(at: 4))
        guard riffSize >= 12 else { return "RIFF 长度异常" }
        let end = 8 + riffSize
        guard end <= data.count else { return "文件比 RIFF 头声明的短，可能被截断" }
        var position = 12
        var sawImage = false
        while position + 8 <= end {
            let type = data[position..<(position + 4)]
            let size = Int(data.u32(at: position + 4))
            guard size <= end - position - 8 else { return "\(String(decoding: type, as: UTF8.self)) 块超出文件范围" }
            if type.elementsEqual("VP8 ".utf8) || type.elementsEqual("VP8L".utf8) || type.elementsEqual("ANMF".utf8) {
                sawImage = true
            }
            position += 8 + size + (size & 1)
        }
        return sawImage ? nil : "没有图像数据"
    }
}

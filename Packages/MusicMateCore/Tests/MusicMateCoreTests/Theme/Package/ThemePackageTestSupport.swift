import Foundation
import ImageIO
import Testing
import ZIPFoundation
@testable import MusicMateCore

/// 主题包测试的公共工具：夹具路径、临时目录、按字节拼装 ZIP、生成图片。
enum PackageTestSupport {
    static let fixturesDirectory = ThemeTestSupport.repoRoot.appending(path: "ThemeSpec/fixtures")
    static let distDirectory = ThemeTestSupport.repoRoot.appending(path: "ThemeSpec/dist")
    static let appVersion = ThemeTestSupport.appVersion

    /// 每个测试自己的临时目录，测试结束时删除。
    final class TemporaryDirectory {
        let url: URL

        init() throws {
            url = FileManager.default.temporaryDirectory.appending(path: "mm-theme-package-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        deinit {
            try? FileManager.default.removeItem(at: url)
        }

        func write(_ bytes: [UInt8], name: String = "package.mtheme") throws -> URL {
            let file = url.appending(path: name)
            try Data(bytes).write(to: file)
            return file
        }

        /// 指定大小的稀疏文件（内容全 0，不占磁盘）。
        func sparseFile(size: Int, name: String) throws -> URL {
            let file = url.appending(path: name)
            guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(size))
            try handle.close()
            return file
        }
    }

    /// 目录下的全部文件（相对路径 → 内容），不含目录本身。
    static func filesUnder(_ directory: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        let base = directory.standardizedFileURL.path(percentEncoded: false)
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return files
        }
        for case let url as URL in enumerator where (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
            let path = url.standardizedFileURL.path(percentEncoded: false)
            files[String(path.dropFirst(base.count).drop(while: { $0 == "/" }))] = try Data(contentsOf: url)
        }
        return files
    }

    static func contents(of directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []).sorted()
    }

    // MARK: manifest 与图片

    /// 最小合法 manifest（ThemeTestSupport 的基础字段）+ `assets.preview`；`preview` 为 nil 时不写 assets。
    static func manifest(preview: String? = "assets/preview.png", _ changes: KeyValuePairs<String, String?> = [:]) -> [UInt8] {
        var base = ThemeTestSupport.baseMembers
        if let preview {
            base.append((key: "assets", value: "{\"preview\": \(ThemeTestSupport.quoted(preview))}"))
        }
        return Array(ThemeTestSupport.object(base, changes).utf8)
    }

    /// 用 ImageIO 生成纯色图片（PNG / JPEG / HEIC）。HEIC 编码器不可用时返回 nil。
    static func image(width: Int, height: Int, type: String = "public.png") -> [UInt8]? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.9, green: 0.7, blue: 0.1, alpha: 1)
        context.fillEllipse(in: CGRect(x: width / 4, y: height / 4, width: max(1, width / 2), height: max(1, height / 2)))
        guard let image = context.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return [UInt8](output as Data)
    }

    static let previewPNG = image(width: 36, height: 78)!

    // MARK: 用 ZIPFoundation 生成压缩包

    enum ZipItem {
        case file(String, [UInt8])
        case directory(String)
        case symlink(String, target: String)
    }

    static func zipFoundationArchive(_ items: [ZipItem]) throws -> [UInt8] {
        let archive = try Archive(data: Data(), accessMode: .create)
        for item in items {
            switch item {
            case .file(let path, let bytes):
                let data = Data(bytes)
                try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: data.isEmpty ? .none : .deflate) { position, size in
                    data.subdata(in: Int(position)..<(Int(position) + size))
                }
            case .directory(let path):
                try archive.addEntry(with: path, type: .directory, uncompressedSize: Int64(0)) { (_: Int64, _: Int) in Data() }
            case .symlink(let path, let target):
                let data = Data(target.utf8)
                try archive.addEntry(with: path, type: .symlink, uncompressedSize: Int64(data.count)) { position, size in
                    data.subdata(in: Int(position)..<(Int(position) + size))
                }
            }
        }
        guard let data = archive.data else { throw CocoaError(.fileWriteUnknown) }
        return [UInt8](data)
    }

    // MARK: 按字节拼装 ZIP（制造损坏、重叠等 ZIPFoundation 写不出来的情形）

    struct RawEntry {
        var name: [UInt8]
        var content: [UInt8]
        /// 0 = stored，8 = deflate；其他值按 stored 写数据、只改方法字段。
        var method: UInt16 = 8
        var flags: UInt16 = 0x0800
        var externalAttributes: UInt32 = 0o100644 << 16
        var compressed: [UInt8]?
        var crc: UInt32?
        var uncompressedSize: UInt32?
        var compressedSize: UInt32?
        var localName: [UInt8]?
        var localMethod: UInt16?

        init(_ name: String, _ content: [UInt8], method: UInt16 = 8) {
            self.name = Array(name.utf8)
            self.content = content
            self.method = content.isEmpty ? 0 : method
        }

        func payload() throws -> [UInt8] {
            if let compressed { return compressed }
            return method == 8 ? try InflaterTests.appleDeflate(content) : content
        }

        var checksum: UInt32 { crc ?? Data(content).crc32(checksum: 0) }

        func localHeader(payloadCount: Int) -> [UInt8] {
            let localName = localName ?? name
            var header: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
            header += le16(20) + le16(flags) + le16(localMethod ?? method) + le16(0) + le16(0x21)
            header += le32(checksum) + le32(compressedSize ?? UInt32(payloadCount)) + le32(uncompressedSize ?? UInt32(content.count))
            header += le16(UInt16(localName.count)) + le16(0)
            return header + localName
        }

        func centralHeader(payloadCount: Int, offset: Int) -> [UInt8] {
            var header: [UInt8] = [0x50, 0x4B, 0x01, 0x02]
            header += le16(0x0314) + le16(20) + le16(flags) + le16(method) + le16(0) + le16(0x21)
            header += le32(checksum) + le32(compressedSize ?? UInt32(payloadCount)) + le32(uncompressedSize ?? UInt32(content.count))
            header += le16(UInt16(name.count)) + le16(0) + le16(0) + le16(0) + le16(0)
            header += le32(externalAttributes) + le32(UInt32(offset))
            return header + name
        }
    }

    /// 按顺序写本地记录与中央目录。`prefix` 写在最前（偏移不含它，模拟拼接在别的文件后面的压缩包）。
    static func rawArchive(
        _ entries: [RawEntry],
        prefix: [UInt8] = [],
        comment: [UInt8] = [],
        zip64EndRecord: Bool = false,
        patchCentral: (inout [[UInt8]]) -> Void = { _ in }
    ) throws -> [UInt8] {
        var body: [UInt8] = []
        var central: [[UInt8]] = []
        for entry in entries {
            let payload = try entry.payload()
            central.append(entry.centralHeader(payloadCount: payload.count, offset: body.count))
            body += entry.localHeader(payloadCount: payload.count) + payload
        }
        patchCentral(&central)
        let directory = Array(central.joined())
        let directoryOffset = body.count
        body += directory
        if zip64EndRecord {
            let zip64Offset = body.count
            body += [0x50, 0x4B, 0x06, 0x06] + le64(44) + le16(45) + le16(45) + le32(0) + le32(0)
            body += le64(UInt64(central.count)) + le64(UInt64(central.count)) + le64(UInt64(directory.count)) + le64(UInt64(directoryOffset))
            body += [0x50, 0x4B, 0x06, 0x07] + le32(0) + le64(UInt64(zip64Offset)) + le32(1)
            body += [0x50, 0x4B, 0x05, 0x06] + le16(0) + le16(0) + le16(0xFFFF) + le16(0xFFFF)
            body += le32(0xFFFF_FFFF) + le32(0xFFFF_FFFF) + le16(UInt16(comment.count)) + comment
        } else {
            body += [0x50, 0x4B, 0x05, 0x06] + le16(0) + le16(0) + le16(UInt16(central.count)) + le16(UInt16(central.count))
            body += le32(UInt32(directory.count)) + le32(UInt32(directoryOffset)) + le16(UInt16(comment.count)) + comment
        }
        return prefix + body
    }

    static func le16(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8)] }
    static func le32(_ value: UInt32) -> [UInt8] { le16(UInt16(value & 0xFFFF)) + le16(UInt16(value >> 16)) }
    static func le64(_ value: UInt64) -> [UInt8] { le32(UInt32(value & 0xFFFF_FFFF)) + le32(UInt32(value >> 32)) }

    /// 设置环境变量 MM_THEME_PACKAGE_DUMP_DIR 时把生成的压缩包写到该目录，便于用 tools/validate_theme.py 对照。
    static func dumpForPython(_ bytes: [UInt8], name: String) {
        guard let directory = ProcessInfo.processInfo.environment["MM_THEME_PACKAGE_DUMP_DIR"] else { return }
        try? Data(bytes).write(to: URL(filePath: directory).appending(path: name + ".mtheme"))
    }
}

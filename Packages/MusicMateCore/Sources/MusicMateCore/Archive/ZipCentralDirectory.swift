import Foundation

/// ZIP 结构不合法（对应 Python `zipfile` 打开压缩包时抛出的异常，themekit 一律报 corruptArchive）。
struct ZipFormatError: Error, Sendable {
    var message: String
}

/// 中央目录里的一个条目（只读）。
struct ZipEntryRecord: Sendable {
    /// 中央目录里的原始文件名字节。
    var nameBytes: [UInt8]
    /// 按通用位标志第 11 位解码的文件名：置位为 UTF-8（严格解码），否则为 CP437。
    var name: String
    var flags: UInt16
    var method: UInt16
    var crc32: UInt32
    /// 已按 ZIP64 扩展字段修正；超出 Int 范围时为 Int.max（之后的越界检查必然失败）。
    var compressedSize: Int
    var uncompressedSize: UInt64
    var externalAttributes: UInt32
    /// 本地文件头的绝对位置（已加上压缩包前面附加数据的偏移）；可能为负或越界，由调用方检查。
    var localHeaderOffset: Int

    var isDirectory: Bool { nameBytes.last == UInt8(ascii: "/") }
    var isEncrypted: Bool { flags & 0x1 != 0 }
    /// 外部属性高 16 位是 Unix 模式，S_IFLNK（与平台无关）。
    var isSymlink: Bool { (externalAttributes >> 16) & 0xF000 == 0xA000 }
}

/// 只读的轻量 ZIP 结构解析：结束记录（含 ZIP64）、中央目录、本地文件头字段。
///
/// 逐条对应 Python 3.9 `zipfile.ZipFile` 读取目录的方式（tools/themekit.py 的运行环境）：
/// - 结束记录：先看文件最后 22 字节（无注释），否则在最后 64 KB + 22 字节里找最后一个签名；
/// - 中央目录起点 = 结束记录位置 − 目录大小（ZIP64 再减 76），兼容前面附加了数据的压缩包；
/// - 条目按目录字节数逐个读取（不看结束记录里的条目数）；签名错误、目录截断、文件名不是合法 UTF-8、
///   解压版本 > 6.3、扩展字段越界或 ZIP64 字段缺失都算结构错误。
/// 解压不在这里（见 `Inflater` 与 `ThemePackageInspector`）。
struct ZipCentralDirectory: Sendable {
    var entries: [ZipEntryRecord]
    /// 中央目录的绝对起点。
    var start: Int

    static let localHeaderSize = 30
    static let localHeaderSignature: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
    private static let endSignature: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
    private static let zip64LocatorSignature: [UInt8] = [0x50, 0x4B, 0x06, 0x07]
    private static let zip64EndSignature: [UInt8] = [0x50, 0x4B, 0x06, 0x06]
    private static let centralSignature: [UInt8] = [0x50, 0x4B, 0x01, 0x02]
    private static let endSize = 22
    private static let centralSize = 46
    private static let maxExtractVersion = 63

    static func read(_ bytes: [UInt8]) throws(ZipFormatError) -> ZipCentralDirectory {
        let end = try endRecord(bytes)
        // start_dir = offset_cd + concat，其中 concat = 位置 − 大小 − 偏移（ZIP64 再减 76）
        let start = end.location.subtractingSaturating(end.size).subtractingSaturating(end.isZip64 ? 76 : 0)
        guard start >= 0 else { throw ZipFormatError(message: "中央目录位置为负") }
        let concat = start.subtractingSaturating(end.offset)
        let directoryEnd = start.addingSaturating(end.size)
        let directory = start < bytes.count ? bytes[start..<min(directoryEnd, bytes.count)] : []
        var reader = SliceReader(bytes: directory)

        var entries: [ZipEntryRecord] = []
        var consumed = 0
        while consumed < end.size {
            let header = reader.read(centralSize)
            guard header.count == centralSize else { throw ZipFormatError(message: "中央目录被截断") }
            guard header.prefix(4).elementsEqual(centralSignature) else {
                throw ZipFormatError(message: "中央目录签名错误")
            }
            let flags = header.u16(at: 8)
            let nameLength = Int(header.u16(at: 28))
            let extraLength = Int(header.u16(at: 30))
            let commentLength = Int(header.u16(at: 32))
            let nameBytes = Array(reader.read(nameLength))
            let name: String
            if flags & 0x800 != 0 {
                guard let decoded = String(validating: nameBytes, as: UTF8.self) else {
                    throw ZipFormatError(message: "文件名不是合法的 UTF-8")
                }
                name = decoded
            } else {
                name = decodeCP437(nameBytes)
            }
            let extra = reader.read(extraLength)
            _ = reader.read(commentLength)
            guard Int(header[header.startIndex + 6]) <= maxExtractVersion else {
                throw ZipFormatError(message: "不支持的 ZIP 版本")
            }
            var uncompressed = UInt64(header.u32(at: 24))
            var compressed = UInt64(header.u32(at: 20))
            var offset = UInt64(header.u32(at: 42))
            try decodeExtra(extra, uncompressed: &uncompressed, compressed: &compressed, offset: &offset)
            entries.append(ZipEntryRecord(
                nameBytes: nameBytes,
                name: name,
                flags: flags,
                method: header.u16(at: 10),
                crc32: header.u32(at: 16),
                compressedSize: Int(clamping: compressed),
                uncompressedSize: uncompressed,
                externalAttributes: header.u32(at: 38),
                localHeaderOffset: Int(clamping: offset).addingSaturating(concat)
            ))
            consumed += centralSize + nameLength + extraLength + commentLength
        }
        return ZipCentralDirectory(entries: entries, start: start)
    }

    // MARK: 结束记录

    private struct EndRecord {
        var location: Int
        var size: Int
        var offset: Int
        var isZip64: Bool
    }

    private static func endRecord(_ bytes: [UInt8]) throws(ZipFormatError) -> EndRecord {
        let fileSize = bytes.count
        // 无注释：最后 22 字节就是结束记录（Python 的 BytesIO 向前越界时停在 0）
        let tailStart = max(0, fileSize - endSize)
        let tail = bytes[tailStart...]
        var location: Int?
        if tail.count == endSize, tail.prefix(4).elementsEqual(endSignature), tail.suffix(2).allSatisfy({ $0 == 0 }) {
            location = tailStart
        } else {
            let searchStart = max(fileSize - 65_536 - endSize, 0)
            if let found = lastIndex(of: endSignature, in: bytes, from: searchStart) {
                guard found + endSize <= fileSize else { throw ZipFormatError(message: "结束记录不完整") }
                location = found
            }
        }
        guard let location else { throw ZipFormatError(message: "找不到结束记录") }
        let record = bytes[location..<(location + endSize)]
        var end = EndRecord(
            location: location,
            size: Int(record.u32(at: 12)),
            offset: Int(record.u32(at: 16)),
            isZip64: false
        )

        // ZIP64：结束记录前面紧挨着定位记录（20 字节），再往前是 ZIP64 结束记录（56 字节）
        let locatorStart = max(0, location - 20)
        let locator = bytes[locatorStart..<min(locatorStart + 20, fileSize)]
        guard locator.count == 20, locator.prefix(4).elementsEqual(zip64LocatorSignature) else { return end }
        if locator.u32(at: 4) != 0 || locator.u32(at: 16) > 1 {
            throw ZipFormatError(message: "不支持分卷压缩包")
        }
        let zip64Start = max(0, location - 20 - 56)
        let zip64 = bytes[zip64Start..<min(zip64Start + 56, fileSize)]
        guard zip64.count == 56, zip64.prefix(4).elementsEqual(zip64EndSignature) else { return end }
        end.size = Int(clamping: zip64.u64(at: 40))
        end.offset = Int(clamping: zip64.u64(at: 48))
        end.isZip64 = true
        return end
    }

    private static func lastIndex(of pattern: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        var index = bytes.count - pattern.count
        while index >= start {
            if bytes[index] == pattern[0], bytes[index..<(index + pattern.count)].elementsEqual(pattern) {
                return index
            }
            index -= 1
        }
        return nil
    }

    // MARK: 扩展字段（与 zipfile 的 _decodeExtra 相同：只解析 ZIP64，其余跳过）

    private static func decodeExtra(
        _ extra: ArraySlice<UInt8>,
        uncompressed: inout UInt64,
        compressed: inout UInt64,
        offset: inout UInt64
    ) throws(ZipFormatError) {
        var rest = extra
        while rest.count >= 4 {
            let tag = rest.u16(at: 0)
            let length = Int(rest.u16(at: 2))
            guard length + 4 <= rest.count else { throw ZipFormatError(message: "扩展字段越界") }
            if tag == 0x0001 {
                var data = rest.dropFirst(4).prefix(length)
                func next() throws(ZipFormatError) -> UInt64 {
                    guard data.count >= 8 else { throw ZipFormatError(message: "ZIP64 扩展字段不完整") }
                    let value = data.u64(at: 0)
                    data = data.dropFirst(8)
                    return value
                }
                if uncompressed == 0xFFFF_FFFF { uncompressed = try next() }
                if compressed == 0xFFFF_FFFF { compressed = try next() }
                if offset == 0xFFFF_FFFF { offset = try next() }
            }
            rest = rest.dropFirst(4 + length)
        }
    }

    // MARK: CP437（与 Python 的 cp437 编解码器相同：0x00–0x7F 原样，0x80–0xFF 查表）

    static func decodeCP437(_ bytes: [UInt8]) -> String {
        var scalars = String.UnicodeScalarView()
        for byte in bytes {
            let value = byte < 0x80 ? UInt32(byte) : UInt32(cp437High[Int(byte) - 0x80])
            scalars.append(Unicode.Scalar(value)!)
        }
        return String(scalars)
    }

    private static let cp437High: [UInt16] = [
        0x00C7, 0x00FC, 0x00E9, 0x00E2, 0x00E4, 0x00E0, 0x00E5, 0x00E7, 0x00EA, 0x00EB, 0x00E8, 0x00EF, 0x00EE, 0x00EC, 0x00C4, 0x00C5,
        0x00C9, 0x00E6, 0x00C6, 0x00F4, 0x00F6, 0x00F2, 0x00FB, 0x00F9, 0x00FF, 0x00D6, 0x00DC, 0x00A2, 0x00A3, 0x00A5, 0x20A7, 0x0192,
        0x00E1, 0x00ED, 0x00F3, 0x00FA, 0x00F1, 0x00D1, 0x00AA, 0x00BA, 0x00BF, 0x2310, 0x00AC, 0x00BD, 0x00BC, 0x00A1, 0x00AB, 0x00BB,
        0x2591, 0x2592, 0x2593, 0x2502, 0x2524, 0x2561, 0x2562, 0x2556, 0x2555, 0x2563, 0x2551, 0x2557, 0x255D, 0x255C, 0x255B, 0x2510,
        0x2514, 0x2534, 0x252C, 0x251C, 0x2500, 0x253C, 0x255E, 0x255F, 0x255A, 0x2554, 0x2569, 0x2566, 0x2560, 0x2550, 0x256C, 0x2567,
        0x2568, 0x2564, 0x2565, 0x2559, 0x2558, 0x2552, 0x2553, 0x256B, 0x256A, 0x2518, 0x250C, 0x2588, 0x2584, 0x258C, 0x2590, 0x2580,
        0x03B1, 0x00DF, 0x0393, 0x03C0, 0x03A3, 0x03C3, 0x00B5, 0x03C4, 0x03A6, 0x0398, 0x03A9, 0x03B4, 0x221E, 0x03C6, 0x03B5, 0x2229,
        0x2261, 0x00B1, 0x2265, 0x2264, 0x2320, 0x2321, 0x00F7, 0x2248, 0x00B0, 0x2219, 0x00B7, 0x221A, 0x207F, 0x00B2, 0x25A0, 0x00A0,
    ]
}

// MARK: - 小工具

/// 按 Python `BytesIO.read(n)` 的语义顺序读取：不足时返回剩余部分。
private struct SliceReader {
    let bytes: ArraySlice<UInt8>
    var position: Int

    init(bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
        self.position = bytes.startIndex
    }

    mutating func read(_ count: Int) -> ArraySlice<UInt8> {
        let end = min(position + count, bytes.endIndex)
        defer { position = end }
        return bytes[position..<end]
    }
}

extension Collection where Element == UInt8, Index == Int {
    /// 小端整数（调用方保证范围在内）。偏移相对于 startIndex。
    func u16(at offset: Int) -> UInt16 {
        let base = startIndex + offset
        return UInt16(self[base]) | UInt16(self[base + 1]) << 8
    }

    func u32(at offset: Int) -> UInt32 {
        let base = startIndex + offset
        return UInt32(self[base]) | UInt32(self[base + 1]) << 8 | UInt32(self[base + 2]) << 16 | UInt32(self[base + 3]) << 24
    }

    func u64(at offset: Int) -> UInt64 {
        UInt64(u32(at: offset)) | UInt64(u32(at: offset + 4)) << 32
    }

    /// 大端 32 位整数。
    func be32(at offset: Int) -> UInt32 {
        let base = startIndex + offset
        return UInt32(self[base]) << 24 | UInt32(self[base + 1]) << 16 | UInt32(self[base + 2]) << 8 | UInt32(self[base + 3])
    }
}

extension Int {
    /// 饱和加减：ZIP64 字段可以很大，越界后只用于范围检查，不能让运算溢出崩溃。
    func addingSaturating(_ other: Int) -> Int {
        let (value, overflow) = addingReportingOverflow(other)
        return overflow ? (other > 0 ? .max : .min) : value
    }

    func subtractingSaturating(_ other: Int) -> Int {
        let (value, overflow) = subtractingReportingOverflow(other)
        return overflow ? (other > 0 ? .min : .max) : value
    }
}

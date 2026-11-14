import Foundation

/// 原始 DEFLATE（RFC 1951）流式解码器。
///
/// 用于 .mtheme 解包（边解边数实际字节，超限立即停止）与 PNG 完整性检查（只看解出的字节，不保留像素）。
/// 校验规则与 zlib 的 inflate 一致：非法块类型、stored 块长度不符、码表超额或不完整（只允许单个 1 位码）、
/// 缺少块结束码、长度 / 距离码越界、距离超出已输出的范围都算数据损坏；输入在最后一个块结束之前用完算截断。
/// 最后一个块之后的多余输入被忽略（与 zlib 相同）。
///
/// 没有用 ZIPFoundation 的 `Data.decompress`：它在压缩流被截断时可能反复向数据源要 0 字节而不结束，
/// 也不能区分“截断”和“损坏”。
enum Inflater {
    enum Failure: Error, Equatable, Sendable {
        /// 输入在最后一个块结束之前就用完了。
        case truncated
        /// 数据损坏；文案与 zlib 的错误信息一致，便于对照。
        case corrupt(String)
    }

    enum Outcome: Equatable, Sendable {
        /// 解到了最后一个块的结尾，输出已全部交给 sink。
        case finished
        /// sink 返回 false，要求停止。
        case stopped
    }

    /// 输出按块交给 sink：每块约 64 KB（与 themekit 每次最多解 64 KB 的检查粒度相同），最后一块可能更小。
    static let chunkSize = 64 * 1024
    static let windowSize = 32 * 1024

    /// 解码原始 DEFLATE 数据（不含 zlib / gzip 头尾）。
    /// - Parameters:
    ///   - flushBeforeCorruptError: 遇到损坏时，先把已解出但还没交出的数据交给 sink 再报错。
    ///     截断时总是先交出（与 zlib 在输入用完时返回已解出的数据一致）；损坏时 Python 的
    ///     `decompressobj().decompress()` 会丢掉出错那一次调用的输出，所以解包时传 false。
    ///   - sink: 接收输出；返回 false 立即停止。
    static func inflate(
        _ input: UnsafeRawBufferPointer,
        flushBeforeCorruptError: Bool = false,
        sink: (UnsafeRawBufferPointer) -> Bool
    ) throws(Failure) -> Outcome {
        // 缓冲区：最近 32 KB 历史 + 一块待交出的输出 + 一次匹配的最大长度
        let flushAt = windowSize + chunkSize
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: flushAt + 258 + 64)
        defer { out.deallocate() }
        var outPos = 0
        var delivered = 0
        var total = 0
        var reader = BitReader(input: input)

        /// 交出 [delivered, outPos)；compact 时只保留最后 32 KB 作为回溯窗口。
        func flush(compact: Bool) -> Bool {
            if outPos > delivered {
                guard sink(UnsafeRawBufferPointer(start: out + delivered, count: outPos - delivered)) else { return false }
            }
            if compact && outPos > windowSize {
                UnsafeMutableRawPointer(out).copyMemory(from: out + (outPos - windowSize), byteCount: windowSize)
                outPos = windowSize
            }
            delivered = outPos
            return true
        }

        func storedBlock() throws(Failure) -> Bool {
            reader.alignToByte()
            let length = try reader.bits(16)
            let complement = try reader.bits(16)
            guard length == (~complement & 0xFFFF) else { throw .corrupt("invalid stored block lengths") }
            reader.returnBufferedBytes()
            var remaining = length
            while remaining > 0 {
                if outPos >= flushAt {
                    guard flush(compact: true) else { return false }
                }
                let available = input.count - reader.position
                guard available > 0 else { throw .truncated }
                let count = min(remaining, flushAt - outPos, available)
                UnsafeMutableRawPointer(out + outPos).copyMemory(from: input.baseAddress! + reader.position, byteCount: count)
                outPos += count
                total += count
                reader.position += count
                remaining -= count
            }
            return true
        }

        func codesBlock(_ literals: HuffmanTable, _ distances: HuffmanTable) throws(Failure) -> Bool {
            while true {
                let symbol = try reader.decode(literals, invalid: "invalid literal/length code")
                if symbol < 256 {
                    out[outPos] = UInt8(truncatingIfNeeded: symbol)
                    outPos += 1
                    total += 1
                } else if symbol == 256 {
                    return true
                } else {
                    let lengthIndex = symbol - 257
                    guard lengthIndex < 29 else { throw .corrupt("invalid literal/length code") }
                    let length = Self.lengthBase[lengthIndex] + (try reader.bits(Self.lengthExtraBits[lengthIndex]))
                    let distanceSymbol = try reader.decode(distances, invalid: "invalid distance code")
                    guard distanceSymbol < 30 else { throw .corrupt("invalid distance code") }
                    let distance = Self.distanceBase[distanceSymbol] + (try reader.bits(Self.distanceExtraBits[distanceSymbol]))
                    guard distance <= total else { throw .corrupt("invalid distance too far back") }
                    // 重叠的匹配按块复制：源区间 [source, outPos) 以 distance 为周期，每复制一次长度翻倍
                    let source = outPos - distance
                    var remaining = length
                    while remaining > 0 {
                        let count = min(remaining, outPos - source)
                        UnsafeMutableRawPointer(out + outPos).copyMemory(from: out + source, byteCount: count)
                        outPos += count
                        remaining -= count
                    }
                    total += length
                }
                if outPos >= flushAt {
                    guard flush(compact: true) else { return false }
                }
            }
        }

        func dynamicTables() throws(Failure) -> (HuffmanTable, HuffmanTable) {
            let literalCount = try reader.bits(5) + 257
            let distanceCount = try reader.bits(5) + 1
            let codeCount = try reader.bits(4) + 4
            guard literalCount <= 286, distanceCount <= 30 else { throw .corrupt("too many length or distance symbols") }
            var codeLengths = [UInt8](repeating: 0, count: 19)
            for index in 0..<codeCount {
                codeLengths[Self.codeLengthOrder[index]] = UInt8(try reader.bits(3))
            }
            let codeTable = try HuffmanTable.make(codeLengths[...], kind: .codeLengths)
            let count = literalCount + distanceCount
            var lengths = [UInt8](repeating: 0, count: count)
            var index = 0
            while index < count {
                let symbol = try reader.decode(codeTable, invalid: "invalid code lengths set")
                if symbol < 16 {
                    lengths[index] = UInt8(symbol)
                    index += 1
                    continue
                }
                var value: UInt8 = 0
                let repeatCount: Int
                switch symbol {
                case 16:
                    repeatCount = 3 + (try reader.bits(2))
                    guard index > 0 else { throw .corrupt("invalid bit length repeat") }
                    value = lengths[index - 1]
                case 17:
                    repeatCount = 3 + (try reader.bits(3))
                default:
                    repeatCount = 11 + (try reader.bits(7))
                }
                guard index + repeatCount <= count else { throw .corrupt("invalid bit length repeat") }
                for _ in 0..<repeatCount {
                    lengths[index] = value
                    index += 1
                }
            }
            guard lengths[256] != 0 else { throw .corrupt("invalid code -- missing end-of-block") }
            let literals = try HuffmanTable.make(lengths[0..<literalCount], kind: .literalLengths)
            let distances = try HuffmanTable.make(lengths[literalCount...], kind: .distances)
            return (literals, distances)
        }

        do throws(Failure) {
            var isLast = false
            repeat {
                isLast = try reader.bits(1) == 1
                let keepGoing: Bool
                switch try reader.bits(2) {
                case 0: keepGoing = try storedBlock()
                case 1: keepGoing = try codesBlock(Self.fixedLiterals, Self.fixedDistances)
                case 2:
                    let tables = try dynamicTables()
                    keepGoing = try codesBlock(tables.0, tables.1)
                default: throw .corrupt("invalid block type")
                }
                guard keepGoing else { return .stopped }
            } while !isLast
        } catch {
            if error == .truncated || flushBeforeCorruptError {
                guard flush(compact: false) else { return .stopped }
            }
            throw error
        }
        return flush(compact: false) ? .finished : .stopped
    }

    // MARK: - 常量表（RFC 1951 3.2.5）

    static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    static let lengthExtraBits = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    static let distanceBase = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097,
        6145, 8193, 12289, 16385, 24577,
    ]
    static let distanceExtraBits = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    /// 固定码表（含 zlib 同样保留、解到即报错的 286/287 与距离 30/31）。
    static let fixedLiterals: HuffmanTable = {
        var lengths = [UInt8](repeating: 8, count: 288)
        for symbol in 144..<256 { lengths[symbol] = 9 }
        for symbol in 256..<280 { lengths[symbol] = 7 }
        return HuffmanTable.build(lengths[...], maxBits: 9)
    }()

    static let fixedDistances = HuffmanTable.build([UInt8](repeating: 5, count: 32)[...], maxBits: 5)
}

// MARK: - 码表

/// 规范 Huffman 码的查表结构：下标是按 LSB 先读入的 maxBits 位，值为 `symbol << 4 | 码长`（0 表示没有对应的码）。
struct HuffmanTable: Sendable {
    enum Kind {
        case codeLengths, literalLengths, distances

        var invalidSetMessage: String {
            switch self {
            case .codeLengths: "invalid code lengths set"
            case .literalLengths: "invalid literal/lengths set"
            case .distances: "invalid distances set"
            }
        }
    }

    var entries: [UInt16]
    /// 0 表示没有任何码（例如只有字面量、不含距离码的块，zlib 允许，解到距离时才报错）。
    var maxBits: Int

    /// 按 zlib inflate_table 的规则检查码长后建表：超额一律报错；不完整只允许“只有一个 1 位码”。
    static func make(_ lengths: ArraySlice<UInt8>, kind: Kind) throws(Inflater.Failure) -> HuffmanTable {
        var count = [Int](repeating: 0, count: 16)
        for length in lengths {
            count[Int(length)] += 1
        }
        var maxBits = 15
        while maxBits > 0 && count[maxBits] == 0 {
            maxBits -= 1
        }
        if maxBits == 0 {
            // 码长码全为 0：zlib 会把每个码长都读成 0，随后因缺少块结束码失败；这里直接报损坏。
            guard kind != .codeLengths else { throw .corrupt(kind.invalidSetMessage) }
            return HuffmanTable(entries: [], maxBits: 0)
        }
        var left = 1
        for length in 1...15 {
            left <<= 1
            left -= count[length]
            guard left >= 0 else { throw .corrupt(kind.invalidSetMessage) }
        }
        if left > 0 && (kind == .codeLengths || maxBits != 1) {
            throw .corrupt(kind.invalidSetMessage)
        }
        return build(lengths, maxBits: maxBits)
    }

    /// 不做检查直接建表（固定码表用）。
    static func build(_ lengths: ArraySlice<UInt8>, maxBits: Int) -> HuffmanTable {
        var count = [Int](repeating: 0, count: 16)
        for length in lengths where length != 0 {
            count[Int(length)] += 1
        }
        var nextCode = [Int](repeating: 0, count: 16)
        var code = 0
        for length in 1...15 {
            code = (code + count[length - 1]) << 1
            nextCode[length] = code
        }
        var entries = [UInt16](repeating: 0, count: 1 << maxBits)
        for (offset, length) in lengths.enumerated() where length != 0 {
            let bits = Int(length)
            let assigned = nextCode[bits]
            nextCode[bits] += 1
            var reversed = 0
            var value = assigned
            for _ in 0..<bits {
                reversed = (reversed << 1) | (value & 1)
                value >>= 1
            }
            let entry = UInt16(truncatingIfNeeded: offset << 4 | bits)
            var index = reversed
            while index < entries.count {
                entries[index] = entry
                index += 1 << bits
            }
        }
        return HuffmanTable(entries: entries, maxBits: maxBits)
    }
}

// MARK: - 位读取

struct BitReader {
    let input: UnsafeRawBufferPointer
    var position = 0
    private var buffer: UInt64 = 0
    private var bitCount = 0

    init(input: UnsafeRawBufferPointer) {
        self.input = input
    }

    private mutating func refill() {
        while bitCount <= 56 && position < input.count {
            buffer |= UInt64(input[position]) << UInt64(bitCount)
            position += 1
            bitCount += 8
        }
    }

    mutating func bits(_ count: Int) throws(Inflater.Failure) -> Int {
        guard count > 0 else { return 0 }
        if bitCount < count {
            refill()
            guard bitCount >= count else { throw .truncated }
        }
        let value = Int(buffer & ((1 << UInt64(count)) - 1))
        buffer >>= UInt64(count)
        bitCount -= count
        return value
    }

    mutating func alignToByte() {
        let extra = bitCount % 8
        buffer >>= UInt64(extra)
        bitCount -= extra
    }

    /// stored 块：把已经预读进缓冲的整字节退回输入，之后按字节直接拷贝。
    mutating func returnBufferedBytes() {
        position -= bitCount / 8
        buffer = 0
        bitCount = 0
    }

    mutating func decode(_ table: HuffmanTable, invalid message: String) throws(Inflater.Failure) -> Int {
        if bitCount < table.maxBits || table.maxBits == 0 {
            refill()
        }
        guard table.maxBits > 0 else {
            guard bitCount > 0 else { throw .truncated }
            throw .corrupt(message)
        }
        // 输入不足 maxBits 位时高位按 0 补齐查表：只要实际码长不超过手头的位数，结果就是对的
        let entry = table.entries[Int(buffer & ((1 << UInt64(table.maxBits)) - 1))]
        let length = Int(entry & 15)
        guard length > 0 else { throw .corrupt(message) }
        guard length <= bitCount else { throw .truncated }
        buffer >>= UInt64(length)
        bitCount -= length
        return Int(entry >> 4)
    }
}

import Foundation
import Testing
import ZIPFoundation
@testable import MusicMateCore

/// 原始 DEFLATE 解码器：与 zlib 的解码结果和错误判定一致。
struct InflaterTests {
    static func inflate(
        _ bytes: [UInt8],
        flushBeforeCorruptError: Bool = false,
        stopAfter limit: Int = .max
    ) -> (output: [UInt8], result: Result<Inflater.Outcome, Inflater.Failure>) {
        var output: [UInt8] = []
        let result = bytes.withUnsafeBytes { raw in
            Result { () throws(Inflater.Failure) -> Inflater.Outcome in
                try Inflater.inflate(raw, flushBeforeCorruptError: flushBeforeCorruptError) { chunk in
                    output += chunk
                    return output.count <= limit
                }
            }
        }
        return (output, result)
    }

    /// Apple 的 DEFLATE 编码器（经 ZIPFoundation）。不要传空数据。
    static func appleDeflate(_ bytes: [UInt8]) throws -> [UInt8] {
        let data = Data(bytes)
        var compressed = Data()
        _ = try Data.compress(size: Int64(data.count), bufferSize: 32 * 1024, provider: { position, size in
            data.subdata(in: Int(position)..<(Int(position) + size))
        }, consumer: { compressed.append($0) })
        return [UInt8](compressed)
    }

    /// 可复现的伪随机字节（SplitMix64）。
    static func noise(count: Int, seed: UInt64) -> [UInt8] {
        var state = seed
        var bytes: [UInt8] = []
        bytes.reserveCapacity(count)
        while bytes.count < count {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= z >> 31
            withUnsafeBytes(of: z) { bytes += $0.prefix(count - bytes.count) }
        }
        return bytes
    }

    static func text(count: Int) -> [UInt8] {
        let words = ["theme", "vinyl", "noir", "accent", "surface", "texture", "music", "player", "mate", "背景"]
        var bytes: [UInt8] = []
        var index = 0
        while bytes.count < count {
            bytes += Array((words[(index * 7 + index / 3) % words.count] + " ").utf8)
            index += 1
        }
        return Array(bytes.prefix(count))
    }

    // MARK: 正确解码

    @Test func decodesPythonFixedHuffmanBlock() {
        let fixed: [UInt8] = [
            0xCB, 0x48, 0xCD, 0xC9, 0xC9, 0x57, 0xC8, 0x40, 0x27, 0x75, 0x14, 0x4A, 0x32, 0x52, 0x73, 0x53,
            0x15, 0x0A, 0x12, 0x93, 0xB3, 0x13, 0xD3, 0x53, 0x15, 0x01,
        ]
        let decoded = Self.inflate(fixed)
        #expect(decoded.output == Array("hello hello hello hello, theme package!".utf8))
        #expect(decoded.result == .success(.finished))
    }

    @Test func decodesStoredBlockAndIgnoresTrailingBytes() {
        let stored: [UInt8] = [0x01, 0x11, 0x00, 0xEE, 0xFF] + Array("stored block data".utf8)
        let decoded = Self.inflate(stored + [0xFF, 0x00, 0x12])
        #expect(decoded.output == Array("stored block data".utf8))
        #expect(decoded.result == .success(.finished))
    }

    @Test(arguments: [1, 100, 70_000, 300_000])
    func roundTripsAppleEncoderOutput(size: Int) throws {
        for original in [Self.text(count: size), Self.noise(count: size, seed: UInt64(size)), Self.text(count: size / 2) + Self.noise(count: size - size / 2, seed: 7)] {
            let decoded = Self.inflate(try Self.appleDeflate(original))
            #expect(decoded.result == .success(.finished))
            #expect(decoded.output == original)
        }
    }

    /// 回溯距离接近 32 KB、跨越输出缓冲区整理边界的匹配。
    @Test func longDistanceMatchesAcrossChunks() throws {
        let block = Self.noise(count: 20_000, seed: 42)
        let original = Array([[UInt8]](repeating: block, count: 12).joined())
        let compressed = try Self.appleDeflate(original)
        #expect(compressed.count < original.count / 4)
        let decoded = Self.inflate(compressed)
        #expect(decoded.result == .success(.finished))
        #expect(decoded.output == original)
    }

    @Test func sinkCanStopEarly() throws {
        let original = Self.text(count: 500_000)
        let decoded = Self.inflate(try Self.appleDeflate(original), stopAfter: 100_000)
        #expect(decoded.result == .success(.stopped))
        #expect(decoded.output.count > 100_000)
        #expect(decoded.output.count < 300_000)
        #expect(decoded.output == Array(original.prefix(decoded.output.count)))
    }

    // MARK: 截断与损坏（文案同 zlib）

    @Test func truncatedStreamDeliversPartialOutput() throws {
        let original = Self.text(count: 200_000)
        let compressed = try Self.appleDeflate(original)
        let decoded = Self.inflate(Array(compressed.prefix(compressed.count / 2)))
        #expect(decoded.result == .failure(.truncated))
        #expect(!decoded.output.isEmpty)
        #expect(decoded.output == Array(original.prefix(decoded.output.count)))

        #expect(Self.inflate([]).result == .failure(.truncated))
        let storedShort: [UInt8] = [0x01, 0x05, 0x00, 0xFA, 0xFF, 0x41, 0x42]
        let partial = Self.inflate(storedShort)
        #expect(partial.result == .failure(.truncated))
        #expect(partial.output == Array("AB".utf8))
    }

    @Test(arguments: [
        ([0x07], "invalid block type"),
        ([0x01, 0x05, 0x00, 0x00, 0x00], "invalid stored block lengths"),
        ([0x03, 0x02, 0x00], "invalid distance too far back"),
        ([0x73, 0x1C, 0x03, 0x00], "invalid literal/length code"),
        ([0x73, 0x04, 0x3E, 0x00], "invalid distance code"),
    ] as [([UInt8], String)])
    func corruptStreamsMatchZlib(_ bytes: [UInt8], _ message: String) {
        #expect(Self.inflate(bytes).result == .failure(.corrupt(message)))
    }

    /// 损坏时默认丢弃还没交出的输出（与 Python 丢掉出错那次调用的输出一致）；PNG 检查需要先交出。
    @Test func corruptionFlushIsOptional() {
        let bytes: [UInt8] = [0x00, 0x03, 0x00, 0xFC, 0xFF, 0x41, 0x42, 0x43, 0x07]
        let dropped = Self.inflate(bytes)
        #expect(dropped.result == .failure(.corrupt("invalid block type")))
        #expect(dropped.output.isEmpty)
        let flushed = Self.inflate(bytes, flushBeforeCorruptError: true)
        #expect(flushed.result == .failure(.corrupt("invalid block type")))
        #expect(flushed.output == Array("ABC".utf8))
    }

    @Test func rejectsOversubscribedAndIncompleteCodes() {
        // 动态块：HLIT=257, HDIST=1, HCLEN=4；码长码 16/17/18/0 都是 1 位 → 超额
        // 位序列（LSB 先）：BFINAL=1, BTYPE=2, HLIT=0, HDIST=0, HCLEN=0, 4×3 位码长 = 1
        var bits: [Int] = [1, 0, 1]
        bits += [0, 0, 0, 0, 0] + [0, 0, 0, 0, 0] + [0, 0, 0, 0]
        for _ in 0..<4 {
            bits += [1, 0, 0]
        }
        var bytes = [UInt8](repeating: 0, count: (bits.count + 7) / 8)
        for (index, bit) in bits.enumerated() where bit == 1 {
            bytes[index / 8] |= 1 << UInt8(index % 8)
        }
        #expect(Self.inflate(bytes).result == .failure(.corrupt("invalid code lengths set")))
    }
}

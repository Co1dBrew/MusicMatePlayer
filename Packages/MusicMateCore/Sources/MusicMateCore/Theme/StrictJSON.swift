import Foundation

// manifest.json 专用的严格 JSON 解析器（内部使用）。
//
// 与 tools/themekit.py 的 parse_manifest_bytes（json.loads + object_pairs_hook + parse_constant）逐条对齐：
// - 只接受 RFC 8259 语法：不允许注释、结尾逗号、单引号、NaN / Infinity、前导零；空白只认空格、\t、\n、\r；
// - 字符串里不允许未转义的控制字符（< 0x20）；不成对的 \uD800–\uDFFF 转义视为非法；
// - 同一个对象里键名重复视为非法。键名按 Unicode 标量逐个比较，和 Python 一样不做规范化等价
//   （Swift 的 String == 会把 U+212A 与 "K" 视为相等，所以这里一律按 UTF-8 字节比较）；
// - 对象保留键的原始顺序；数字区分整数（无小数部分和指数部分，Python 里是 int）与浮点数。
// 解析与遍历都不用递归：所有节点平铺在一个数组里，深层嵌套不会撑爆调用栈，释放时也不会递归。

/// JSON 数字。
struct JSONNumber: Sendable, Hashable {
    /// 字面量没有小数部分和指数部分（Python 里解析为 int）。
    let isInteger: Bool
    /// 数值。超出 Double 范围的字面量为 ±inf（整数字面量也是）。
    let value: Double

    /// themekit `_is_number`：整数，或有限的浮点数（bool 不算数字，这里本来就不是 JSONNumber）。
    /// 超出 Double 范围的整数在 Python 里 `math.isfinite` 会抛 OverflowError（工具直接崩溃）；
    /// 这里按有限数处理，交给范围检查钳制。
    var isFiniteNumber: Bool { isInteger || value.isFinite }
}

/// 解析结果：所有节点平铺存放，容器里存子节点下标。
final class JSONDocument: Sendable {
    enum Node: Sendable {
        case object([Member])
        case array([Int])
        case string(String)
        case number(JSONNumber)
        case bool(Bool)
        case null
    }

    struct Member: Sendable {
        let key: String
        let value: Int
    }

    let nodes: [Node]
    let rootIndex: Int

    init(nodes: [Node], rootIndex: Int) {
        self.nodes = nodes
        self.rootIndex = rootIndex
    }

    var root: JSONValue { JSONValue(document: self, index: rootIndex) }
}

/// 文档里某个值的只读视图。
struct JSONValue {
    let document: JSONDocument
    let index: Int

    var node: JSONDocument.Node { document.nodes[index] }

    var object: JSONObject? {
        if case .object(let members) = node { return JSONObject(document: document, members: members) }
        return nil
    }

    var array: [JSONValue]? {
        if case .array(let items) = node { return items.map { JSONValue(document: document, index: $0) } }
        return nil
    }

    var string: String? {
        if case .string(let text) = node { return text }
        return nil
    }

    var number: JSONNumber? {
        if case .number(let number) = node { return number }
        return nil
    }

    var bool: Bool? {
        if case .bool(let flag) = node { return flag }
        return nil
    }

    /// 提示文案里的值展示（不参与任何判断），与 themekit `_show` 一致：
    /// `json.dumps(value, ensure_ascii=False)`，超过 60 个字符时取前 59 个加 “…”。
    var preview: String { PythonJSONText.show { $0.append(value: self) } }
}

extension JSONNumber {
    /// Python 里的写法：int → `str(int)`，float → `repr(float)`。
    /// 超出 Int64 的整数与极大、极小的浮点数只是近似（只影响提示文案）。
    var pythonText: String {
        if !value.isFinite {
            if value.isNaN { return "NaN" }
            return value < 0 ? "-Infinity" : "Infinity"
        }
        if isInteger {
            if abs(value) < 9.0e18 { return String(Int64(value)) }
            return String(format: "%.0f", value)
        }
        return "\(value)"
    }
}

/// 按 Python `json.dumps(ensure_ascii=False)` 的格式逐个标量输出，超过上限就停（只用于提示文案）。
struct PythonJSONText {
    /// themekit `_show` 的默认上限。
    static let showLimit = 60

    private(set) var scalars: [Unicode.Scalar] = []
    let stopAfter: Int

    var isFull: Bool { scalars.count > stopAfter }

    /// `_show`：不超过 60 个字符原样返回，否则取前 59 个加 “…”。
    static func show(_ build: (inout PythonJSONText) -> Void) -> String {
        var text = PythonJSONText(stopAfter: showLimit)
        build(&text)
        var view = String.UnicodeScalarView()
        if text.scalars.count <= showLimit {
            view.append(contentsOf: text.scalars)
        } else {
            view.append(contentsOf: text.scalars.prefix(showLimit - 1))
            view.append("…")
        }
        return String(view)
    }

    mutating func append(_ text: String) {
        for scalar in text.unicodeScalars {
            if isFull { return }
            scalars.append(scalar)
        }
    }

    /// JSON 字符串字面量（转义规则同 json.dumps：只转义引号、反斜杠与 < 0x20 的控制字符）。
    mutating func appendQuoted(_ text: String) {
        append("\"")
        for scalar in text.unicodeScalars {
            if isFull { return }
            switch scalar {
            case "\"": append("\\\"")
            case "\\": append("\\\\")
            case "\n": append("\\n")
            case "\r": append("\\r")
            case "\t": append("\\t")
            case "\u{08}": append("\\b")
            case "\u{0C}": append("\\f")
            default:
                if scalar.value < 0x20 {
                    append(String(format: "\\u%04x", scalar.value))
                } else {
                    scalars.append(scalar)
                }
            }
        }
        append("\"")
    }

    /// 递归深度有上限：每进一层至少先输出一个字符，输出满了就不再深入。
    mutating func append(value: JSONValue) {
        if isFull { return }
        switch value.node {
        case .null:
            append("null")
        case .bool(let flag):
            append(flag ? "true" : "false")
        case .number(let number):
            append(number.pythonText)
        case .string(let text):
            appendQuoted(text)
        case .array(let items):
            append("[")
            for (offset, item) in items.enumerated() {
                if isFull { return }
                if offset > 0 { append(", ") }
                append(value: JSONValue(document: value.document, index: item))
            }
            append("]")
        case .object(let members):
            append("{")
            for (offset, member) in members.enumerated() {
                if isFull { return }
                if offset > 0 { append(", ") }
                appendQuoted(member.key)
                append(": ")
                append(value: JSONValue(document: value.document, index: member.value))
            }
            append("}")
        }
    }
}

/// JSON 对象视图：键按原始顺序，查找按 UTF-8 字节精确比较。
struct JSONObject {
    let document: JSONDocument
    let members: [JSONDocument.Member]

    subscript(key: String) -> JSONValue? {
        for member in members where member.key.utf8.elementsEqual(key.utf8) {
            return JSONValue(document: document, index: member.value)
        }
        return nil
    }

    var entries: [(key: String, value: JSONValue)] {
        members.map { ($0.key, JSONValue(document: document, index: $0.value)) }
    }

    var keys: [String] { members.map(\.key) }
}

/// 解析失败（全部对应 manifestInvalid）。
struct JSONSyntaxError: Error {
    let message: String
}

/// 键名、枚举值按 Unicode 标量精确比较（不做规范化等价）。
extension String {
    func isExactly(_ other: String) -> Bool {
        utf8.elementsEqual(other.utf8)
    }
}

struct StrictJSONParser {
    /// 容器最大嵌套层数（顶层对象算第 1 层）。
    /// Python 的上限来自递归深度限制，随版本与调用栈变化；989 是 macOS 自带 Python 3.9 下
    /// tools/validate_theme.py 的实测值（990 层起报 manifestInvalid）。
    static let maxNestingDepth = 989

    private let bytes: [UInt8]
    private var position = 0
    private var nodes: [JSONDocument.Node] = []

    private struct Frame {
        let isObject: Bool
        var members: [JSONDocument.Member] = []
        var elements: [Int] = []
        var keys: Set<[UInt8]> = []
        var pendingKey = ""
    }

    /// 解析已经确认是合法 UTF-8 的字节。
    static func parse(_ bytes: [UInt8]) throws(JSONSyntaxError) -> JSONDocument {
        var parser = StrictJSONParser(bytes: bytes)
        let root = try parser.parseDocument()
        return JSONDocument(nodes: parser.nodes, rootIndex: root)
    }

    private init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    private mutating func parseDocument() throws(JSONSyntaxError) -> Int {
        var stack: [Frame] = []
        skipWhitespace()
        valueLoop: while true {
            // 这里需要一个值。
            var completed: Int
            guard let byte = peek() else { throw failure("缺少值") }
            switch byte {
            case UInt8(ascii: "{"):
                try checkDepth(stack.count + 1)
                position += 1
                skipWhitespace()
                if peek() == UInt8(ascii: "}") {
                    position += 1
                    completed = append(.object([]))
                } else {
                    var frame = Frame(isObject: true)
                    let key = try parseMemberKey()
                    frame.keys.insert(Array(key.utf8))
                    frame.pendingKey = key
                    stack.append(frame)
                    continue valueLoop
                }
            case UInt8(ascii: "["):
                try checkDepth(stack.count + 1)
                position += 1
                skipWhitespace()
                if peek() == UInt8(ascii: "]") {
                    position += 1
                    completed = append(.array([]))
                } else {
                    stack.append(Frame(isObject: false))
                    continue valueLoop
                }
            case UInt8(ascii: "\""):
                completed = append(.string(try parseString()))
            case UInt8(ascii: "t"):
                try expectLiteral("true")
                completed = append(.bool(true))
            case UInt8(ascii: "f"):
                try expectLiteral("false")
                completed = append(.bool(false))
            case UInt8(ascii: "n"):
                try expectLiteral("null")
                completed = append(.null)
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"):
                completed = append(.number(try parseNumber()))
            default:
                throw failure("这里应当是一个值（NaN、Infinity、注释、单引号字符串都不是合法 JSON）")
            }

            // 把刚完成的值挂到外层容器上；容器结束时继续向外传递。
            attachLoop: while true {
                skipWhitespace()
                guard !stack.isEmpty else {
                    guard position == bytes.count else { throw failure("JSON 值后面还有多余内容") }
                    return completed
                }
                let top = stack.count - 1
                if stack[top].isObject {
                    stack[top].members.append(JSONDocument.Member(key: stack[top].pendingKey, value: completed))
                    if peek() == UInt8(ascii: ",") {
                        position += 1
                        skipWhitespace()
                        let key = try parseMemberKey()
                        guard stack[top].keys.insert(Array(key.utf8)).inserted else {
                            throw JSONSyntaxError(message: "键 “\(key)” 在同一个对象里出现了不止一次")
                        }
                        stack[top].pendingKey = key
                        break attachLoop
                    } else if peek() == UInt8(ascii: "}") {
                        position += 1
                        let frame = stack.removeLast()
                        completed = append(.object(frame.members))
                    } else {
                        throw failure("对象成员之间缺少逗号，或缺少结尾的 }")
                    }
                } else {
                    stack[top].elements.append(completed)
                    if peek() == UInt8(ascii: ",") {
                        position += 1
                        skipWhitespace()
                        break attachLoop
                    } else if peek() == UInt8(ascii: "]") {
                        position += 1
                        let frame = stack.removeLast()
                        completed = append(.array(frame.elements))
                    } else {
                        throw failure("数组元素之间缺少逗号，或缺少结尾的 ]")
                    }
                }
            }
        }
    }

    private mutating func append(_ node: JSONDocument.Node) -> Int {
        nodes.append(node)
        return nodes.count - 1
    }

    private func peek() -> UInt8? {
        position < bytes.count ? bytes[position] : nil
    }

    private mutating func skipWhitespace() {
        while position < bytes.count {
            switch bytes[position] {
            case 0x20, 0x09, 0x0A, 0x0D: position += 1
            default: return
            }
        }
    }

    private func checkDepth(_ depth: Int) throws(JSONSyntaxError) {
        if depth > Self.maxNestingDepth {
            throw failure("嵌套超过 \(Self.maxNestingDepth) 层")
        }
    }

    /// 读取 `"键名"` 与其后的冒号，停在值的第一个字符上。
    private mutating func parseMemberKey() throws(JSONSyntaxError) -> String {
        guard peek() == UInt8(ascii: "\"") else { throw failure("这里应当是用双引号括起来的键名（不允许结尾逗号）") }
        let key = try parseString()
        skipWhitespace()
        guard peek() == UInt8(ascii: ":") else { throw failure("键名后面缺少冒号") }
        position += 1
        skipWhitespace()
        return key
    }

    private mutating func expectLiteral(_ literal: StaticString) throws(JSONSyntaxError) {
        let count = literal.utf8CodeUnitCount
        let matches = literal.withUTF8Buffer { expected -> Bool in
            guard position + count <= bytes.count else { return false }
            for offset in 0..<count where bytes[position + offset] != expected[offset] {
                return false
            }
            return true
        }
        guard matches else { throw failure("无法识别的字面量") }
        position += count
    }

    private mutating func parseString() throws(JSONSyntaxError) -> String {
        position += 1  // 开头的引号
        var out: [UInt8] = []
        while true {
            guard let byte = peek() else { throw failure("字符串缺少结尾的引号") }
            switch byte {
            case UInt8(ascii: "\""):
                position += 1
                // 输入已校验为合法 UTF-8，且只在 ASCII 字节处切分，转义产生的也都是合法标量
                return String(decoding: out, as: UTF8.self)
            case UInt8(ascii: "\\"):
                position += 1
                guard let escape = peek() else { throw failure("字符串缺少结尾的引号") }
                position += 1
                switch escape {
                case UInt8(ascii: "\""): out.append(0x22)
                case UInt8(ascii: "\\"): out.append(0x5C)
                case UInt8(ascii: "/"): out.append(0x2F)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "u"):
                    var value = try parseHex4()
                    if (0xD800...0xDBFF).contains(value) {
                        guard position + 1 < bytes.count,
                              bytes[position] == UInt8(ascii: "\\"),
                              bytes[position + 1] == UInt8(ascii: "u")
                        else { throw loneSurrogate() }
                        position += 2
                        let low = try parseHex4()
                        guard (0xDC00...0xDFFF).contains(low) else { throw loneSurrogate() }
                        value = 0x10000 + ((value - 0xD800) << 10) + (low - 0xDC00)
                    } else if (0xDC00...0xDFFF).contains(value) {
                        throw loneSurrogate()
                    }
                    Self.appendUTF8(value, to: &out)
                default:
                    throw failure("无效的转义序列")
                }
            case 0x00..<0x20:
                throw failure("字符串里有未转义的控制字符")
            default:
                out.append(byte)
                position += 1
            }
        }
    }

    private mutating func parseHex4() throws(JSONSyntaxError) -> UInt32 {
        guard position + 4 <= bytes.count else { throw failure("无效的 \\uXXXX 转义") }
        var value: UInt32 = 0
        for _ in 0..<4 {
            let byte = bytes[position]
            let digit: UInt32
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = UInt32(byte - UInt8(ascii: "0"))
            case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = UInt32(byte - UInt8(ascii: "a") + 10)
            case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = UInt32(byte - UInt8(ascii: "A") + 10)
            default: throw failure("无效的 \\uXXXX 转义")
            }
            value = value << 4 | digit
            position += 1
        }
        return value
    }

    private func loneSurrogate() -> JSONSyntaxError {
        failure("含有不成对的 UTF-16 代理项转义（\\uD800–\\uDFFF），不是合法的 Unicode 文本")
    }

    private static func appendUTF8(_ value: UInt32, to out: inout [UInt8]) {
        switch value {
        case 0..<0x80:
            out.append(UInt8(value))
        case 0x80..<0x800:
            out.append(UInt8(0xC0 | (value >> 6)))
            out.append(UInt8(0x80 | (value & 0x3F)))
        case 0x800..<0x10000:
            out.append(UInt8(0xE0 | (value >> 12)))
            out.append(UInt8(0x80 | ((value >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (value & 0x3F)))
        default:
            out.append(UInt8(0xF0 | (value >> 18)))
            out.append(UInt8(0x80 | ((value >> 12) & 0x3F)))
            out.append(UInt8(0x80 | ((value >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (value & 0x3F)))
        }
    }

    /// 数字语法与 CPython `_json` 的 `_match_number_unicode` 一致：
    /// `-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][-+]?[0-9]+)?`；不完整的小数或指数部分不吃进来，后面自然报语法错误。
    private mutating func parseNumber() throws(JSONSyntaxError) -> JSONNumber {
        let start = position
        if bytes[position] == UInt8(ascii: "-") {
            position += 1
        }
        guard let first = peek() else { throw failure("这里应当是一个值") }
        if first == UInt8(ascii: "0") {
            position += 1
        } else if Self.isDigit(first) {
            position += 1
            while let byte = peek(), Self.isDigit(byte) { position += 1 }
        } else {
            throw failure("这里应当是一个值（NaN、Infinity 不是合法 JSON）")
        }
        var isInteger = true
        if peek() == UInt8(ascii: "."), position + 1 < bytes.count, Self.isDigit(bytes[position + 1]) {
            isInteger = false
            position += 2
            while let byte = peek(), Self.isDigit(byte) { position += 1 }
        }
        if let byte = peek(), byte == UInt8(ascii: "e") || byte == UInt8(ascii: "E") {
            let exponentStart = position
            position += 1
            if let sign = peek(), sign == UInt8(ascii: "+") || sign == UInt8(ascii: "-") {
                position += 1
            }
            let digitsStart = position
            while let digit = peek(), Self.isDigit(digit) { position += 1 }
            if position > digitsStart {
                isInteger = false
            } else {
                position = exponentStart
            }
        }
        let lexeme = String(decoding: bytes[start..<position], as: UTF8.self)
        guard let value = Double(lexeme) else { throw failure("无法识别的数字") }
        return JSONNumber(isInteger: isInteger, value: value)
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }

    /// 带行列号的错误（列按 Unicode 标量计，与 Python 的 colno 一致）。
    private func failure(_ message: String) -> JSONSyntaxError {
        let end = min(position, bytes.count)
        var line = 1
        var column = 1
        for byte in bytes[0..<end] {
            if byte == 0x0A {
                line += 1
                column = 1
            } else if byte & 0xC0 != 0x80 {
                column += 1
            }
        }
        return JSONSyntaxError(message: "第 \(line) 行第 \(column) 列：\(message)")
    }
}

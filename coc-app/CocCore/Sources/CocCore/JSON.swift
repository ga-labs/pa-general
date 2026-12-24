import Foundation

public typealias JSONObject = OrderedMap<JSONValue>

/// A JSON number, kept as it was written. QBench's 5.0 shows as "5.0" and 5 as "5", and Send compares
/// those texts; Foundation's decoders don't tell the two apart.
public struct JSONNumber: Equatable, Sendable {
    public let literal: String

    init(literal: String) { self.literal = literal }
    public init(_ value: Int) { literal = String(value) }

    public var int: Int? { Int(literal) }
    public var double: Double { Double(literal) ?? .nan }
    /// Written without a decimal point or exponent.
    public var isWhole: Bool { !literal.contains { ".eE".contains($0) } }
}

/// Any JSON value. Reading and writing one loses nothing: key order, null and number spelling are kept.
public enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(JSONNumber)
    case string(String)
    case array([JSONValue])
    case object(JSONObject)

    public static func int(_ value: Int) -> JSONValue { .number(JSONNumber(value)) }

    public var string: String? { if case .string(let value) = self { value } else { nil } }
    public var array: [JSONValue]? { if case .array(let value) = self { value } else { nil } }
    public var object: JSONObject? { if case .object(let value) = self { value } else { nil } }

    /// The value under a key, or nil when this isn't an object or doesn't have the key.
    public subscript(key: String) -> JSONValue? { object?[key] }

    var typeName: String {
        switch self {
        case .null: "null"
        case .bool: "true/false"
        case .number: "a number"
        case .string: "text"
        case .array: "a list"
        case .object: "an object"
        }
    }
}

public struct JSONError: Error, Equatable, CustomStringConvertible {
    public let message: String
    /// Byte position in the input.
    public let offset: Int
    public var description: String { "not valid JSON at byte \(offset): \(message)" }
}

// MARK: - Reading

extension JSONValue {
    public init(data: Data) throws {
        var parser = Parser(bytes: [UInt8](data))
        self = try parser.parseDocument()
    }

    public init(text: String) throws { try self.init(data: Data(text.utf8)) }
}

private struct Parser {
    static let maxDepth = 200

    let bytes: [UInt8]
    var at = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    func fail(_ message: String) -> JSONError { JSONError(message: message, offset: at) }

    var next: UInt8? { at < bytes.count ? bytes[at] : nil }

    mutating func skipSpace() {
        while let byte = next, byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 { at += 1 }
    }

    /// Steps over `character` if it is next.
    mutating func take(_ character: Unicode.Scalar) -> Bool {
        guard next == UInt8(ascii: character) else { return false }
        at += 1
        return true
    }

    mutating func parseDocument() throws -> JSONValue {
        let value = try parseValue(depth: 0)
        skipSpace()
        guard next == nil else { throw fail("something follows the value") }
        return value
    }

    mutating func parseValue(depth: Int) throws -> JSONValue {
        guard depth < Self.maxDepth else { throw fail("nested too deeply") }
        skipSpace()
        guard let byte = next else { throw fail("the file ends too early") }
        switch byte {
        case UInt8(ascii: "{"): return try parseObject(depth: depth)
        case UInt8(ascii: "["): return try parseArray(depth: depth)
        case UInt8(ascii: "\""): return .string(try parseString())
        case UInt8(ascii: "t"): return try parseWord("true", .bool(true))
        case UInt8(ascii: "f"): return try parseWord("false", .bool(false))
        case UInt8(ascii: "n"): return try parseWord("null", .null)
        default: return .number(try parseNumber())
        }
    }

    mutating func parseWord(_ word: String, _ value: JSONValue) throws -> JSONValue {
        guard bytes[at...].starts(with: word.utf8) else { throw fail("unexpected character") }
        at += word.utf8.count
        return value
    }

    mutating func parseObject(depth: Int) throws -> JSONValue {
        at += 1
        var object = JSONObject()
        skipSpace()
        if take("}") { return .object(object) }
        while true {
            skipSpace()
            guard next == UInt8(ascii: "\"") else { throw fail("expected a key") }
            let key = try parseString()
            skipSpace()
            guard take(":") else { throw fail("expected ':'") }
            object[key] = try parseValue(depth: depth + 1)
            skipSpace()
            if take("}") { return .object(object) }
            guard take(",") else { throw fail("expected ',' or '}'") }
        }
    }

    mutating func parseArray(depth: Int) throws -> JSONValue {
        at += 1
        var array: [JSONValue] = []
        skipSpace()
        if take("]") { return .array(array) }
        while true {
            array.append(try parseValue(depth: depth + 1))
            skipSpace()
            if take("]") { return .array(array) }
            guard take(",") else { throw fail("expected ',' or ']'") }
        }
    }

    mutating func digits() throws {
        let start = at
        while let byte = next, (0x30...0x39).contains(byte) { at += 1 }
        guard at > start else { throw fail(start == bytes.count ? "the file ends too early" : "unexpected character") }
    }

    mutating func parseNumber() throws -> JSONNumber {
        let start = at
        _ = take("-")
        if !take("0") { try digits() }
        if take(".") { try digits() }
        if take("e") || take("E") {
            if !take("+") { _ = take("-") }
            try digits()
        }
        return JSONNumber(literal: String(decoding: bytes[start..<at], as: UTF8.self))
    }

    mutating func parseString() throws -> String {
        at += 1
        var out: [UInt8] = []
        let start = at
        while let byte = next {
            switch byte {
            case UInt8(ascii: "\""):
                let text = String(decoding: out, as: UTF8.self)
                // decoding replaces invalid bytes; refuse them instead of saving something else
                guard text.utf8.elementsEqual(out) else {
                    throw JSONError(message: "text is not valid UTF-8", offset: start)
                }
                at += 1
                return text
            case UInt8(ascii: "\\"):
                at += 1
                try parseEscape(into: &out)
            case 0..<0x20:
                throw fail("control character inside text")
            default:
                out.append(byte)
                at += 1
            }
        }
        throw fail("the file ends inside text")
    }

    mutating func parseEscape(into out: inout [UInt8]) throws {
        guard let byte = next else { throw fail("the file ends inside text") }
        at += 1
        switch byte {
        case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(byte)
        case UInt8(ascii: "b"): out.append(0x08)
        case UInt8(ascii: "f"): out.append(0x0C)
        case UInt8(ascii: "n"): out.append(0x0A)
        case UInt8(ascii: "r"): out.append(0x0D)
        case UInt8(ascii: "t"): out.append(0x09)
        case UInt8(ascii: "u"):
            var code = try hex4()
            if (0xD800..<0xDC00).contains(code), take("\\"), take("u") {
                let low = try hex4()
                guard (0xDC00..<0xE000).contains(low) else { throw fail("half of a character") }
                code = 0x10000 + (code - 0xD800) << 10 + (low - 0xDC00)
            }
            guard let scalar = Unicode.Scalar(code) else { throw fail("half of a character") }
            out.append(contentsOf: String(Character(scalar)).utf8)
        default: throw fail("unknown escape")
        }
    }

    mutating func hex4() throws -> UInt32 {
        var code: UInt32 = 0
        for _ in 0..<4 {
            guard let byte = next, let digit = Character(Unicode.Scalar(byte)).hexDigitValue else {
                throw fail("expected 4 hex digits")
            }
            code = code * 16 + UInt32(digit)
            at += 1
        }
        return code
    }
}

// MARK: - Writing

extension JSONValue {
    /// `pretty` is the format of package files, the same as coc_push.py writes (json.dump with indent=2).
    public func data(pretty: Bool = false) -> Data {
        var out: [UInt8] = []
        write(to: &out, indent: pretty ? 0 : nil)
        return Data(out)
    }

    private func write(to out: inout [UInt8], indent: Int?) {
        switch self {
        case .null: out += "null".utf8
        case .bool(let value): out += (value ? "true" : "false").utf8
        case .number(let value): out += value.literal.utf8
        case .string(let value): Self.write(value, to: &out)
        case .array(let items):
            Self.writeList(items, "[", "]", to: &out, indent: indent) { item, out, indent in
                item.write(to: &out, indent: indent)
            }
        case .object(let object):
            Self.writeList(Array(object), "{", "}", to: &out, indent: indent) { entry, out, indent in
                Self.write(entry.key, to: &out)
                out += (indent == nil ? ":" : ": ").utf8
                entry.value.write(to: &out, indent: indent)
            }
        }
    }

    private static func writeList<T>(_ items: [T], _ open: String, _ close: String, to out: inout [UInt8],
                                     indent: Int?, item: (T, inout [UInt8], Int?) -> Void) {
        out += open.utf8
        let inner = indent.map { $0 + 2 }
        func newLine(_ width: Int?) {
            guard let width else { return }
            out.append(0x0A)
            out += [UInt8](repeating: 0x20, count: width)
        }
        for (index, value) in items.enumerated() {
            if index > 0 { out += ",".utf8 }
            newLine(inner)
            item(value, &out, inner)
        }
        if !items.isEmpty { newLine(indent) }
        out += close.utf8
    }

    private static func write(_ text: String, to out: inout [UInt8]) {
        out += "\"".utf8
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "\""): out += "\\\"".utf8
            case UInt8(ascii: "\\"): out += "\\\\".utf8
            case 0x08: out += "\\b".utf8
            case 0x0C: out += "\\f".utf8
            case 0x0A: out += "\\n".utf8
            case 0x0D: out += "\\r".utf8
            case 0x09: out += "\\t".utf8
            case 0..<0x20:
                let hex = String(byte, radix: 16)
                out += ("\\u" + String(repeating: "0", count: 4 - hex.count) + hex).utf8
            default: out.append(byte)
            }
        }
        out += "\"".utf8
    }
}

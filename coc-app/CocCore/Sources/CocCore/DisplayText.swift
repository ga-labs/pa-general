extension JSONValue {
    /// `text()` in coc_build.py: a QBench value as display text, or nil when there is nothing to show.
    /// Lists are joined ("Ethanol, Butane"); a ticked checkbox is "Yes", an empty one is nothing.
    public var text: String? {
        switch self {
        case .null, .bool(false): return nil
        case .bool(true): return "Yes"
        case .array(let items):
            let parts = items.filter { $0 != .null && $0 != .string("") }.map { $0.pythonText.trimmed }
            let joined = parts.joined(separator: ", ")
            return joined.isEmpty ? nil : joined
        default:
            let trimmed = pythonText.trimmed
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    /// Python's truth test: false for null, false, 0, and empty text, lists and objects.
    var isTruthy: Bool {
        switch self {
        case .null: false
        case .bool(let value): value
        case .number(let value): value.double != 0
        case .string(let value): !value.isEmpty
        case .array(let items): !items.isEmpty
        case .object(let object): !object.isEmpty
        }
    }

    /// Python's str(value).
    var pythonText: String {
        switch self {
        case .null: "None"
        case .bool(let value): value ? "True" : "False"
        case .string(let value): value
        case .number(let value): value.isWhole ? (value.literal == "-0" ? "0" : value.literal) : "\(value.double)"
        case .array, .object: String(decoding: data(), as: UTF8.self)  // QBench fields never hold these
        }
    }
}

extension String {
    /// Python's strip(): works on code points, so a "\r\n" at the end goes too.
    var trimmed: String {
        func isSpace(_ scalar: Unicode.Scalar) -> Bool {
            scalar.properties.isWhitespace || (0x1C...0x1F).contains(scalar.value)
        }
        let scalars = unicodeScalars
        guard let first = scalars.firstIndex(where: { !isSpace($0) }),
              let last = scalars.lastIndex(where: { !isSpace($0) }) else { return "" }
        return String(scalars[first...last])
    }
}

/// Form values (always text) as QBench expects them.
enum WritebackValue {
    /// `to_api` in coc_push.py. An emptied field clears the one in QBench: null, false or an empty list.
    static func toAPI(_ value: String?, _ type: WritebackType) -> JSONValue {
        let text = value?.trimmed ?? ""
        switch type {
        case .bool: return .bool(["yes", "true", "1", "y", "x"].contains(text.lowercased()))
        case .list:
            return .array(text.split(separator: ",").map { String($0).trimmed }.filter { !$0.isEmpty }.map(JSONValue.string))
        case .integer: return Int(text).map(JSONValue.int) ?? .null
        case .text, .number: return text.isEmpty ? .null : .string(text)
        }
    }

    /// `check_number` in coc_push.py; empty is fine. Stricter than Python's float(), which also takes
    /// "nan", "inf" and "1_000": none of those is a weight.
    static func isNumber(_ value: String?) -> Bool {
        let text = value?.trimmed ?? ""
        return text.isEmpty || text.wholeMatch(of: /[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?/) != nil
    }

    /// Fills a template like "{sample_name}" as Python's format_map does; {{ and }} are plain braces.
    /// nil: not a valid template.
    static func fill(_ template: String, _ value: (String) -> String) -> String? {
        var out = "", rest = template[...]
        while let character = rest.popFirst() {
            switch character {
            case "{" where rest.first == "{", "}" where rest.first == "}": out.append(rest.removeFirst())
            case "{":
                guard let end = rest.firstIndex(of: "}") else { return nil }
                let name = rest[..<end]
                guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return nil }
                out += value(String(name))
                rest = rest[rest.index(after: end)...]
            case "}": return nil
            default: out.append(character)
            }
        }
        return out
    }
}

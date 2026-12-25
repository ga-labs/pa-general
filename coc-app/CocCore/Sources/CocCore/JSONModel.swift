import Foundation

/// A part of the package file (coc-app/coc-schema.json) with typed properties.
///
/// Nothing in a file is ever lost by reading and saving it, including keys this version doesn't know:
/// - what never changes after download (document, config) keeps the JSON it was read from;
/// - what the app edits (state, sync) keeps it too, as `raw`, and writes its properties over it.
///   A property that is nil is written as null if its key was there, and left out if it wasn't.
public protocol JSONModel: Equatable, Sendable {
    init(json: JSONValue, path: String) throws
    var json: JSONValue { get }
}

extension JSONModel {
    public static func == (a: Self, b: Self) -> Bool { a.json == b.json }
}

/// The file is JSON, but not what the schema says.
public struct ModelError: Error, Equatable, CustomStringConvertible {
    /// Where in the file, e.g. "package.document.samples[3].id".
    public let path: String
    public let message: String
    public var description: String { "\(path): \(message)" }
}

/// Reads the typed properties of one JSON object.
struct ObjectReader {
    let object: JSONObject
    let path: String

    init(_ json: JSONValue, _ path: String) throws {
        guard case .object(let object) = json else {
            throw ModelError(path: path, message: "expected an object, got \(json.typeName)")
        }
        self.object = object
        self.path = path
    }

    func wrong(_ key: String, _ expected: String) -> ModelError {
        guard let value = object[key] else { return ModelError(path: "\(path).\(key)", message: "missing") }
        return ModelError(path: "\(path).\(key)", message: "expected \(expected), got \(value.typeName)")
    }

    /// The value, or nil when it is absent or null.
    func value(_ key: String) -> JSONValue? {
        let value = object[key]
        return value == .null ? nil : value
    }

    func string(_ key: String) throws -> String {
        guard let text = object[key]?.string else { throw wrong(key, "text") }
        return text
    }

    func optionalString(_ key: String) throws -> String? {
        try value(key) == nil ? nil : string(key)
    }

    /// An id: text or a whole number in the file, always text here.
    func id(_ key: String) throws -> String { try Self.id(object[key]) ?? { throw wrong(key, "an id") }() }

    private static func id(_ value: JSONValue?) -> String? {
        switch value {
        case .string(let text): text
        case .number(let number) where number.isWhole: number.literal
        default: nil
        }
    }

    /// Absent counts as false.
    func flag(_ key: String) throws -> Bool {
        switch object[key] {
        case nil: return false
        case .bool(let value): return value
        default: throw wrong(key, "true/false")
        }
    }

    func choice<T: RawRepresentable>(_ key: String, _: T.Type = T.self) throws -> T where T.RawValue == String {
        let text = try string(key)
        guard let value = T(rawValue: text) else {
            throw ModelError(path: "\(path).\(key)", message: "unknown value \"\(text)\"")
        }
        return value
    }

    /// Absent counts as empty.
    private func list<T>(_ key: String, _ transform: (JSONValue, String) throws -> T) throws -> [T] {
        guard let value = object[key] else { return [] }
        guard let items = value.array else { throw wrong(key, "a list") }
        return try items.enumerated().map { try transform($1, "\(path).\(key)[\($0)]") }
    }

    func strings(_ key: String) throws -> [String] {
        try list(key) { value, path in
            guard let text = value.string else {
                throw ModelError(path: path, message: "expected text, got \(value.typeName)")
            }
            return text
        }
    }

    func choices<T: RawRepresentable>(_ key: String, _: T.Type = T.self) throws -> [T] where T.RawValue == String {
        try strings(key).map { text in
            guard let value = T(rawValue: text) else {
                throw ModelError(path: "\(path).\(key)", message: "unknown value \"\(text)\"")
            }
            return value
        }
    }

    func ids(_ key: String) throws -> [String] {
        try list(key) { value, path in
            guard let id = Self.id(value) else {
                throw ModelError(path: path, message: "expected an id, got \(value.typeName)")
            }
            return id
        }
    }

    func model<T: JSONModel>(_ key: String) throws -> T {
        guard let value = object[key] else { throw wrong(key, "an object") }
        return try T(json: value, path: "\(path).\(key)")
    }

    func models<T: JSONModel>(_ key: String) throws -> [T] { try list(key) { try T(json: $0, path: $1) } }

    /// Absent counts as empty.
    func map<T>(_ key: String, _ transform: (JSONValue, String) throws -> T) throws -> OrderedMap<T> {
        guard let value = object[key] else { return [:] }
        guard let entries = value.object else { throw wrong(key, "an object") }
        return try entries.mapValues { try transform($1, "\(path).\(key).\($0)") }
    }

    func modelMap<T: JSONModel>(_ key: String) throws -> OrderedMap<T> { try map(key) { try T(json: $0, path: $1) } }

    func stringMap(_ key: String) throws -> OrderedMap<String> {
        try map(key) { value, path in
            guard let text = value.string else {
                throw ModelError(path: path, message: "expected text, got \(value.typeName)")
            }
            return text
        }
    }

    /// For the parts whose value the schema fixes: a different one means a newer file format.
    func require(_ key: String, _ expected: String) throws {
        let found = try string(key)
        guard found == expected else {
            throw ModelError(path: "\(path).\(key)", message: "expected \"\(expected)\", got \"\(found)\"")
        }
    }
}

/// Writing properties over the JSON they were read from.
extension JSONObject {
    /// nil: null if the key was there, otherwise still absent.
    mutating func write(_ key: String, _ text: String?) {
        if let text {
            self[key] = .string(text)
        } else if contains(key) {
            self[key] = .null
        }
    }

    /// Empty: an absent key stays absent.
    mutating func write(_ key: String, _ items: [JSONValue]) {
        if !items.isEmpty || contains(key) { self[key] = .array(items) }
    }

    mutating func write(_ key: String, _ entries: JSONObject) {
        if !entries.isEmpty || contains(key) { self[key] = .object(entries) }
    }
}

extension OrderedMap where Value: JSONModel {
    var jsonObject: JSONObject { mapValues { $1.json } }
}

extension OrderedMap where Value == String {
    var jsonObject: JSONObject { mapValues { .string($1) } }
}

/// `now()` in coc_push.py: UTC, whole seconds, e.g. 2026-12-24T16:00:00+00:00.
public func timestamp(_ date: Date = Date()) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    let text = formatter.string(from: date)
    return text.hasSuffix("Z") ? text.dropLast() + "+00:00" : text
}

/// The date of a `timestamp()`, or nil if it isn't one.
public func date(timestamp: String) -> Date? { ISO8601DateFormatter().date(from: timestamp) }

/// A dictionary with text keys that remembers the order they were added in, like a Python dict. Package
/// files keep their key order when saved, and Send goes through edits in the order they were made.
public struct OrderedMap<Value> {
    public private(set) var keys: [String] = []
    private var storage: [String: Value] = [:]

    public init() {}

    public var count: Int { keys.count }
    public var isEmpty: Bool { keys.isEmpty }
    public var values: [Value] { keys.map { storage[$0]! } }

    public func contains(_ key: String) -> Bool { storage[key] != nil }

    /// Setting an existing key keeps its place; setting nil removes the key.
    public subscript(key: String) -> Value? {
        get { storage[key] }
        set {
            if let newValue {
                if storage.updateValue(newValue, forKey: key) == nil { keys.append(key) }
            } else if storage.removeValue(forKey: key) != nil {
                keys.removeAll { $0 == key }
            }
        }
    }

    public func mapValues<T>(_ transform: (String, Value) throws -> T) rethrows -> OrderedMap<T> {
        var out = OrderedMap<T>()
        for (key, value) in self { out[key] = try transform(key, value) }
        return out
    }
}

extension OrderedMap: Sequence {
    public func makeIterator() -> AnyIterator<(key: String, value: Value)> {
        var index = 0
        return AnyIterator {
            guard index < keys.count else { return nil }
            defer { index += 1 }
            return (keys[index], storage[keys[index]]!)
        }
    }
}

extension OrderedMap: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, Value)...) {
        for (key, value) in elements { self[key] = value }
    }
}

/// Equal when they hold the same values, whatever the order.
extension OrderedMap: Equatable where Value: Equatable {
    public static func == (a: Self, b: Self) -> Bool { a.storage == b.storage }
}

extension OrderedMap: Sendable where Value: Sendable {}

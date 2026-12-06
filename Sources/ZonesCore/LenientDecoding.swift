import Foundation

/// Decodes a value or nil instead of throwing, so one malformed element does not invalidate a whole
/// collection.
struct LenientElement<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}

extension KeyedDecodingContainer {
    /// Value for `key`; nil when the key is missing, null or holds a value of the wrong type.
    func lenientValue<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        try? decodeIfPresent(type, forKey: key)
    }

    /// Array for `key` with malformed elements skipped; nil when the key is missing, null or not an array.
    func lenientArray<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T]? {
        guard let elements = try? decodeIfPresent([LenientElement<T>].self, forKey: key) else { return nil }
        return elements.compactMap(\.value)
    }

    /// Dictionary for `key` with malformed values skipped; nil when the key is missing, null or not an object.
    func lenientDictionary<T: Decodable>(_ type: T.Type, forKey key: Key) -> [String: T]? {
        guard let entries = try? decodeIfPresent([String: LenientElement<T>].self, forKey: key) else { return nil }
        return entries.compactMapValues(\.value)
    }
}

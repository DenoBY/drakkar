import Foundation

/// One entry of a saved list or map, `nil` when this Drakkar cannot read it.
///
/// An entry from a newer Drakkar, or one broken by hand, then costs only itself, not the whole file:
/// a tab of an agent it does not know, a project with a broken path, a review note.
struct Lossy<Value: Decodable>: Decodable {
    var value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}

extension KeyedDecodingContainer {
    /// The list under `key` without the entries that cannot be read.
    func decodeEach<Value: Decodable>(_ type: Value.Type, forKey key: Key) throws -> [Value] {
        try decode([Lossy<Value>].self, forKey: key).compactMap(\.value)
    }

    /// The list under `key`, if present, without the entries that cannot be read.
    func decodeEachIfPresent<Value: Decodable>(_ type: Value.Type, forKey key: Key) throws -> [Value]? {
        try decodeIfPresent([Lossy<Value>].self, forKey: key)?.compactMap(\.value)
    }
}

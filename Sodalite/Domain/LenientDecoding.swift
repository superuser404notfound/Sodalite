import Foundation

// Readers for the app's own stored values (download snapshots, caches). A later build can write a
// case or a field this build does not know; each value that fails reads as nil or a default instead
// of failing the whole file.

/// One element of a list that may not decode. Always succeeds, so an unkeyed container moves on to
/// the next element even when this one is unreadable.
nonisolated struct LossyElement<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

extension KeyedDecodingContainer {
    /// nil when the key is missing or its value does not decode.
    nonisolated func lenient<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }

    /// The elements that decode; nil when the key is missing or not a list.
    nonisolated func lossyList<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T]? {
        lossyListKeepingGaps(type, forKey: key)?.compactMap { $0 }
    }

    /// Every element in place, nil where one does not decode.
    nonisolated func lossyListKeepingGaps<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T?]? {
        (try? decodeIfPresent([LossyElement<T>].self, forKey: key))?.map(\.value)
    }
}

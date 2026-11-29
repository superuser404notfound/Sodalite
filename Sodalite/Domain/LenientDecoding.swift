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

    /// The elements that decode; nil when the key is missing or not a list. A drop writes one line to
    /// the diagnostic log, so a download that lost its cast or versions says so.
    nonisolated func lossyList<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T]? {
        lossyListKeepingGaps(type, forKey: key)?.compactMap { $0 }
    }

    /// Every element in place, nil where one does not decode. A drop is logged like `lossyList`'s.
    nonisolated func lossyListKeepingGaps<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T?]? {
        guard let all = unreportedLossyList(type, forKey: key) else { return nil }
        LossyDecodeReport.droppedElements(all.filter { $0 == nil }.count, of: all.count, field: key.stringValue)
        return all
    }

    /// A map of lists, each list read like `lossyList`, so one element that does not decode drops
    /// only itself. nil when the key is missing or not a map of lists.
    nonisolated func lossyListMap<T: Decodable>(_ type: T.Type, forKey key: Key) -> [String: [T]]? {
        guard let all = (try? decodeIfPresent([String: [LossyElement<T>]].self, forKey: key)) ?? nil else { return nil }
        let lists = all.mapValues { $0.map(\.value) }
        let total = lists.values.reduce(0) { $0 + $1.count }
        let dropped = lists.values.reduce(0) { $0 + $1.filter { $0 == nil }.count }
        LossyDecodeReport.droppedElements(dropped, of: total, field: key.stringValue)
        return lists.mapValues { $0.compactMap { $0 } }
    }

    /// `lossyListKeepingGaps` without the log line, for a list whose gaps are expected and that
    /// reports its own real drops.
    nonisolated func unreportedLossyList<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T?]? {
        (try? decodeIfPresent([LossyElement<T>].self, forKey: key))?.map(\.value)
    }
}

/// Names the field and the count only. The values are the user's library, and the log can be copied
/// out of the app.
nonisolated enum LossyDecodeReport {
    static func line(dropped: Int, of total: Int, field: String) -> String? {
        guard dropped > 0 else { return nil }
        return "[decode] stored \(field) dropped \(dropped) of \(total) elements that failed to decode"
    }

    static func droppedElements(_ dropped: Int, of total: Int, field: String) {
        guard let line = line(dropped: dropped, of: total, field: field) else { return }
        LogTap.shared.note(line)
    }
}

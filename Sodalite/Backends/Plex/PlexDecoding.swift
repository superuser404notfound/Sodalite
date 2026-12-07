import Foundation

/// Every PMS answer is `{"MediaContainer": {...}}`.
nonisolated struct PlexContainer<Content: Decodable & Sendable>: Decodable, Sendable {
    let mediaContainer: Content

    enum CodingKeys: String, CodingKey { case mediaContainer = "MediaContainer" }
}

/// Plex writes numbers and booleans as numbers, strings, `0`/`1` or not at all, depending on the
/// route and the server version. These read whichever arrived and give nil for the rest, so one odd
/// field never fails a whole page.
nonisolated extension KeyedDecodingContainer {
    func lenientInt(forKey key: Key) -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Double.self, forKey: key), value.isFinite { return Int(value) }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            return Int(text.trimmingCharacters(in: .whitespaces))
                ?? Double(text).flatMap { $0.isFinite ? Int($0) : nil }
        }
        return nil
    }

    func lenientBool(forKey key: Key) -> Bool? {
        if let value = try? decodeIfPresent(Bool.self, forKey: key) { return value }
        if let number = try? decodeIfPresent(Int.self, forKey: key) { return number != 0 }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            switch text.lowercased() {
            case "1", "true", "yes": return true
            case "0", "false", "no": return false
            default: return nil
            }
        }
        return nil
    }

    func lenientString(forKey key: Key) -> String? {
        if let value = try? decodeIfPresent(String.self, forKey: key) { return value }
        if let number = try? decodeIfPresent(Int.self, forKey: key) { return String(number) }
        if let number = try? decodeIfPresent(Double.self, forKey: key) { return String(number) }
        if let flag = try? decodeIfPresent(Bool.self, forKey: key) { return String(flag) }
        return nil
    }
}

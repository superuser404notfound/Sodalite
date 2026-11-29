import Foundation

/// The ids a title carries in outside catalogs, used to recognise the same title on another server
/// or in Trakt and Seerr.
nonisolated struct ExternalIDs: Codable, Sendable, Hashable {
    var tmdb: String?
    var tvdb: String?
    var imdb: String?
    /// Every other provider key, as the backend sent it.
    var others: [String: String] = [:]

    static let none = ExternalIDs()

    /// First value whose provider name equals `provider` ignoring case, across all ids. Home's merge
    /// and the Top Shelf dedupe by this rule.
    func value(forProviderIgnoringCase provider: String) -> String? {
        switch provider.lowercased() {
        case "tmdb": if let tmdb { return tmdb }
        case "tvdb": if let tvdb { return tvdb }
        case "imdb": if let imdb { return imdb }
        default: break
        }
        return others.first { $0.key.caseInsensitiveCompare(provider) == .orderedSame }?.value
    }
}

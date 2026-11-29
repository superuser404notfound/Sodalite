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

extension ExternalIDs {
    private enum CodingKeys: String, CodingKey {
        case tmdb, tvdb, imdb, others
    }

    /// Stored ids read back even when a later build left out a field.
    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            tmdb: container.lenient(String.self, forKey: .tmdb),
            tvdb: container.lenient(String.self, forKey: .tvdb),
            imdb: container.lenient(String.self, forKey: .imdb),
            others: container.lenient([String: String].self, forKey: .others) ?? [:]
        )
    }
}

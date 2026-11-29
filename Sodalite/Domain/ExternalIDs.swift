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

    /// The value for `provider` ignoring case, across all ids: the typed id when it holds one, else
    /// what `ProviderIDPick` takes from `others`. Home's merge dedupes by this, and the Top Shelf's
    /// merge reads the raw dictionary through the same pick, so both name the same id.
    func value(forProviderIgnoringCase provider: String) -> String? {
        let typed: String? = switch provider.lowercased() {
        case "tmdb": tmdb
        case "tvdb": tvdb
        case "imdb": imdb
        default: nil
        }
        if let typed, !typed.isEmpty { return typed }
        let other = ProviderIDPick.value(in: others, provider: provider)
        if let other, !other.isEmpty { return other }
        return typed ?? other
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

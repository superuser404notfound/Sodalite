import Foundation

extension ExternalIDs {
    /// Keeps the key rules the item helpers had. TMDB matches the three spellings scanners wrote
    /// ("Tmdb", "tmdb", "TMDB"), IMDb and TVDB match any casing. When a provider comes in several
    /// casings, `ProviderIDPick` decides which one is the typed id; the others stay in `others`, so
    /// `carriesProviderID` still matches every value the server sent. A key that only differs from
    /// "tmdb" in some other casing stays in `others` too, where Home's case-insensitive lookup finds it.
    nonisolated init(jellyfinProviderIDs ids: [String: String]?) {
        self.init()
        guard let ids else { return }
        func pick(_ provider: String) -> String? {
            ProviderIDPick.key(among: ids.keys.filter { ProviderIDPick.isTypedKey($0, provider: provider) },
                               in: ids, canonical: provider)
        }
        let tmdbKey = pick("Tmdb"), tvdbKey = pick("Tvdb"), imdbKey = pick("Imdb")
        tmdb = tmdbKey.flatMap { ids[$0] }
        tvdb = tvdbKey.flatMap { ids[$0] }
        imdb = imdbKey.flatMap { ids[$0] }
        let consumed = Set([tmdbKey, tvdbKey, imdbKey].compactMap { $0 })
        for (key, value) in ids where !consumed.contains(key) {
            others[key] = value
        }
    }
}

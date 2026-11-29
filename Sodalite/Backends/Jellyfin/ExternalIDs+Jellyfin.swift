import Foundation

extension ExternalIDs {
    /// Keeps the key rules the item helpers had. TMDB matches the three spellings scanners wrote
    /// ("Tmdb", "tmdb", "TMDB"), IMDb and TVDB match any casing. A key that only differs from "tmdb"
    /// in some other casing stays in `others`, where Home's case-insensitive lookup still finds it.
    nonisolated init(jellyfinProviderIDs ids: [String: String]?) {
        self.init()
        guard let ids else { return }
        tmdb = ids["Tmdb"] ?? ids["tmdb"] ?? ids["TMDB"]
        tvdb = ids.first { $0.key.caseInsensitiveCompare("Tvdb") == .orderedSame }?.value
        imdb = ids.first { $0.key.caseInsensitiveCompare("Imdb") == .orderedSame }?.value
        for (key, value) in ids {
            let lower = key.lowercased()
            let consumed = lower == "tvdb" || lower == "imdb" || ["Tmdb", "tmdb", "TMDB"].contains(key)
            if !consumed { others[key] = value }
        }
    }
}

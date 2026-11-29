import Foundation

/// Which value stands for a provider when a server sends its key in more than one casing ("Tvdb"
/// next to "tvdb"). Dictionary order changes between launches, so the pick goes by the key. TMDB goes by
/// the fixed order Tmdb, tmdb, TMDB, any other provider by its canonical spelling, then the first key
/// in sorted order that holds a value, else the first key at all. An empty value never hides a filled
/// one. Home's merge, the Top Shelf's merge and an item's typed ids all read through here, so they
/// settle on the same id.
nonisolated enum ProviderIDPick {
    /// Keys a typed id is read from: TMDB from the three spellings scanners wrote, the rest from any
    /// casing. Any other casing of TMDB is still the same provider, it just ranks after these.
    static func isTypedKey(_ key: String, provider: String) -> Bool {
        if isTmdb(provider) { return tmdbSpellings.contains(key) }
        return key.caseInsensitiveCompare(provider) == .orderedSame
    }

    /// The three spellings scanners wrote, in the order the pick prefers them.
    private static let tmdbSpellings = ["Tmdb", "tmdb", "TMDB"]

    private static func isTmdb(_ provider: String) -> Bool {
        provider.caseInsensitiveCompare("Tmdb") == .orderedSame
    }

    /// The key picked for `canonical` among `keys`, all of them keys of `ids`.
    static func key(among keys: some Sequence<String>, in ids: [String: String], canonical: String) -> String? {
        let preferred = isTmdb(canonical) ? tmdbSpellings : [canonical]
        func rank(_ key: String) -> Int { preferred.firstIndex(of: key) ?? preferred.count }
        let ordered = keys.sorted { (rank($0), $0) < (rank($1), $1) }
        return ordered.first { !(ids[$0] ?? "").isEmpty } ?? ordered.first
    }

    /// The value for `provider` in a raw id dictionary: the typed keys first, then any other casing.
    static func value(in ids: [String: String], provider: String) -> String? {
        let matching = ids.keys.filter { $0.caseInsensitiveCompare(provider) == .orderedSame }
        let typed = key(among: matching.filter { isTypedKey($0, provider: provider) }, in: ids, canonical: provider)
            .flatMap { ids[$0] }
        if let typed, !typed.isEmpty { return typed }
        let other = key(among: matching.filter { !isTypedKey($0, provider: provider) }, in: ids, canonical: provider)
            .flatMap { ids[$0] }
        if let other, !other.isEmpty { return other }
        return typed ?? other
    }
}

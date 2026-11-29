import Foundation

/// Turns an `ItemFields` into Jellyfin's `Fields=` value. The strings are the ones the app has
/// always sent, so request URLs do not change.
nonisolated enum JellyfinFieldEncoding {
    /// Extras are appended after the level's list in this order, never deduplicated against it
    /// (the home merge asks for `ProviderIds` twice today and the URL must stay the same).
    private static let extraOrder: [(ItemFields.Extra, String)] = [
        (.overview, "Overview"),
        (.genres, "Genres"),
        (.officialRating, "OfficialRating"),
        (.productionYear, "ProductionYear"),
        (.providerIDs, "ProviderIds"),
        (.dateLastMediaAdded, "DateLastMediaAdded"),
        (.studios, "Studios"),
        (.people, "People"),
        (.chapters, "Chapters"),
        (.mediaSources, "MediaSources"),
        (.mediaStreams, "MediaStreams")
    ]

    static func fieldsParameter(_ fields: ItemFields) -> String {
        let base: String
        switch fields.level {
        case .minimal: base = ""
        case .row: base = JellyfinEndpoint.homeRowFields
        case .detail: base = JellyfinEndpoint.detailFields
        case .musicList: base = JellyfinEndpoint.musicListFields
        }
        let extras = extraOrder.filter { fields.extras.contains($0.0) }.map(\.1)
        return ([base].filter { !$0.isEmpty } + extras).joined(separator: ",")
    }
}

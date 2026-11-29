import Foundation

/// How much of an item a request needs back. Features ask for a level and, where a surface reads
/// one more thing, an extra. Each backend turns that into its own wire format.
nonisolated struct ItemFields: Hashable, Sendable {
    enum Level: Hashable, Sendable {
        /// Only ids or a total count are read.
        case minimal
        /// Everything a poster or landscape card renders.
        case row
        /// Everything the detail page and the player read off the item.
        case detail
        /// Music browse rows (album and artist linkage).
        case musicList
    }

    enum Extra: Hashable, Sendable, CaseIterable {
        case overview, genres, officialRating, productionYear, providerIDs, dateLastMediaAdded
        case studios, people, chapters, mediaSources, mediaStreams
    }

    var level: Level
    var extras: Set<Extra>

    init(level: Level, extras: Set<Extra> = []) {
        self.level = level
        self.extras = extras
    }

    static let minimal = ItemFields(level: .minimal)
    static let row = ItemFields(level: .row)
    static let detail = ItemFields(level: .detail)
    static let musicList = ItemFields(level: .musicList)

    func adding(_ more: Extra...) -> ItemFields {
        var copy = self
        copy.extras.formUnion(more)
        return copy
    }

    /// Adds `extra` unless it is already there. Only the detail level is known to carry genres and
    /// studios, so this is meant for GenreTilePick and StudioFilterCheck and nothing else.
    func ensuring(_ extra: Extra) -> ItemFields {
        if level == .detail || extras.contains(extra) { return self }
        return adding(extra)
    }
}

import Foundation

/// What a list is ordered by. Several keys sort by the first, then break ties with the next.
/// Each backend maps a key to its own sort field (`JellyfinQueryEncoding.sortBy`).
nonisolated enum ItemSortKey: Hashable, Sendable {
    case title
    case seriesTitle
    case random
    case premiereDate
    case productionYear
    case dateAdded
    case datePlayed
    case communityRating
    case runtime
    case playCount
    /// A series by its newest episode.
    case lastContentAdded
    /// Season number of an episode, disc number of a track.
    case parentIndex
    case index
}

/// One direction for every key of a sort. Older servers apply a single order to all of them.
nonisolated enum SortDirection: Hashable, Sendable {
    case ascending, descending
}

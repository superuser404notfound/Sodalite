import Foundation

/// What a screen asks a library for. Several values in one list match any of them, separate
/// fields all have to match. A nil or empty field does not narrow.
nonisolated struct MediaQuery: Sendable, Hashable {
    var parent: String?
    var ids: [String]?
    var kinds: [MediaKind]?
    /// Empty leaves the order to the server.
    var sort: [ItemSortKey] = []
    var direction: SortDirection?
    var page: PageRequest = .unbounded
    var search: String?
    var genres: [String]?
    var studioNames: [String]?
    var favoriteOnly: Bool?
    var states: Set<ItemStateFilter> = []
    /// One provider id ("tmdb.123"). Servers match a single value, so a lookup of several ids runs
    /// one query each.
    var externalID: String?
    /// Every item a person is credited on.
    var personIDs: [String]?
    /// false keeps episodes the server lists without a file out of the answer. It covers missing
    /// but not unaired ones, so readers still check `isVirtual`.
    var isMissing: Bool?
    /// Release or air date bounds. The release-ordered rows clamp the upper one because a sort by
    /// premiere date puts unaired titles first.
    var premieredBefore: Date?
    var premieredAfter: Date?
    /// Deliberately without a default: every caller picks the set it renders (Sodalite#68).
    var fields: ItemFields
    /// false keeps every movie standing alone, true groups them into their collections, nil lets
    /// the server's own setting decide (Sodalite#44).
    var collapseCollections: Bool? = false
    /// false lists only the parent's direct children, one folder level per screen (Sodalite#180).
    var recursive = true
    /// Title bounds. With a limit of 0 the count is the slot a letter starts at, which is how the
    /// alphabet rail jumps without loading the gap (Sodalite#86).
    var nameBefore: String?
    var nameFromOrAfter: String?

    // The library filter menu (Sodalite#252).
    /// Next to `genres`, not instead: both narrow, so a genre tile and a genre picked in its menu
    /// combine.
    var genreIDs: [String]?
    /// Careful: a server that also gets `studioNames` takes the names and ignores these, so a
    /// studio tile hides the menu's studio group.
    var studioIDs: [String]?
    var officialRatings: [String]?
    var tags: [String]?
    var years: [Int]?
    var hasSubtitles: Bool?
    var hasTrailer: Bool?
    var hasSpecialFeature: Bool?
    var hasThemeSong: Bool?
    var hasThemeVideo: Bool?
    /// true is HD, false is SD. 4K is neither, it has a flag of its own.
    var isHD: Bool?
    var is4K: Bool?
    var is3D: Bool?
    /// Only the disc kinds of these narrow.
    var videoTypes: Set<LibraryVideoTypeFilter> = []
    var audioLanguages: [String]?
    var subtitleLanguages: [String]?
    var seriesStatus: Set<LibrarySeriesStatusFilter> = []
}

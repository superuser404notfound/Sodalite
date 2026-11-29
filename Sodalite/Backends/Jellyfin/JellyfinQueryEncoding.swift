import Foundation

/// Turns the app's sorts, state filters, filter values and library types into Jellyfin's strings.
/// They are the strings the app has always sent, so request URLs do not change.
nonisolated enum JellyfinQueryEncoding {
    static func sortField(_ key: ItemSortKey) -> String {
        switch key {
        case .title: "SortName"
        case .seriesTitle: "SeriesSortName"
        case .random: "Random"
        case .premiereDate: "PremiereDate"
        case .productionYear: "ProductionYear"
        case .dateAdded: "DateCreated"
        case .datePlayed: "DatePlayed"
        case .communityRating: "CommunityRating"
        case .runtime: "Runtime"
        case .playCount: "PlayCount"
        // Series.DateLastMediaAdded. Measured on Jellyfin 12.2: the same order /Items/Latest groups
        // shows in, where DateCreated puts a long-running show at the date it was first added.
        case .lastContentAdded: "DateLastContentAdded"
        case .parentIndex: "ParentIndexNumber"
        case .index: "IndexNumber"
        }
    }

    static func sortBy(_ keys: [ItemSortKey]) -> String {
        keys.map(sortField).joined(separator: ",")
    }

    static func sortOrder(_ direction: SortDirection?) -> String? {
        switch direction {
        case .ascending: "Ascending"
        case .descending: "Descending"
        case nil: nil
        }
    }

    /// Fixed order, so the same set always builds the same URL. Played or unplayed comes first, as
    /// the watch control's value always did, then the filter menu's two in menu order.
    private static let filterOrder: [(ItemStateFilter, String)] = [
        (.played, "IsPlayed"),
        (.unplayed, "IsUnplayed"),
        (.favorite, "IsFavorite"),
        (.resumable, "IsResumable")
    ]

    static func filters(_ states: Set<ItemStateFilter>) -> String? {
        let values = filterOrder.filter { states.contains($0.0) }.map(\.1)
        return values.isEmpty ? nil : values.joined(separator: ",")
    }

    /// `VideoTypes`: the disc kinds only, the resolution choices go out as their own flags.
    static func videoTypes(_ types: Set<LibraryVideoTypeFilter>) -> String? {
        let values = LibraryVideoTypeFilter.allCases.filter(types.contains).compactMap { type -> String? in
            switch type {
            case .dvd: "Dvd"
            case .bluRay: "BluRay"
            case .iso: "Iso"
            case .sd, .hd, .uhd, .threeD: nil
            }
        }
        return values.isEmpty ? nil : values.joined(separator: ",")
    }

    static func seriesStatus(_ statuses: Set<LibrarySeriesStatusFilter>) -> String? {
        let values = LibrarySeriesStatusFilter.allCases.filter(statuses.contains).map { status in
            switch status {
            case .continuing: "Continuing"
            case .ended: "Ended"
            case .unreleased: "Unreleased"
            }
        }
        return values.isEmpty ? nil : values.joined(separator: ",")
    }
}

extension LibraryType {
    /// nil for a `CollectionType` the app has no type for (livetv, folders, musicvideos).
    nonisolated init?(jellyfinCollectionType: String) {
        switch jellyfinCollectionType {
        case "movies": self = .movies
        case "tvshows": self = .tvshows
        case "music": self = .music
        case "books": self = .books
        case "homevideos": self = .homevideos
        case "boxsets": self = .boxsets
        case "playlists": self = .playlists
        case "mixed": self = .mixed
        default: return nil
        }
    }

    nonisolated var jellyfinCollectionType: String? {
        switch self {
        case .movies: "movies"
        case .tvshows: "tvshows"
        case .music: "music"
        case .books: "books"
        case .homevideos: "homevideos"
        case .boxsets: "boxsets"
        case .playlists: "playlists"
        case .mixed: "mixed"
        case .unknown: nil
        }
    }
}

extension JellyfinLibrary {
    /// A library the app makes up itself (the All tiles, a collection shelf's grid).
    init(id: String, name: String, type: LibraryType, imageTags: ImageTags? = nil, serverID: String? = nil) {
        self.init(id: id, name: name, collectionType: type.jellyfinCollectionType, imageTags: imageTags, serverID: serverID)
    }
}

extension GuideFilter {
    /// What the server is asked for. Two filters with equal items share one fetched channel list.
    var queryItems: [URLQueryItem] {
        favoritesOnly ? [URLQueryItem(name: "IsFavorite", value: "true")] : []
    }
}

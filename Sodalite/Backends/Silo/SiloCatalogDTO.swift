import Foundation

// Silo's catalog answers as they arrive. `SiloClient.decoder` converts the snake_case keys, so the
// properties are camelCase. Everything is optional except the id, so a field Silo drops costs that
// field; a list leaves out only an entry it cannot read; unknown keys are ignored. Silo's words for
// a type or a kind stay strings here and are read in `SiloItemMapping`.

/// A list whose entries this build cannot read are left out one by one.
nonisolated struct SiloList<Element: Decodable & Sendable>: Decodable, Sendable {
    let values: [Element]
    /// Entries that could not be read.
    let dropped: Int

    init(from decoder: Decoder) throws {
        let all = try decoder.singleValueContainer().decode([LossyElement<Element>].self)
        values = all.compactMap(\.value)
        dropped = all.count - values.count
    }
}

/// An id Silo's contract types as a number in one place and a string in another (`file_id` of an
/// extra against `file_id` of a version).
nonisolated struct SiloFlexibleID: Decodable, Sendable {
    let value: String

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            value = text
        } else {
            value = String(try container.decode(Int64.self))
        }
    }
}

/// `PageInfo`.
nonisolated struct SiloPageInfoDTO: Decodable, Sendable {
    let hasMore: Bool?
    let nextCursor: String?
}

/// `CatalogBrowseCollection` (`POST catalog/query`), and the `{items}` answers of similar and
/// recommendations, which carry no page.
nonisolated struct SiloCatalogPageDTO: Decodable, Sendable {
    let items: SiloList<SiloCatalogItemDTO>?
    let page: SiloPageInfoDTO?
    let total: Int?
}

/// `CatalogItemUserState`, the card's own state.
nonisolated struct SiloUserStateDTO: Decodable, Sendable {
    let played: Bool?
    let isFavorite: Bool?
    let watchedCount: Int?
    let unplayedCount: Int?
}

/// `WatchRollup`, what the detail, a season and an episode carry.
nonisolated struct SiloWatchRollupDTO: Decodable, Sendable {
    let played: Bool?
    let watchedCount: Int?
    let unplayedCount: Int?
    let inProgressCount: Int?
    let positionSeconds: Double?
    let durationSeconds: Double?
}

/// `CastCredit` and `CrewCredit` in one: cast has `character`, crew has `job`.
nonisolated struct SiloCreditDTO: Decodable, Sendable {
    let personId: String?
    let name: String?
    let character: String?
    let job: String?
    let photoUrl: String?
}

/// `FileVersion` of a detail, and `EpisodeFile` of an episode list.
nonisolated struct SiloFileVersionDTO: Decodable, Sendable {
    let fileId: SiloFlexibleID
    let filePath: String?
    let container: String?
    let fileSize: Int64?
    /// Seconds.
    let duration: Double?
    /// kbit/s.
    let bitrate: Int?
    let editionRaw: String?
}

/// `ItemExtraInfo`: a trailer, featurette or deleted scene with a file of its own.
nonisolated struct SiloExtraDTO: Decodable, Sendable {
    let contentId: String
    let fileId: SiloFlexibleID?
    let kind: String?
    let title: String?
    let durationSeconds: Double?
    let stillUrl: String?
    let stillThumbhash: String?
}

/// `CatalogItem` and `CatalogItemDetail`. A card leaves the detail fields out.
nonisolated struct SiloCatalogItemDTO: Decodable, Sendable {
    let contentId: String
    let playContentId: String?
    let type: String?
    let title: String?
    let sortTitle: String?
    let originalTitle: String?
    let overview: String?
    let tagline: String?
    let year: Int?
    let genres: [String]?
    let studios: [String]?
    let contentRating: String?
    /// Minutes.
    let runtime: Int?
    let durationSeconds: Double?
    let positionSeconds: Double?
    /// On a Continue Watching card, `in_progress` or `next_up`.
    let itemSource: String?
    let ratingImdb: Double?
    let ratingTmdb: Double?
    let ratingRtCritic: Int?
    let addedAt: String?
    let releaseDate: String?
    let firstAirDate: String?
    let airDate: String?
    let showStatus: String?

    let posterUrl: String?
    let backdropUrl: String?
    let backdropUrls: [String]?
    let logoUrl: String?
    let bannerUrl: String?
    let thumbUrl: String?
    let posterThumbhash: String?
    let backdropThumbhash: String?
    let seriesPosterUrl: String?
    let seriesBackdropUrl: String?

    let seriesId: String?
    let seriesTitle: String?
    let seasonNumber: Int?
    let episodeNumber: Int?
    let seasonCount: Int?
    let episodeCount: Int?

    let tmdbId: String?
    let imdbId: String?
    let tvdbId: String?
    /// The `MetadataField` numbers a refresh keeps (`SiloMetadataMapping.Lock`). The metadata editor
    /// adds to them and sends the whole list back.
    let lockedFields: [Int]?

    let overlaySummary: SiloOverlaySummaryDTO?
    let userState: SiloUserStateDTO?
    let userData: SiloWatchRollupDTO?
    /// 1 to 10.
    let userRating: Int?

    let cast: SiloList<SiloCreditDTO>?
    let crew: SiloList<SiloCreditDTO>?
    let versions: SiloList<SiloFileVersionDTO>?
    let extras: SiloList<SiloExtraDTO>?
}

/// `CatalogItemOverlay`, the server's badges for the item's best file. Labels, not codes:
/// `resolution` "2160p", `hdr` "DV HDR10+" or "HLG", `audio` "Atmos" or "TrueHD".
nonisolated struct SiloOverlaySummaryDTO: Decodable, Sendable {
    let resolution: String?
    let hdr: String?
    let audio: String?
}

/// `Season` of `GET catalog/series/{id}/seasons`.
nonisolated struct SiloSeasonDTO: Decodable, Sendable {
    let contentId: String
    let playContentId: String?
    let seasonNumber: Int?
    let title: String?
    let overview: String?
    let airDate: String?
    let episodeCount: Int?
    let posterUrl: String?
    let posterThumbhash: String?
    let userData: SiloWatchRollupDTO?
}

nonisolated struct SiloSeasonCollectionDTO: Decodable, Sendable {
    private let entries: SiloList<SiloSeasonDTO>?
    var items: [SiloSeasonDTO] { entries?.values ?? [] }
    private enum CodingKeys: String, CodingKey { case entries = "items" }
}

/// `Episode` of `GET catalog/items/{seasonID}/episodes`. It names neither its series nor its
/// season, the request does.
nonisolated struct SiloEpisodeDTO: Decodable, Sendable {
    let contentId: String
    let seasonNumber: Int?
    let episodeNumber: Int?
    let title: String?
    let overview: String?
    let airDate: String?
    /// Minutes, 0 when not known (measured on the unmatched test library).
    let runtime: Int?
    let stillUrl: String?
    let stillThumbhash: String?
    let tmdbId: String?
    let imdbId: String?
    let tvdbId: String?
    let files: SiloList<SiloFileVersionDTO>?
    let userData: SiloWatchRollupDTO?
}

nonisolated struct SiloEpisodeCollectionDTO: Decodable, Sendable {
    private let entries: SiloList<SiloEpisodeDTO>?
    var items: [SiloEpisodeDTO] { entries?.values ?? [] }
    private enum CodingKeys: String, CodingKey { case entries = "items" }
}

/// `UserLibrary` of `GET user/libraries`.
nonisolated struct SiloUserLibraryDTO: Decodable, Sendable {
    let id: String
    let name: String
    let type: String?
    let posterUrl: String?
}

nonisolated struct SiloUserLibraryCollectionDTO: Decodable, Sendable {
    private let entries: SiloList<SiloUserLibraryDTO>?
    var items: [SiloUserLibraryDTO] { entries?.values ?? [] }
    private enum CodingKeys: String, CodingKey { case entries = "items" }
}

/// `Person` of `GET catalog/people`.
nonisolated struct SiloPersonDTO: Decodable, Sendable {
    let id: String
    let name: String
    let photoUrl: String?
    let photoThumbhash: String?
    let tmdbId: String?
    let imdbId: String?
    let tvdbId: String?
}

nonisolated struct SiloPersonCollectionDTO: Decodable, Sendable {
    private let entries: SiloList<SiloPersonDTO>?
    var items: [SiloPersonDTO] { entries?.values ?? [] }
    private enum CodingKeys: String, CodingKey { case entries = "items" }
}

/// `CatalogFilters`: plain names, no ids.
nonisolated struct SiloCatalogFiltersDTO: Decodable, Sendable {
    nonisolated struct Technical: Decodable, Sendable {
        let resolutions: [String]?
        let audioLanguages: [String]?
        let subtitleLanguages: [String]?
    }

    let genres: [String]?
    let studios: [String]?
    let contentRatings: [String]?
    let technical: Technical?
}

/// `CatalogBoxSetDetail`, from `catalog/box-sets/{id}` directly and inside `CatalogItemBoxSet`.
nonisolated struct SiloBoxSetDTO: Decodable, Sendable {
    let id: String
    let libraryId: String?
    let title: String?
    let overview: String?
    let posterUrl: String?
    let backdropUrl: String?
    let items: SiloList<SiloCatalogItemDTO>?
}

/// `CatalogSearchCapabilities`, of which only the episode search scope is read.
nonisolated struct SiloSearchCapabilitiesDTO: Decodable, Sendable {
    let videoWithEpisodesScope: Bool?
}

/// `GET catalog/items/{id}/box-set`. `boxSet` is absent when the movie is in none.
nonisolated struct SiloItemBoxSetDTO: Decodable, Sendable {
    let boxSet: SiloBoxSetDTO?
}

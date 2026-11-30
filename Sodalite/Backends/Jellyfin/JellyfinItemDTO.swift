import Foundation

/// An item as Jellyfin (and Emby) send it. Only the backend sees this shape; `toMediaItem()` in
/// `JellyfinItemMapping.swift` turns it into the item every screen reads. It is also what a
/// version 1 download snapshot holds.
nonisolated struct JellyfinItemDTO: Codable, Sendable, Identifiable, Equatable {
    let id: String
    let name: String
    let sortName: String?
    let originalTitle: String?
    let overview: String?
    let type: ItemType
    let seriesName: String?
    let seriesId: String?
    let seasonId: String?
    let parentIndexNumber: Int?
    let indexNumber: Int?
    let productionYear: Int?
    let communityRating: Double?
    /// Rotten Tomatoes critic score (0-100); nil unless a metadata provider (OMDb) delivers it.
    let criticRating: Double?
    let officialRating: String?  // e.g. "PG-13"
    let runTimeTicks: Int64?
    let premiereDate: String?
    let endDate: String?
    let status: String?
    let genres: [String]?
    let taglines: [String]?
    let imageTags: ImageTags?
    let backdropImageTags: [String]?
    let parentBackdropImageTags: [String]?
    let userData: UserItemData?
    /// Item-level video geometry (`Fields=Width,Height`): two ints read straight off the BaseItem
    /// row, no MediaSourceManager call, so the resolution pill costs nothing on a 200-item grid
    /// (Sodalite#79).
    var width: Int?
    var height: Int?
    let mediaStreams: [JellyfinMediaStreamDTO]?
    let mediaSources: [JellyfinMediaSourceDTO]?
    let people: [PersonInfo]?
    let studios: [StudioInfo]?
    let collectionType: String?
    /// Jellyfin `CanDelete`, the server's own answer for THIS item and THIS user. It folds in what
    /// the user policy alone cannot see: `EnableContentDeletionFromFolders`, which is how an admin
    /// says "the DVR library may be deleted from and the rest may not". The single-item endpoint
    /// builds its DtoOptions with every field, so detail responses carry it unasked; a list response
    /// carries it only when `Fields` names it, which no query here does.
    /// nil falls back to the user policy.
    var canDelete: Bool?
    /// Jellyfin `RecursiveItemCount`: for a series, how many episodes sit under it. Same delivery
    /// rule as `canDelete` above, so a detail response carries it and a list response does not,
    /// which is why every reader has to survive nil rather than print a zero (Sodalite#146 round 3).
    var recursiveItemCount: Int?
    /// Jellyfin `LocationType`. Carried on every /Items response without asking for a Field, and
    /// "Virtual" is the only value that matters here (see `isVirtual`).
    var locationType: String?
    /// Jellyfin `MediaType` ("Video"/"Audio"/...). Carried on every /Items response without asking
    /// for a Field. On a Playlist it reports the playlist's own kind, which is the only way to tell
    /// an audio playlist apart from a video one (see `isAudioPlaylist`).
    var mediaType: String?
    /// Jellyfin `ServerId`, on every BaseItemDto. nil on items cached before it was decoded, which
    /// resolve against the active server (Sodalite#85).
    var serverID: String?
    /// Jellyfin `DateCreated` (card field set), the sort key a combined Home's Latest rows merge by.
    var dateCreated: String?
    /// Jellyfin `DateLastMediaAdded` on a series: when its newest episode arrived. Only the grid
    /// behind Latest Shows asks for it (`LibrarySortKey.lastEpisodeAdded`), to merge servers by it.
    var dateLastMediaAdded: String?
    /// Jellyfin `PrimaryImageAspectRatio` (card field set): the shape of the item's primary image,
    /// and so the card a server means it to be drawn as (see `ArtworkShape`).
    var primaryImageAspectRatio: Double?
    let childCount: Int?
    /// Local trailer count (requires LocalTrailerCount in Fields); gates the detail Trailer button. nil if unrequested.
    let localTrailerCount: Int?
    /// Extras from the item's extras/clips/featurettes folders (requires SpecialFeatureCount in Fields); gates the detail Extras row. nil if unrequested.
    let specialFeatureCount: Int?
    /// Trailer links from the metadata provider (requires RemoteTrailers in Fields), Sodalite#195.
    var remoteTrailers: [RemoteTrailer]?
    let seriesPrimaryImageTag: String?
    let providerIds: [String: String]?
    /// nil unless the fetch requested `Fields=Chapters`; `[]` is the server answering "none". `var`
    /// so the player can fill it from its own detail fetch when a slim list item reaches it (Sodalite#94).
    var chapters: [JellyfinChapterDTO]?
    /// Trickplay manifest: mediaSourceId -> width-string -> rendition. nil unless the server
    /// generated tiles and the fetch requested `Fields=Trickplay`. `var` for the same reason as `chapters`.
    var trickplay: [String: [String: JellyfinTrickplayDTO]]?
    let albumArtist: String?
    let artists: [String]?
    let albumId: String?
    let albumPrimaryImageTag: String?
    /// Sodalite#242: gain in dB that brings this track, and its album, to the server's loudness
    /// reference (-18 LUFS after Jellyfin's LUFS scan, or the file's own ReplayGain tags). nil when the
    /// library was never scanned. Jellyfin sends both on every audio item without a `Fields` entry.
    var normalizationGain: Double?
    var albumNormalizationGain: Double?

    /// The ids this title carries in outside catalogs. The key rules are in `ExternalIDs.init(jellyfinProviderIDs:)`.
    nonisolated var externalIDs: ExternalIDs { ExternalIDs(jellyfinProviderIDs: providerIds) }

    /// An entry the library lists but holds no file for: a missing or an unaired episode. Jellyfin
    /// returns those alongside real ones whenever the user has "display missing episodes" on, and
    /// they cannot be opened or played, so any row that promises library content drops them
    /// (Sodalite#57).
    var isVirtual: Bool {
        locationType?.caseInsensitiveCompare("Virtual") == .orderedSame
    }

    /// A playlist of songs. Jellyfin fixes a playlist's media type at creation and reports it on
    /// the item, and the video playlist screen shows nothing but video leaves, so an audio playlist
    /// opened from a video row is a dead end: no list, and Play/Shuffle with an empty queue.
    var isAudioPlaylist: Bool {
        type == .playlist && mediaType?.caseInsensitiveCompare("Audio") == .orderedSame
    }

    /// Does this item actually carry `provider.value` (e.g. "tmdb.1399")? Jellyfin has no server-side
    /// provider-id filter, so a query that looks like a lookup returns whatever the library sorts first;
    /// every such "hit" has to be verified here or it is just an arbitrary item.
    func carriesProviderID(_ qualified: String) -> Bool {
        let parts = qualified.split(separator: ".", maxSplits: 1)
        guard parts.count == 2, let ids = providerIds else { return false }
        let provider = parts[0].lowercased()
        let value = parts[1].lowercased()
        return ids.contains { $0.key.lowercased() == provider && $0.value.lowercased() == value }
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case sortName = "SortName"
        case originalTitle = "OriginalTitle"
        case overview = "Overview"
        case type = "Type"
        case seriesName = "SeriesName"
        case seriesId = "SeriesId"
        case seasonId = "SeasonId"
        case parentIndexNumber = "ParentIndexNumber"
        case indexNumber = "IndexNumber"
        case productionYear = "ProductionYear"
        case communityRating = "CommunityRating"
        case criticRating = "CriticRating"
        case officialRating = "OfficialRating"
        case runTimeTicks = "RunTimeTicks"
        case premiereDate = "PremiereDate"
        case endDate = "EndDate"
        case status = "Status"
        case genres = "Genres"
        case taglines = "Taglines"
        case imageTags = "ImageTags"
        case backdropImageTags = "BackdropImageTags"
        case parentBackdropImageTags = "ParentBackdropImageTags"
        case userData = "UserData"
        case width = "Width"
        case height = "Height"
        case mediaStreams = "MediaStreams"
        case mediaSources = "MediaSources"
        case people = "People"
        case studios = "Studios"
        case collectionType = "CollectionType"
        case canDelete = "CanDelete"
        case recursiveItemCount = "RecursiveItemCount"
        case locationType = "LocationType"
        case mediaType = "MediaType"
        case serverID = "ServerId"
        case dateCreated = "DateCreated"
        case dateLastMediaAdded = "DateLastMediaAdded"
        case primaryImageAspectRatio = "PrimaryImageAspectRatio"
        case childCount = "ChildCount"
        case localTrailerCount = "LocalTrailerCount"
        case specialFeatureCount = "SpecialFeatureCount"
        case remoteTrailers = "RemoteTrailers"
        case seriesPrimaryImageTag = "SeriesPrimaryImageTag"
        case providerIds = "ProviderIds"
        case chapters = "Chapters"
        case trickplay = "Trickplay"
        case albumArtist = "AlbumArtist"
        case artists = "Artists"
        case albumId = "AlbumId"
        case albumPrimaryImageTag = "AlbumPrimaryImageTag"
        case normalizationGain = "NormalizationGain"
        case albumNormalizationGain = "AlbumNormalizationGain"
    }
}

nonisolated struct ImageTags: Codable, Sendable, Equatable {
    let primary: String?
    let backdrop: String?
    let thumb: String?
    let logo: String?
    let banner: String?

    enum CodingKeys: String, CodingKey {
        case primary = "Primary"
        case backdrop = "Backdrop"
        case thumb = "Thumb"
        case logo = "Logo"
        case banner = "Banner"
    }
}

nonisolated struct UserItemData: Codable, Sendable, Equatable {
    let playbackPositionTicks: Int64?
    let playCount: Int?
    let isFavorite: Bool?
    let played: Bool?
    let unplayedItemCount: Int?
    let playedPercentage: Double?
    /// ISO-8601 last-play timestamp; kept raw (model convention) and unparsed (recency ordering is server-side via SortBy=DatePlayed).
    let lastPlayedDate: String?
    /// The viewer's own 0 to 10 rating. Jellyfin stores it per user and derives `Likes` from it
    /// (6.5 and up), and its web client never shows it; tools like Scrob read and write the same field.
    var rating: Double? = nil

    enum CodingKeys: String, CodingKey {
        case playbackPositionTicks = "PlaybackPositionTicks"
        case playCount = "PlayCount"
        case isFavorite = "IsFavorite"
        case played = "Played"
        case unplayedItemCount = "UnplayedItemCount"
        case playedPercentage = "PlayedPercentage"
        case lastPlayedDate = "LastPlayedDate"
        case rating = "Rating"
    }
}

nonisolated struct PersonInfo: Codable, Sendable, Equatable {
    let id: String
    let name: String
    let role: String?
    let type: String?
    let primaryImageTag: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case role = "Role"
        case type = "Type"
        case primaryImageTag = "PrimaryImageTag"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIDString(forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        role = try container.decodeIfPresent(String.self, forKey: .role)
        type = try container.decodeIfPresent(String.self, forKey: .type)
        primaryImageTag = try container.decodeIfPresent(String.self, forKey: .primaryImageTag)
    }
}

nonisolated struct StudioInfo: Codable, Sendable, Equatable {
    let id: String?
    let name: String

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
    }

    /// Emby 4.10.2 sends a studio's `Id` as a number (`{"Name":"Test Studio","Id":22}`), which
    /// failed the whole item detail.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIDStringIfPresent(forKey: .id)
        name = try container.decode(String.self, forKey: .name)
    }
}

extension KeyedDecodingContainer {
    /// An id Jellyfin sends as a string and Emby sends as a number for its name/id pairs
    /// (`Studios`, `GenreItems`). Both read as the same string.
    nonisolated func decodeIDString(forKey key: Key) throws -> String {
        if let number = try? decode(Int64.self, forKey: key) { return String(number) }
        return try decode(String.self, forKey: key)
    }

    nonisolated func decodeIDStringIfPresent(forKey key: Key) throws -> String? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        return try decodeIDString(forKey: key)
    }
}

nonisolated enum ItemType: String, Codable, Sendable {
    case movie = "Movie"
    case series = "Series"
    case season = "Season"
    case episode = "Episode"
    case musicAlbum = "MusicAlbum"
    case audio = "Audio"
    case boxSet = "BoxSet"
    case collectionFolder = "CollectionFolder"
    case folder = "Folder"
    case playlist = "Playlist"
    case tvChannel = "TvChannel"
    /// A file in a home-video library (and an extra); Jellyfin gives it no richer type (Sodalite#180).
    case video = "Video"
    case unknown

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        self = ItemType(rawValue: rawValue) ?? .unknown
    }
}

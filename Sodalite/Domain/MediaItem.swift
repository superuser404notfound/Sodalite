import Foundation

/// One person in an item's cast and crew.
nonisolated struct Person: Codable, Sendable, Hashable {
    let id: String
    let name: String
    let role: String?
    /// The server's credit type ("Actor", "Director", ...), as sent.
    let kind: String?
    let artwork: ArtworkRef?
}

/// A title, episode, season, album, track, channel or folder as every screen sees it, whatever
/// server it came from. The backend maps its own wire shape into this; this type's `Codable` is only
/// for the app's own caches and never reads server JSON.
///
/// The playback fields (`mediaStreams`, `mediaSources`, `chapters`, `trickplay`) are still the
/// Jellyfin shapes; they get neutral ones of their own with the player.
nonisolated struct MediaItem: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let name: String
    let sortName: String?
    let originalTitle: String?
    let overview: String?
    let kind: MediaKind
    let seriesName: String?
    let seriesId: String?
    let seasonId: String?
    let parentIndexNumber: Int?
    let indexNumber: Int?
    let productionYear: Int?
    let communityRating: Double?
    /// Rotten Tomatoes critic score (0-100); nil unless a metadata provider (OMDb) delivers it.
    let criticRating: Double?
    let officialRating: String?
    let runtime: Duration?
    let premiere: Date?
    /// The calendar day the premiere is written for. A bare air day (Seerr's next episode) has this
    /// and no `premiere`, and the Upcoming row orders and labels by it.
    let premiereDay: DateComponents?
    let ended: Date?
    let seriesStatus: SeriesStatus?
    let genres: [String]?
    let taglines: [String]?
    let artwork: ArtworkSet
    /// False for an item built without the server's image list (a series stub), where "no logo" is
    /// not known yet.
    let reportsImages: Bool
    /// `var` so detail views patch the in-memory resume position from the playback-stop payload
    /// (issue #24), no re-fetch. nil when the server sent no user data at all.
    var userState: UserState?
    /// Item-level video geometry, read straight off the item so the resolution pill costs nothing on a
    /// 200-item grid (Sodalite#79).
    var width: Int?
    var height: Int?
    let mediaStreams: [MediaStream]?
    let mediaSources: [MediaSource]?
    let people: [Person]?
    let studios: [NamedItem]?
    let libraryType: LibraryType?
    /// The server's own answer for THIS item and THIS user, which folds in per-library deletion
    /// rights the user policy alone cannot see. Detail responses carry it, list responses do not, and
    /// nil falls back to the user policy.
    var canDelete: Bool?
    /// For a series, how many episodes sit under it. Same delivery rule as `canDelete`, so every
    /// reader has to survive nil rather than print a zero (Sodalite#146 round 3).
    var recursiveItemCount: Int?
    /// An entry the library lists but holds no file for: a missing or an unaired episode. They cannot
    /// be opened or played, so any row that promises library content drops them (Sodalite#57).
    var isVirtual: Bool
    /// A playlist of songs. The video playlist screen shows nothing but video leaves, so an audio
    /// playlist opened from a video row is a dead end.
    var isAudioPlaylist: Bool
    /// nil on items cached before it was carried, which resolve against the active server (Sodalite#85).
    var serverID: String?
    /// When the item joined the library, the key a combined Home's Latest rows merge by.
    var added: Date?
    /// On a series, when its newest episode arrived. Only the grid behind Latest Shows asks for it.
    var lastEpisodeAdded: Date?
    /// The shape of the item's primary image, and so the card a server means it to be drawn as.
    var primaryImageAspectRatio: Double?
    let childCount: Int?
    /// Gates the detail Trailer button. nil if unrequested.
    let localTrailerCount: Int?
    /// Gates the detail Extras row. nil if unrequested.
    let specialFeatureCount: Int?
    var remoteTrailers: [RemoteTrailer]?
    let externalIDs: ExternalIDs
    /// nil unless the fetch asked for chapters; `[]` is the server answering "none". `var` so the
    /// player can fill it from its own detail fetch when a slim list item reaches it (Sodalite#94).
    var chapters: [ChapterInfo]?
    /// mediaSourceId -> width-string -> rendition. `var` for the same reason as `chapters`.
    var trickplay: [String: [String: TrickplayInfo]]?
    let albumArtist: String?
    let artists: [String]?
    let albumId: String?
    /// Sodalite#242: gain in dB that brings this track, and its album, to the server's loudness
    /// reference. nil when the library was never scanned.
    var normalizationGain: Double?
    var albumNormalizationGain: Double?

    init(
        id: String,
        name: String,
        sortName: String? = nil,
        originalTitle: String? = nil,
        overview: String? = nil,
        kind: MediaKind,
        seriesName: String? = nil,
        seriesId: String? = nil,
        seasonId: String? = nil,
        parentIndexNumber: Int? = nil,
        indexNumber: Int? = nil,
        productionYear: Int? = nil,
        communityRating: Double? = nil,
        criticRating: Double? = nil,
        officialRating: String? = nil,
        runtime: Duration? = nil,
        premiere: Date? = nil,
        premiereDay: DateComponents? = nil,
        ended: Date? = nil,
        seriesStatus: SeriesStatus? = nil,
        genres: [String]? = nil,
        taglines: [String]? = nil,
        artwork: ArtworkSet = ArtworkSet(),
        reportsImages: Bool = false,
        userState: UserState? = nil,
        width: Int? = nil,
        height: Int? = nil,
        mediaStreams: [MediaStream]? = nil,
        mediaSources: [MediaSource]? = nil,
        people: [Person]? = nil,
        studios: [NamedItem]? = nil,
        libraryType: LibraryType? = nil,
        canDelete: Bool? = nil,
        recursiveItemCount: Int? = nil,
        isVirtual: Bool = false,
        isAudioPlaylist: Bool = false,
        serverID: String? = nil,
        added: Date? = nil,
        lastEpisodeAdded: Date? = nil,
        primaryImageAspectRatio: Double? = nil,
        childCount: Int? = nil,
        localTrailerCount: Int? = nil,
        specialFeatureCount: Int? = nil,
        remoteTrailers: [RemoteTrailer]? = nil,
        externalIDs: ExternalIDs = .none,
        chapters: [ChapterInfo]? = nil,
        trickplay: [String: [String: TrickplayInfo]]? = nil,
        albumArtist: String? = nil,
        artists: [String]? = nil,
        albumId: String? = nil,
        normalizationGain: Double? = nil,
        albumNormalizationGain: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.sortName = sortName
        self.originalTitle = originalTitle
        self.overview = overview
        self.kind = kind
        self.seriesName = seriesName
        self.seriesId = seriesId
        self.seasonId = seasonId
        self.parentIndexNumber = parentIndexNumber
        self.indexNumber = indexNumber
        self.productionYear = productionYear
        self.communityRating = communityRating
        self.criticRating = criticRating
        self.officialRating = officialRating
        self.runtime = runtime
        self.premiere = premiere
        self.premiereDay = premiereDay
        self.ended = ended
        self.seriesStatus = seriesStatus
        self.genres = genres
        self.taglines = taglines
        self.artwork = artwork
        self.reportsImages = reportsImages
        self.userState = userState
        self.width = width
        self.height = height
        self.mediaStreams = mediaStreams
        self.mediaSources = mediaSources
        self.people = people
        self.studios = studios
        self.libraryType = libraryType
        self.canDelete = canDelete
        self.recursiveItemCount = recursiveItemCount
        self.isVirtual = isVirtual
        self.isAudioPlaylist = isAudioPlaylist
        self.serverID = serverID
        self.added = added
        self.lastEpisodeAdded = lastEpisodeAdded
        self.primaryImageAspectRatio = primaryImageAspectRatio
        self.childCount = childCount
        self.localTrailerCount = localTrailerCount
        self.specialFeatureCount = specialFeatureCount
        self.remoteTrailers = remoteTrailers
        self.externalIDs = externalIDs
        self.chapters = chapters
        self.trickplay = trickplay
        self.albumArtist = albumArtist
        self.artists = artists
        self.albumId = albumId
        self.normalizationGain = normalizationGain
        self.albumNormalizationGain = albumNormalizationGain
    }

    // `==` is deliberately the synthesized structural one, NOT `lhs.id == rhs.id`. An id-only `==`
    // makes every enrichment of an already-loaded item invisible: SwiftUI skips the invalidation for
    // an Equatable @State whose new value compares equal, so swapping a slim episode for its detailed
    // twin (same id, now with MediaStreams) wrote the storage but never re-ran body. The tech-info
    // strip then stayed hidden until some unrelated state change forced a render, which is why tvOS
    // seemed fine (its post-menu focus bounce is that unrelated change) and iOS did not.
    //
    // Hashing stays id-only: it is the cheap bucket, and the Hashable contract only requires equal
    // values to hash equally, which holds because structural equality implies equal ids.
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    /// Identity across servers: two servers can, in principle, mint the same id.
    var originKey: String { "\(serverID ?? "")|\(id)" }

    /// Display line for a track: the per-track artists if present, otherwise the album artist. nil
    /// when neither is set.
    var trackArtistLine: String? {
        if let artists, !artists.isEmpty { return artists.joined(separator: ", ") }
        return albumArtist
    }

    /// TMDB id (correlates with Seerr).
    var tmdbID: Int? { externalIDs.tmdb.flatMap(Int.init) }

    var imdbID: String? { externalIDs.imdb }

    /// TVDB id, which some libraries carry where TMDB is missing.
    var tvdbID: Int? { externalIDs.tvdb.flatMap(Int.init) }

    /// Does this item carry `provider.value` (e.g. "tmdb.1399")? Provider and value compare ignoring
    /// case. A lookup by title returns whatever the library sorts first, so every such "hit" has to be
    /// verified here or it is just an arbitrary item.
    func carriesProviderID(_ qualified: String) -> Bool {
        let parts = qualified.split(separator: ".", maxSplits: 1)
        guard parts.count == 2 else { return false }
        let provider = parts[0].lowercased()
        let value = parts[1].lowercased()
        let ids = externalIDs
        var all = ids.others.map { (key: $0.key, value: $0.value) }
        if let tmdb = ids.tmdb { all.append(("tmdb", tmdb)) }
        if let tvdb = ids.tvdb { all.append(("tvdb", tvdb)) }
        if let imdb = ids.imdb { all.append(("imdb", imdb)) }
        return all.contains { $0.key.lowercased() == provider && $0.value.lowercased() == value }
    }

    /// Time left, for the resume capsule's label (Sodalite#99). nil unless the item carries a real
    /// resume point: a series or an album has a `playedPercentage` (episodes watched, tracks played)
    /// but never a position, so subtracting a missing position from the runtime would have
    /// advertised a whole album as "left to play". Under a minute counts as nothing left, since the
    /// label would round it to "1m".
    var resumeRemaining: Duration? {
        guard let total = runtime, let position = userState?.position, position > .zero else { return nil }
        let remaining = total - position
        return remaining >= .seconds(60) ? remaining : nil
    }

    /// Writes the resume point, the percentage and the played flag, the three fields an in-memory
    /// patch has ever touched (issue #24). Favorite, play count, last played and rating stay the
    /// server's.
    mutating func applyUserState(_ state: UserState) {
        applyUserState(state, writesPlayed: true)
    }

    /// A stop short of the threshold leaves the watched flag as it was, the way the server's own
    /// middle branch does.
    mutating func applyUserState(_ state: UserState, writesPlayed: Bool) {
        var patched = userState ?? .none
        patched.position = state.position
        patched.playedPercentage = state.playedPercentage
        if writesPlayed { patched.played = state.played }
        userState = patched
    }

    /// Jellyfin's `MaxResumePct` default: past it the server counts the item as watched and stores no
    /// resume position at all.
    static let playedThresholdPercent: Double = 90

    /// Fill in the fields only a detail fetch carries, from a detail fetch of the same item.
    ///
    /// Additive, never overwriting: the launch item's user state holds the resume position this
    /// session is already playing from, and a wholesale swap would replace it with the server's
    /// staler copy. `nil` is the only gap it closes, so `chapters == []` (the server answering
    /// "this file has none") survives.
    mutating func applyDetailFields(from detail: MediaItem) {
        // An auto-advance swaps the player's item while the previous episode's fetch is still in
        // flight, so a detail that names another item is not ours to apply.
        guard detail.id == id else { return }
        if chapters == nil { chapters = detail.chapters }
        if trickplay == nil { trickplay = detail.trickplay }
    }

    /// The versions a viewer can choose between. Placeholders are no version.
    var selectableMediaSources: [MediaSource] {
        mediaSources?.filter { !$0.isPlaceholder } ?? []
    }

    /// Whether the item still lacks its per-file detail: a slim list entry carries neither streams
    /// nor sources, and one that carries only placeholders has not been resolved yet.
    var awaitsMediaDetail: Bool {
        guard let sources = mediaSources else { return mediaStreams == nil }
        return !sources.isEmpty && sources.allSatisfy(\.isPlaceholder)
    }

    /// The `MediaSource` actually playing, resolved from the engine-picked id (`PlayerViewModel.mediaSourceID`).
    /// Multi-version items carry several `mediaSources`; consumers that show per-version detail (Stats overlay,
    /// issue #37) must reflect the picked version, not the primary/first one. Falls back to the first source when
    /// the id is nil, empty, or unmatched.
    func effectiveMediaSource(id sourceID: String?) -> MediaSource? {
        guard let sources = mediaSources, !sources.isEmpty else { return nil }
        if let sourceID, !sourceID.isEmpty,
           let match = sources.first(where: { $0.id == sourceID }) {
            return match
        }
        return sources.first
    }

    /// Container `MediaStream`s for the playing version. Falls back to the item-level `mediaStreams` (which mirror
    /// the primary source) when the matched source carries none.
    func effectiveMediaStreams(id sourceID: String?) -> [MediaStream]? {
        effectiveMediaSource(id: sourceID)?.mediaStreams ?? mediaStreams
    }
}

nonisolated extension MediaItem {
    /// A series known only by id and name, for "go to show" links. It carries no image list, so the
    /// detail page waits for the fetch before it decides there is no logo.
    init(seriesStub id: String, name: String) {
        self.init(id: id, name: name, kind: .series)
    }

    /// An announced episode the library does not list, built from Seerr's `nextEpisodeToAir` for the
    /// Upcoming row (Sodalite#198). Virtual like the server's own unaired entries, so nothing tries
    /// to play it, and it borrows the series' artwork because it has none of its own. The id is
    /// namespaced under the series so it can never collide with a real item. Seerr's air date is a
    /// bare day, so `premiereDay` carries it and `premiere` is whatever instant the caller read from it.
    init(upcomingEpisodeOf series: MediaItem, seasonNumber: Int?, episodeNumber: Int, name: String?,
         premiere: Date?, premiereDay: DateComponents?) {
        self.init(
            id: "upcoming:\(series.id):\(seasonNumber ?? 0):\(episodeNumber)",
            name: name ?? "",
            kind: .episode,
            seriesName: series.name,
            seriesId: series.id,
            parentIndexNumber: seasonNumber,
            indexNumber: episodeNumber,
            premiere: premiere,
            premiereDay: premiereDay,
            artwork: ArtworkSet(parentBackdrops: series.artwork.backdrops, seriesPrimary: series.artwork.primary),
            isVirtual: true,
            serverID: series.serverID
        )
    }
}

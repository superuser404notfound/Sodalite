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
    /// The tracks of the item's primary file, as list queries carry them. `var`, like `chapters`, so
    /// a reader of an older stored shape can fill them from what that shape kept.
    var tracks: [MediaTrack]?
    var versions: [MediaVersion]?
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
    var chapters: [Chapter]?
    /// Version id -> the renditions generated for it. `var` for the same reason as `chapters`.
    var trickplay: [String: [TrickplayRendition]]?
    let albumArtist: String?
    let artists: [String]?
    let albumId: String?
    /// Sodalite#242: gain in dB that brings this track, and its album, to the server's loudness
    /// reference. nil when the library was never scanned.
    var normalizationGain: Double?
    var albumNormalizationGain: Double?
    /// What Play starts for this card when that is another item: the next or in-progress episode of
    /// a series or season. nil on a server that does not say, and then Play resolves it itself.
    var playTargetID: String?
    /// The server's own format facts for the card's corner pills. nil where the server sends none.
    var formatSummary: FormatSummary?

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
        tracks: [MediaTrack]? = nil,
        versions: [MediaVersion]? = nil,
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
        chapters: [Chapter]? = nil,
        trickplay: [String: [TrickplayRendition]]? = nil,
        albumArtist: String? = nil,
        artists: [String]? = nil,
        albumId: String? = nil,
        normalizationGain: Double? = nil,
        albumNormalizationGain: Double? = nil,
        playTargetID: String? = nil,
        formatSummary: FormatSummary? = nil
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
        self.tracks = tracks
        self.versions = versions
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
        self.playTargetID = playTargetID
        self.formatSummary = formatSummary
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
    var selectableVersions: [MediaVersion] {
        versions?.filter { !$0.isPlaceholder } ?? []
    }

    /// Whether the item still lacks its per-file detail. A slim list entry carries neither tracks
    /// nor versions, and one that carries only placeholders has not been resolved yet.
    var awaitsMediaDetail: Bool {
        guard let versions else { return tracks == nil }
        return !versions.isEmpty && versions.allSatisfy(\.isPlaceholder)
    }

    /// The version actually playing, resolved from the engine-picked id (`PlayerViewModel.mediaSourceID`).
    /// Multi-version items carry several; consumers that show per-version detail (Stats overlay,
    /// issue #37) must reflect the picked version, not the primary/first one. Falls back to the first
    /// version when the id is nil, empty, or unmatched.
    func version(id versionID: String?) -> MediaVersion? {
        guard let versions, !versions.isEmpty else { return nil }
        if let versionID, !versionID.isEmpty,
           let match = versions.first(where: { $0.id == versionID }) {
            return match
        }
        return versions.first
    }

    /// The tracks of the playing version. Falls back to the item-level `tracks` (which mirror the
    /// primary version) when the matched version lists none.
    func tracks(versionID: String?) -> [MediaTrack]? {
        version(id: versionID)?.tracks ?? tracks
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

extension Person {
    private enum CodingKeys: String, CodingKey {
        case id, name, role, kind, artwork
    }

    /// A portrait this build cannot read is left out; the credit stays.
    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            name: try container.decode(String.self, forKey: .name),
            role: container.lenient(String.self, forKey: .role),
            kind: container.lenient(String.self, forKey: .kind),
            artwork: container.lenient(ArtworkRef.self, forKey: .artwork)
        )
    }
}

extension MediaItem {
    private enum CodingKeys: String, CodingKey {
        case id, name, sortName, originalTitle, overview, kind, seriesName, seriesId, seasonId
        case parentIndexNumber, indexNumber, productionYear, communityRating, criticRating
        case officialRating, runtime, premiere, premiereDay, ended, seriesStatus, genres
        case taglines, artwork, reportsImages, userState, width, height, tracks
        case versions, people, studios, libraryType, canDelete, recursiveItemCount, isVirtual
        case isAudioPlaylist, serverID, added, lastEpisodeAdded, primaryImageAspectRatio, childCount
        case localTrailerCount, specialFeatureCount, remoteTrailers, externalIDs, chapters, trickplay
        case albumArtist, artists, albumId, normalizationGain, albumNormalizationGain, playTargetID
        case formatSummary
    }

    /// Only the id and the name are required. Anything else a later build wrote and this one cannot
    /// read (a new case, a dropped field) reads as nil or its default, and one bad element of a list
    /// leaves only itself out, so a stored item never fails as a whole. Keys this build does not know
    /// are ignored.
    nonisolated init(from decoder: Decoder) throws {
        try self.init(from: decoder, readsPlaybackFields: true)
    }

    /// `readsPlaybackFields` false leaves `tracks`, `versions`, `chapters` and `trickplay` nil
    /// without looking at them, for a stored shape that kept them under other types.
    nonisolated init(from decoder: Decoder, readsPlaybackFields: Bool) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            name: try c.decode(String.self, forKey: .name),
            sortName: c.lenient(String.self, forKey: .sortName),
            originalTitle: c.lenient(String.self, forKey: .originalTitle),
            overview: c.lenient(String.self, forKey: .overview),
            kind: c.lenient(MediaKind.self, forKey: .kind) ?? .unknown,
            seriesName: c.lenient(String.self, forKey: .seriesName),
            seriesId: c.lenient(String.self, forKey: .seriesId),
            seasonId: c.lenient(String.self, forKey: .seasonId),
            parentIndexNumber: c.lenient(Int.self, forKey: .parentIndexNumber),
            indexNumber: c.lenient(Int.self, forKey: .indexNumber),
            productionYear: c.lenient(Int.self, forKey: .productionYear),
            communityRating: c.lenient(Double.self, forKey: .communityRating),
            criticRating: c.lenient(Double.self, forKey: .criticRating),
            officialRating: c.lenient(String.self, forKey: .officialRating),
            runtime: c.lenient(Duration.self, forKey: .runtime),
            premiere: c.lenient(Date.self, forKey: .premiere),
            premiereDay: c.lenient(DateComponents.self, forKey: .premiereDay),
            ended: c.lenient(Date.self, forKey: .ended),
            seriesStatus: c.lenient(SeriesStatus.self, forKey: .seriesStatus),
            genres: c.lenient([String].self, forKey: .genres),
            taglines: c.lenient([String].self, forKey: .taglines),
            artwork: c.lenient(ArtworkSet.self, forKey: .artwork) ?? ArtworkSet(),
            reportsImages: c.lenient(Bool.self, forKey: .reportsImages) ?? false,
            userState: c.lenient(UserState.self, forKey: .userState),
            width: c.lenient(Int.self, forKey: .width),
            height: c.lenient(Int.self, forKey: .height),
            tracks: readsPlaybackFields ? c.lossyList(MediaTrack.self, forKey: .tracks) : nil,
            versions: readsPlaybackFields ? c.lossyList(MediaVersion.self, forKey: .versions) : nil,
            people: c.lossyList(Person.self, forKey: .people),
            studios: c.lossyList(NamedItem.self, forKey: .studios),
            libraryType: c.lenient(LibraryType.self, forKey: .libraryType),
            canDelete: c.lenient(Bool.self, forKey: .canDelete),
            recursiveItemCount: c.lenient(Int.self, forKey: .recursiveItemCount),
            isVirtual: c.lenient(Bool.self, forKey: .isVirtual) ?? false,
            isAudioPlaylist: c.lenient(Bool.self, forKey: .isAudioPlaylist) ?? false,
            serverID: c.lenient(String.self, forKey: .serverID),
            added: c.lenient(Date.self, forKey: .added),
            lastEpisodeAdded: c.lenient(Date.self, forKey: .lastEpisodeAdded),
            primaryImageAspectRatio: c.lenient(Double.self, forKey: .primaryImageAspectRatio),
            childCount: c.lenient(Int.self, forKey: .childCount),
            localTrailerCount: c.lenient(Int.self, forKey: .localTrailerCount),
            specialFeatureCount: c.lenient(Int.self, forKey: .specialFeatureCount),
            remoteTrailers: c.lossyList(RemoteTrailer.self, forKey: .remoteTrailers),
            externalIDs: c.lenient(ExternalIDs.self, forKey: .externalIDs) ?? .none,
            chapters: readsPlaybackFields ? c.lossyList(Chapter.self, forKey: .chapters) : nil,
            trickplay: readsPlaybackFields ? c.lossyListMap(TrickplayRendition.self, forKey: .trickplay) : nil,
            albumArtist: c.lenient(String.self, forKey: .albumArtist),
            artists: c.lenient([String].self, forKey: .artists),
            albumId: c.lenient(String.self, forKey: .albumId),
            normalizationGain: c.lenient(Double.self, forKey: .normalizationGain),
            albumNormalizationGain: c.lenient(Double.self, forKey: .albumNormalizationGain),
            playTargetID: c.lenient(String.self, forKey: .playTargetID),
            formatSummary: c.lenient(FormatSummary.self, forKey: .formatSummary)
        )
    }
}

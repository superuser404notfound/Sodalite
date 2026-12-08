import Foundation

/// `EpisodeCatalogQuerying` (getSeasons / getEpisodes) is inherited: the replaced-item lookup needs those
/// two and nothing else, and a narrow face keeps it testable without the twenty methods below.
/// The session reports and the transcode kill come from `PlaybackReporting`. The kill there is the
/// one a VOD session or a download leaves; Live TV ends its own through
/// `LivePlaybackServing.stopTranscode`.
protocol MediaPlaybackBackend: EpisodeCatalogQuerying, PlaybackReporting {
    var baseURL: URL? { get }
    /// One VOD PlaybackInfo request. A request pinned to one version names the audio a transcode
    /// should carry. Jellyfin applies a stream index only to the source the request names, and then
    /// answers with that source alone (Sodalite#87).
    func offer(_ request: PlaybackRequest) async throws -> PlaybackOffer
    func getEpisodeSegments(itemID: String) async throws -> SkipSegments
    /// The file of one version, static for a direct play.
    func streamURL(itemID: String, versionID: String, container: String?, isStatic: Bool) -> URL?
    /// The static audio file of one version, which music plays without asking for a route.
    func audioStreamURL(itemID: String, versionID: String, container: String?) -> URL?
    /// A subtitle track of one version as a sidecar file in `format` (the track's codec). Nil without
    /// server or token. Chapter images are artwork and go through `MediaBackend.artworkURL`.
    func subtitleURL(itemID: String, versionID: String, track: MediaTrack, format: String) -> URL?
    /// Server-generated trickplay tile sprite (Jellyfin 10.9+ Trickplay task); a grid of thumbnails at the given rendition `width`. Nil without server/token. Present only when the server generated tiles.
    func trickplayTileURL(itemID: String, width: Int, tileIndex: Int) -> URL?
    /// Searches server subtitle provider(s); `language` is 3-letter ISO 639-2. Empty = no results, throws on missing provider plugin (404/500).
    /// `versionID` is the file the viewer plays. Jellyfin searches per item and ignores it, Silo per file.
    func searchRemoteSubtitles(itemID: String, versionID: String, language: String) async throws -> [RemoteSubtitleCandidate]
    /// Server downloads `candidate` and attaches it to `itemID` as an external stream. The whole result
    /// goes back, not just its id: a backend may need more of it than Jellyfin does. A backend that
    /// knows the new track right away (Silo, which stores it as a row of its own) returns it as the
    /// menu lists it; nil otherwise, and the caller looks for it in a fresh offer.
    func downloadRemoteSubtitle(itemID: String, versionID: String, candidate: RemoteSubtitleCandidate) async throws -> MediaTrack?
    /// True when a downloaded subtitle reaches the player only through a new session, because the
    /// session's plan names its tracks and a running one does not list the new file.
    var subtitleDownloadNeedsNewSession: Bool { get }
    /// True when, under a transcode or a server-written playlist, a subtitle with no sidecar URL can
    /// still be shown: the player reopens the session with it as `RouteOpenOptions.subtitleTrack` and
    /// the server burns it into the picture.
    var burnsInSubtitleWithoutSidecar: Bool { get }
    /// Deletes external subtitle at `index`; needs subtitle-management rights.
    func deleteSubtitle(itemID: String, index: Int) async throws
    /// A transcode the server offered as a path, anchored on this server's address. nil until that
    /// address proved itself. `route(for:)` builds every transcode through it.
    func transcodeURL(relativePath: String) -> URL?
    /// The route of an offered source, built now from the address and token as they stand. nil when
    /// the source offers nothing this app can open, or the address may not get credentials yet. Load
    /// and warm both come through here, so for the same address and token they open the same string
    /// (AetherEngine#551).
    func route(for source: OfferedSource) -> PlaybackRoute?
    /// The route the load plays, opened now. A backend that hands out a stream only once a session
    /// starts opens it here, so nothing but the load may call this: an offer, a prefetch and a warm
    /// stay on `route(for:)`, which such a backend answers with nil. Throws
    /// `RouteOpenError.noRoute` when the source offers nothing this app can open.
    func openRoute(for source: OfferedSource, options: RouteOpenOptions) async throws -> PlaybackRoute
    /// The transcode a source offers, built now, whatever its play verdict. The codec probe and a
    /// download at a capped rung read it. nil without a transcode or before the address proof.
    func transcodeURL(for source: OfferedSource) -> URL?
    /// Returns once a route built now may carry credentials, the same wait a request makes. Throws
    /// what such a request would throw when the address never proves itself. A launch from a kept
    /// offer sends no request of its own, so it waits here before it gives up on a nil route.
    func awaitRouteProof() async throws
    /// Sodalite#244: the pre-rolls the server's intro providers (Local Intros plugin) pick for this item.
    func getIntros(itemID: String, userID: String) async throws -> [MediaItem]
    /// The sentence the player leaves with when the server refused `route`'s stream with HTTP
    /// `status` for a reason no retry changes (a paywall on remote playback). nil keeps the ordinary
    /// error path.
    func notice(forRefusal status: Int, of route: PlaybackRoute) -> String?
}

extension MediaPlaybackBackend {
    var subtitleDownloadNeedsNewSession: Bool { false }
    var burnsInSubtitleWithoutSidecar: Bool { false }

    /// The sync route, waiting for the address proof when it is not there yet. A launch from a
    /// prefetched offer sends no request, so nothing else would wait for it. A return from the
    /// background resets the proof, and the route stays nil until the next resolve (transcodes and
    /// tuner files are built from the verified address only). The wait throws what a request to the
    /// address would throw, so an address that never proves itself fails the way a fresh launch does.
    /// For the same address and token this is the string the warm built (AetherEngine#551).
    func openRoute(for source: OfferedSource, options: RouteOpenOptions) async throws -> PlaybackRoute {
        if let route = route(for: source) { return route }
        guard source.recipe.method != nil else { throw RouteOpenError.noRoute }
        try await awaitRouteProof()
        guard let route = route(for: source) else { throw RouteOpenError.noRoute }
        return route
    }

    func getIntros(itemID: String, userID: String) async throws -> [MediaItem] { [] }

    func notice(forRefusal status: Int, of route: PlaybackRoute) -> String? { nil }
}

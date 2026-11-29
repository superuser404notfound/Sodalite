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
    func searchRemoteSubtitles(itemID: String, language: String) async throws -> [RemoteSubtitleCandidate]
    /// Server downloads `subtitleID` and attaches it to `itemID` as an external stream.
    func downloadRemoteSubtitle(itemID: String, subtitleID: String) async throws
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
    /// The transcode a source offers, built now, whatever its play verdict. The codec probe and a
    /// download at a capped rung read it. nil without a transcode or before the address proof.
    func transcodeURL(for source: OfferedSource) -> URL?
    /// Returns once a route built now may carry credentials, the same wait a request makes. Throws
    /// what such a request would throw when the address never proves itself. A launch from a kept
    /// offer sends no request of its own, so it waits here before it gives up on a nil route.
    func awaitRouteProof() async throws
    /// Sodalite#244: the pre-rolls the server's intro providers (Local Intros plugin) pick for this item.
    func getIntros(itemID: String, userID: String) async throws -> [MediaItem]
}

extension MediaPlaybackBackend {
    func getIntros(itemID: String, userID: String) async throws -> [MediaItem] { [] }
}

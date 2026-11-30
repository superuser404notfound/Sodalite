import Foundation

/// Silo behind `MediaBackend`, speaking Silo's own `/api/v2`. Sign-in, profiles and PINs are here;
/// the catalog, Home and playback land in later steps of Plan 4, and until then those services
/// answer with `BackendFeatureUnavailable` instead of anything that could pass for content.
@MainActor
final class SiloBackend: MediaBackend {
    let client: SiloClient
    let library: LibraryBackend
    let items: ItemsBackend
    let playback: MediaPlaybackBackend
    let auth: AuthBackend

    init(client: SiloClient, serverID: String) {
        self.client = client
        self.library = SiloPendingLibrary()
        self.items = SiloPendingItems()
        self.playback = SiloPendingPlayback(client: client)
        self.auth = SiloAuthService(client: client, serverID: serverID)
    }

    var kind: BackendKind { .silo }
    var connection: any BackendConnection { client }
    var capabilities: BackendCapabilities { SiloCapabilities.value }
    var liveTV: LiveTVBackend? { nil }
    var music: MusicBackend? { nil }
    var themeSongs: ThemeSongBackend? { nil }
    var baseURL: URL? { client.baseURL }

    /// Silo's images are presigned links, so an image request carries no credential at all.
    func imageAuthorization() -> ImageAuthorization? { nil }

    func artworkURL(_ ref: ArtworkRef, maxWidth: Int?, maxHeight: Int?) -> URL? {
        Self.resolve(ref, base: client.baseURL)
    }

    func playerArtworkURL(_ ref: ArtworkRef, maxWidth: Int, quality: Int, allowsTagless: Bool) -> URL? {
        Self.resolve(ref, base: client.baseURL)
    }

    /// Only finished links exist on Silo. A relative one (a profile avatar) is anchored on the
    /// server's address.
    static func resolve(_ ref: ArtworkRef, base: URL?) -> URL? {
        guard case .url(let url, _) = ref else { return nil }
        if url.scheme != nil { return url }
        guard let base else { return nil }
        return URL(string: url.relativeString, relativeTo: base)?.absoluteURL
    }
}

// MARK: - Not yet on Silo

private final class SiloPendingLibrary: LibraryBackend {
    func getLibraries(userID: String) async throws -> [MediaLibrary] { throw BackendFeatureUnavailable() }
    func getItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> { throw BackendFeatureUnavailable() }
    func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> Page<MediaItem> { throw BackendFeatureUnavailable() }
    func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> Page<MediaItem> { throw BackendFeatureUnavailable() }
    func getLatestMedia(userID: String, parentID: String?, kinds: [MediaKind]?, limit: Int) async throws -> [MediaItem] { throw BackendFeatureUnavailable() }
    func getGenres(userID: String) async throws -> [NamedItem] { throw BackendFeatureUnavailable() }
}

private final class SiloPendingItems: ItemsBackend {
    func getCollectionItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> { throw BackendFeatureUnavailable() }
    func findByProviderIDs(userID: String, tmdbID: Int?, tvdbID: Int?, imdbID: String?, kinds: [MediaKind], searchTerm: String?) async throws -> MediaItem? { throw BackendFeatureUnavailable() }
    func getItemDetail(userID: String, itemID: String) async throws -> MediaItem { throw BackendFeatureUnavailable() }
    func getLocalTrailers(userID: String, itemID: String) async throws -> [MediaItem] { throw BackendFeatureUnavailable() }
    func getSpecialFeatures(userID: String, itemID: String) async throws -> [MediaItem] { throw BackendFeatureUnavailable() }
    func getSeasons(seriesID: String, userID: String) async throws -> Page<MediaItem> { throw BackendFeatureUnavailable() }
    func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> Page<MediaItem> { throw BackendFeatureUnavailable() }
    func getSimilarItems(itemID: String, userID: String, limit: Int) async throws -> Page<MediaItem> { throw BackendFeatureUnavailable() }
    func getPlaylistItems(playlistID: String, userID: String, startIndex: Int, limit: Int) async throws -> Page<MediaItem> { throw BackendFeatureUnavailable() }
    func setFavorite(userID: String, itemID: String, isFavorite: Bool) async throws { throw BackendFeatureUnavailable() }
    func setPlayed(userID: String, itemID: String, isPlayed: Bool) async throws { throw BackendFeatureUnavailable() }
    func setRating(userID: String, itemID: String, rating: Double?) async throws { throw BackendFeatureUnavailable() }
    func clearPlaybackPosition(userID: String, itemID: String) async throws { throw BackendFeatureUnavailable() }
    func findByTmdbID(userID: String, tmdbID: Int, searchTerm: String?) async throws -> MediaItem? { throw BackendFeatureUnavailable() }
    func searchPersons(userID: String, name: String, limit: Int) async throws -> [MediaItem] { throw BackendFeatureUnavailable() }
    func deleteItem(itemID: String) async throws { throw BackendFeatureUnavailable() }
}

private final class SiloPendingPlayback: MediaPlaybackBackend {
    private let client: SiloClient

    init(client: SiloClient) {
        self.client = client
    }

    var baseURL: URL? { client.baseURL }

    func getSeasons(seriesID: String, userID: String) async throws -> [MediaItem] { throw BackendFeatureUnavailable() }
    func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> [MediaItem] { throw BackendFeatureUnavailable() }
    func reportStart(_ event: PlaybackEvent) async throws { throw BackendFeatureUnavailable() }
    func reportProgress(_ event: PlaybackEvent) async throws { throw BackendFeatureUnavailable() }
    func reportStop(_ event: PlaybackEvent) async throws { throw BackendFeatureUnavailable() }
    func stopTranscode(_ session: PlaybackSessionHandle) async throws {}
    func offer(_ request: PlaybackRequest) async throws -> PlaybackOffer { throw BackendFeatureUnavailable() }
    func getEpisodeSegments(itemID: String) async throws -> SkipSegments { throw BackendFeatureUnavailable() }
    func streamURL(itemID: String, versionID: String, container: String?, isStatic: Bool) -> URL? { nil }
    func audioStreamURL(itemID: String, versionID: String, container: String?) -> URL? { nil }
    func subtitleURL(itemID: String, versionID: String, track: MediaTrack, format: String) -> URL? { nil }
    func trickplayTileURL(itemID: String, width: Int, tileIndex: Int) -> URL? { nil }
    func searchRemoteSubtitles(itemID: String, language: String) async throws -> [RemoteSubtitleCandidate] { throw BackendFeatureUnavailable() }
    func downloadRemoteSubtitle(itemID: String, subtitleID: String) async throws { throw BackendFeatureUnavailable() }
    func deleteSubtitle(itemID: String, index: Int) async throws { throw BackendFeatureUnavailable() }
    func transcodeURL(relativePath: String) -> URL? { nil }
    func route(for source: OfferedSource) -> PlaybackRoute? { nil }
    func transcodeURL(for source: OfferedSource) -> URL? { nil }
    func awaitRouteProof() async throws { _ = try await client.admittedBaseURL() }
}

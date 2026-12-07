import Foundation

/// A Plex Media Server behind `MediaBackend`. The client core, the identity probe and the
/// capabilities are real; every service is a stub that says "not offered yet" until its task fills it.
@MainActor
final class PlexBackend: MediaBackend {
    let client: PlexClient
    let serverID: String
    let library: LibraryBackend = PlexLibraryStub()
    let items: ItemsBackend = PlexItemsStub()
    let playback: MediaPlaybackBackend
    let auth: AuthBackend = PlexAuthStub()

    init(client: PlexClient, serverID: String) {
        self.client = client
        self.serverID = serverID
        self.playback = PlexPlaybackStub(client: client)
    }

    var kind: BackendKind { .plex }
    var connection: any BackendConnection { client }
    var capabilities: BackendCapabilities { PlexCapabilities.value }
    var liveTV: LiveTVBackend? { nil }
    var music: MusicBackend? { nil }
    var themeSongs: ThemeSongBackend? { nil }
    var baseURL: URL? { client.baseURL }

    func imageAuthorization() -> ImageAuthorization? { nil }
    func artworkURL(_ ref: ArtworkRef, maxWidth: Int?, maxHeight: Int?) -> URL? { nil }
    func playerArtworkURL(_ ref: ArtworkRef, maxWidth: Int, quality: Int, allowsTagless: Bool) -> URL? { nil }
}

nonisolated struct PlexLibraryStub: LibraryBackend {
    func getLibraries(userID: String) async throws -> [MediaLibrary] { throw BackendFeatureUnavailable() }
    func getItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> { throw BackendFeatureUnavailable() }
    func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> Page<MediaItem> { throw BackendFeatureUnavailable() }
    func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> Page<MediaItem> { throw BackendFeatureUnavailable() }
    func getLatestMedia(userID: String, parentID: String?, kinds: [MediaKind]?, limit: Int) async throws -> [MediaItem] { throw BackendFeatureUnavailable() }
    func getGenres(userID: String) async throws -> [NamedItem] { throw BackendFeatureUnavailable() }
}

nonisolated struct PlexItemsStub: ItemsBackend {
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

nonisolated struct PlexAuthStub: AuthBackend {
    func login(username: String, password: String) async throws -> SignedInUser { throw BackendFeatureUnavailable() }
    func initiateQuickConnect() async throws -> QuickConnectCode { throw BackendFeatureUnavailable() }
    func checkQuickConnect(secret: String) async throws -> Bool { throw BackendFeatureUnavailable() }
    func authenticateWithQuickConnect(secret: String) async throws -> SignedInUser { throw BackendFeatureUnavailable() }
    func getPublicUsers() async throws -> [UserProfile] { throw BackendFeatureUnavailable() }
    func getCurrentUser(userID: String) async throws -> UserProfile { throw BackendFeatureUnavailable() }
    func getAllUserIDs(candidateIDs: [String]) async throws -> [String] { throw BackendFeatureUnavailable() }
    func revokeCurrentSession() async throws { throw BackendFeatureUnavailable() }
}

@MainActor
final class PlexPlaybackStub: MediaPlaybackBackend {
    let client: PlexClient
    init(client: PlexClient) { self.client = client }

    var baseURL: URL? { client.baseURL }
    func offer(_ request: PlaybackRequest) async throws -> PlaybackOffer { throw BackendFeatureUnavailable() }
    func getEpisodeSegments(itemID: String) async throws -> SkipSegments { throw BackendFeatureUnavailable() }
    func streamURL(itemID: String, versionID: String, container: String?, isStatic: Bool) -> URL? { nil }
    func audioStreamURL(itemID: String, versionID: String, container: String?) -> URL? { nil }
    func subtitleURL(itemID: String, versionID: String, track: MediaTrack, format: String) -> URL? { nil }
    func trickplayTileURL(itemID: String, width: Int, tileIndex: Int) -> URL? { nil }
    func searchRemoteSubtitles(itemID: String, versionID: String, language: String) async throws -> [RemoteSubtitleCandidate] { throw BackendFeatureUnavailable() }
    func downloadRemoteSubtitle(itemID: String, versionID: String, candidate: RemoteSubtitleCandidate) async throws -> MediaTrack? { throw BackendFeatureUnavailable() }
    func deleteSubtitle(itemID: String, index: Int) async throws { throw BackendFeatureUnavailable() }
    func transcodeURL(relativePath: String) -> URL? { nil }
    func route(for source: OfferedSource) -> PlaybackRoute? { nil }
    func openRoute(for source: OfferedSource, options: RouteOpenOptions) async throws -> PlaybackRoute { throw BackendFeatureUnavailable() }
    func transcodeURL(for source: OfferedSource) -> URL? { nil }
    func awaitRouteProof() async throws { _ = try await client.admittedBaseURL() }
    func getSeasons(seriesID: String, userID: String) async throws -> [MediaItem] { throw BackendFeatureUnavailable() }
    func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> [MediaItem] { throw BackendFeatureUnavailable() }
    func reportStart(_ event: PlaybackEvent) async throws { throw BackendFeatureUnavailable() }
    func reportProgress(_ event: PlaybackEvent) async throws { throw BackendFeatureUnavailable() }
    func reportStop(_ event: PlaybackEvent) async throws { throw BackendFeatureUnavailable() }
    func stopTranscode(_ session: PlaybackSessionHandle) async throws {}
}

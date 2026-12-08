import Foundation

/// A Plex Media Server behind `MediaBackend`: libraries, grids, search, Home's rows, detail pages
/// and artwork. Playback and the viewer's writes are stubs that say "not offered yet" until their
/// tasks fill them.
@MainActor
final class PlexBackend: MediaBackend {
    let client: PlexClient
    let serverID: String
    let library: LibraryBackend
    let items: ItemsBackend
    let playback: MediaPlaybackBackend
    let auth: AuthBackend = PlexAuthStub()

    init(client: PlexClient, serverID: String) {
        self.client = client
        self.serverID = serverID
        let catalog = PlexCatalog(client: client, serverID: serverID)
        self.library = PlexLibraryService(catalog: catalog)
        self.items = PlexItemService(catalog: catalog)
        self.playback = PlexPlaybackStub(client: client)
    }

    var kind: BackendKind { .plex }
    var connection: any BackendConnection { client }
    var capabilities: BackendCapabilities { PlexCapabilities.value }
    var liveTV: LiveTVBackend? { nil }
    var music: MusicBackend? { nil }
    var themeSongs: ThemeSongBackend? { nil }
    var baseURL: URL? { client.baseURL }

    /// The token rides in each image URL's query instead (`PlexArtworkResolver`).
    func imageAuthorization() -> ImageAuthorization? { nil }

    /// Built from the proved address and the token of this moment, so a picture never goes to an
    /// address that has not shown it is this server.
    func artworkURL(_ ref: ArtworkRef, maxWidth: Int?, maxHeight: Int?) -> URL? {
        PlexArtworkResolver.url(for: ref, base: client.verifiedBaseURL, token: client.verifiedAccessToken,
                                maxWidth: maxWidth, maxHeight: maxHeight)
    }

    func playerArtworkURL(_ ref: ArtworkRef, maxWidth: Int, quality: Int, allowsTagless: Bool) -> URL? {
        PlexArtworkResolver.url(for: ref, base: client.verifiedBaseURL, token: client.verifiedAccessToken,
                                maxWidth: maxWidth, maxHeight: nil)
    }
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

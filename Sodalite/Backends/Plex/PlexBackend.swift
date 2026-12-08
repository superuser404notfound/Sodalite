import Foundation

/// A Plex Media Server behind `MediaBackend`: libraries, grids, search, Home's rows, detail pages
/// artwork, the viewer's writes, music, the metadata editor, Live TV, and direct play with its reports.
/// Sign-in goes through plex.tv (`PlexAccountClient`), not through `auth`; `auth` only checks the
/// session a profile holds.
@MainActor
final class PlexBackend: MediaBackend {
    let client: PlexClient
    let serverID: String
    let library: LibraryBackend
    let items: ItemsBackend
    let playbackService: PlexPlaybackService
    var playback: MediaPlaybackBackend { playbackService }
    let auth: AuthBackend
    let downloadAccess: PlexDownloadAccess
    let musicService: PlexMusicService
    let metadataService: PlexMetadataService
    let liveService: PlexLiveTVService

    init(client: PlexClient, serverID: String) {
        self.client = client
        self.serverID = serverID
        self.downloadAccess = PlexDownloadAccess(client: client)
        self.auth = PlexSessionAuth(client: client)
        let catalog = PlexCatalog(client: client, serverID: serverID)
        let library = PlexLibraryService(catalog: catalog)
        self.library = library
        self.musicService = PlexMusicService(client: client, library: library)
        let items = PlexItemService(catalog: catalog)
        self.items = items
        self.metadataService = PlexMetadataService(client: client)
        metadataService.onWrite = { [weak items] id in items?.forgetDetail(id) }
        let playbackService = PlexPlaybackService(client: client, items: items)
        self.playbackService = playbackService
        self.liveService = PlexLiveTVService(client: client, ledger: playbackService.ledger)
    }

    var kind: BackendKind { .plex }
    var connection: any BackendConnection { client }
    var capabilities: BackendCapabilities { PlexCapabilities.value }
    /// Always there: a server without a DVR, or a profile it refuses Live TV, lists no channel, and
    /// the tab's probe hides it.
    var liveTV: LiveTVBackend? { liveService }
    var music: MusicBackend? { musicService }
    var themeSongs: ThemeSongBackend? { nil }
    /// Offered only where the profile may edit (`canEditMetadata`, the server owner's own profile).
    var metadata: MetadataBackend? { metadataService }
    var baseURL: URL? { client.baseURL }
    /// `allowSync` of the profile's last root read; a share without downloads shows the action and
    /// answers with the same text as Jellyfin's 403.
    var downloadAvailability: DownloadAvailability { downloadAccess.availability }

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

/// What `AuthBackend` means on a Plex Media Server. Signing in is plex.tv's (`PlexAccountClient`),
/// and the server keeps no user table a client may read, so only the session check is real: one
/// small request with the profile's server token, which the server answers or refuses. The profile
/// itself is the remembered one (`PlexClient.rememberedProfile`), since its name and picture are
/// plex.tv's.
@MainActor
final class PlexSessionAuth: AuthBackend {
    let client: PlexClient

    init(client: PlexClient) {
        self.client = client
    }

    func getCurrentUser(userID: String) async throws -> UserProfile {
        // A refusal comes back as a 401 after the client fetched the server token again (spec 3).
        try await client.send(PlexRequest("/library/sections", query: [
            URLQueryItem(name: "X-Plex-Container-Start", value: "0"),
            URLQueryItem(name: "X-Plex-Container-Size", value: "0"),
        ]))
        guard let profile = client.rememberedProfile?(userID) else {
            throw APIError.httpError(statusCode: 404, data: nil)
        }
        return profile
    }

    /// plex.tv owns who exists; the picker re-reads the Home on entry. Nothing here is stale.
    func getAllUserIDs(candidateIDs: [String]) async throws -> [String] { candidateIDs }

    func login(username: String, password: String) async throws -> SignedInUser { throw BackendFeatureUnavailable() }
    func initiateQuickConnect() async throws -> QuickConnectCode { throw BackendFeatureUnavailable() }
    func checkQuickConnect(secret: String) async throws -> Bool { throw BackendFeatureUnavailable() }
    func authenticateWithQuickConnect(secret: String) async throws -> SignedInUser { throw BackendFeatureUnavailable() }
    func getPublicUsers() async throws -> [UserProfile] { throw BackendFeatureUnavailable() }
    func revokeCurrentSession() async throws { throw BackendFeatureUnavailable() }
}

import Foundation

/// A Plex Media Server behind `MediaBackend`: libraries, grids, search, Home's rows, detail pages
/// artwork, the viewer's writes and direct play with its reports. Sign-in goes through plex.tv
/// (`PlexAccountClient`), not through `auth`.
@MainActor
final class PlexBackend: MediaBackend {
    let client: PlexClient
    let serverID: String
    let library: LibraryBackend
    let items: ItemsBackend
    let playbackService: PlexPlaybackService
    var playback: MediaPlaybackBackend { playbackService }
    let auth: AuthBackend = PlexAuthStub()

    init(client: PlexClient, serverID: String) {
        self.client = client
        self.serverID = serverID
        let catalog = PlexCatalog(client: client, serverID: serverID)
        self.library = PlexLibraryService(catalog: catalog)
        let items = PlexItemService(catalog: catalog)
        self.items = items
        self.playbackService = PlexPlaybackService(client: client, items: items)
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

import Foundation

/// Silo behind `MediaBackend`, speaking Silo's own `/api/v2`: sign-in, profiles, PINs, the catalog,
/// the detail pages, Home's rows, the viewer's writes and playback over protocol v3.
@MainActor
final class SiloBackend: MediaBackend {
    let client: SiloClient
    let library: LibraryBackend
    let items: ItemsBackend
    let playback: MediaPlaybackBackend
    let auth: AuthBackend
    /// The playback service with its Silo face: the bound reporter the container hands out.
    let playbackService: SiloPlaybackService

    init(client: SiloClient, serverID: String) {
        self.client = client
        let catalog = SiloCatalog(client: client)
        let userState = SiloUserStateService(client: client)
        let watchStore = SiloWatchStore(client: client)
        self.library = SiloLibraryService(catalog: catalog, userState: userState)
        self.items = SiloItemService(catalog: catalog, userState: userState, watchStore: watchStore)
        let playback = SiloPlaybackService(client: client, watchStore: watchStore)
        self.playbackService = playback
        self.playback = playback
        self.liveTV = SiloLiveTVService(client: client, sessions: playback.liveSessions) { refresh in
            try await playback.currentInstallation(refresh: refresh)
        }
        self.auth = SiloAuthService(client: client, serverID: serverID)
        self.themeSongs = SiloThemeSongService(client: client)
        self.metadata = SiloMetadataService(client: client)
        self.downloadAccess = SiloDownloadAccess(client: client)
    }

    /// What `capabilities/downloads` last said, per profile.
    let downloadAccess: SiloDownloadAccess
    var downloadAvailability: DownloadAvailability { downloadAccess.availability(profileID: client.profileID) }

    var kind: BackendKind { .silo }
    var connection: any BackendConnection { client }
    var capabilities: BackendCapabilities { SiloCapabilities.value }
    let liveTV: LiveTVBackend?
    var music: MusicBackend? { nil }
    let themeSongs: ThemeSongBackend?
    let metadata: MetadataBackend?
    var baseURL: URL? { client.baseURL }

    /// Silo's images are presigned links, so an image request carries no credential at all.
    func imageAuthorization() -> ImageAuthorization? { nil }

    /// The link as Silo sent it, already sized by the request's `image_size`. A root-relative one
    /// is anchored on the address only once that address proved itself, since the signature is a
    /// credential of its own.
    func artworkURL(_ ref: ArtworkRef, maxWidth: Int?, maxHeight: Int?) -> URL? {
        SiloArtworkResolver.resolve(ref, base: client.verifiedBaseURL)
    }

    func playerArtworkURL(_ ref: ArtworkRef, maxWidth: Int, quality: Int, allowsTagless: Bool) -> URL? {
        SiloArtworkResolver.resolve(ref, base: client.verifiedBaseURL)
    }
}

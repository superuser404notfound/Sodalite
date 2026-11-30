import Foundation

/// Silo behind `MediaBackend`, speaking Silo's own `/api/v2`. Sign-in, profiles, PINs, the catalog,
/// the detail pages, Home's rows and the viewer's writes are here; playback lands in a later step
/// of Plan 4, and until then it answers with `BackendFeatureUnavailable` instead of anything that
/// could pass for content.
@MainActor
final class SiloBackend: MediaBackend {
    let client: SiloClient
    let library: LibraryBackend
    let items: ItemsBackend
    let playback: MediaPlaybackBackend
    let auth: AuthBackend

    init(client: SiloClient, serverID: String) {
        self.client = client
        let catalog = SiloCatalog(client: client)
        let userState = SiloUserStateService(client: client)
        self.library = SiloLibraryService(catalog: catalog, userState: userState)
        self.items = SiloItemService(catalog: catalog, userState: userState)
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

// MARK: - Not yet on Silo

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

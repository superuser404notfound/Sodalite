import Foundation

/// One server's API as the app sees it. It holds the services a session reads through, plus what
/// the server can do. Each service protocol lives in `Domain/Backend/` and speaks only Domain and
/// Foundation types.
@MainActor
protocol MediaBackend: AnyObject {
    var kind: BackendKind { get }
    /// The address, token and route gate this backend's requests go out with.
    var connection: any BackendConnection { get }
    var capabilities: BackendCapabilities { get }
    var library: LibraryBackend { get }
    var items: ItemsBackend { get }
    var playback: MediaPlaybackBackend { get }
    /// nil for a backend without Live TV. A reader falls back to what it does when the server has none.
    var liveTV: LiveTVBackend? { get }
    /// nil for a backend without music. A reader falls back to what it does when the server has none.
    var music: MusicBackend? { get }
    var auth: AuthBackend { get }
    /// nil for a backend without theme songs; a detail page then plays none.
    var themeSongs: ThemeSongBackend? { get }
    /// nil for a backend that cannot correct metadata; the detail page then offers no editor.
    var metadata: MetadataBackend? { get }
    var baseURL: URL? { get }
    /// What an image request to this server may carry, nil while the address has not proved
    /// itself or there is no token.
    func imageAuthorization() -> ImageAuthorization?
    /// The URL of an image on this server, built from the address and token as they stand now.
    /// nil while the server has no address.
    func artworkURL(_ ref: ArtworkRef, maxWidth: Int?, maxHeight: Int?) -> URL?
    /// The player's own artwork, in its quality, without a token, on the playback address as
    /// written. The player always asked for these strings, so they stay apart from `artworkURL`. nil
    /// for a reference without a tag, unless `allowsTagless`, which the Now Playing series poster uses.
    func playerArtworkURL(_ ref: ArtworkRef, maxWidth: Int, quality: Int, allowsTagless: Bool) -> URL?
    /// Whether the signed-in account is offered downloads, as last read. A backend whose server
    /// answers a refusal only on the download itself says `offered`.
    var downloadAvailability: DownloadAvailability { get }
}

extension MediaBackend {
    var downloadAvailability: DownloadAvailability { .offered }
    var metadata: MetadataBackend? { nil }
}

/// The credential an image request carries, as a header.
nonisolated struct ImageAuthorization: Sendable {
    let baseURL: URL
    let headerName: String
    let token: String
}

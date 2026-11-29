import Foundation

/// One server's API as the app sees it. It holds the services a session reads through, plus what
/// the server can do. The service protocols still carry Jellyfin names until the item model is
/// neutral, and then they are renamed together with the model they return.
@MainActor
protocol MediaBackend: AnyObject {
    var kind: BackendKind { get }
    var capabilities: BackendCapabilities { get }
    var library: JellyfinLibraryServiceProtocol { get }
    var items: JellyfinItemServiceProtocol { get }
    var playback: JellyfinPlaybackServiceProtocol { get }
    /// nil for a backend without Live TV. A reader falls back to what it does when the server has none.
    var liveTV: JellyfinLiveTvServiceProtocol? { get }
    /// nil for a backend without music. A reader falls back to what it does when the server has none.
    var music: JellyfinMusicServiceProtocol? { get }
    var auth: JellyfinAuthServiceProtocol { get }
    /// nil for a backend without theme songs; a detail page then plays none.
    var themeSongs: JellyfinThemeSongServiceProtocol? { get }
    var baseURL: URL? { get }
    /// What an image request to this server may carry, nil while the address has not proved
    /// itself or there is no token.
    func imageAuthorization() -> ImageAuthorization?
    /// The URL of an image on this server, built from the address and token as they stand now.
    /// nil while the server has no address.
    func artworkURL(_ ref: ArtworkRef, maxWidth: Int?, maxHeight: Int?) -> URL?
}

/// The credential an image request carries, as a header.
nonisolated struct ImageAuthorization: Sendable {
    let baseURL: URL
    let headerName: String
    let token: String
}

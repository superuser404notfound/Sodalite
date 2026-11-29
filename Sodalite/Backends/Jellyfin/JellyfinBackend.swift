import Foundation

/// Jellyfin and Emby behind `MediaBackend`. Every service reads the one client at call time, so
/// whatever writes its address, token or kind (the route resolve, a sign-in) is seen at once.
@MainActor
final class JellyfinBackend: MediaBackend {
    /// Internal so the App's route and session code can reach it through `ServerSession.jellyfinClient`.
    let client: JellyfinClient
    let library: LibraryBackend
    let items: ItemsBackend
    let playback: MediaPlaybackBackend
    let liveTV: LiveTVBackend?
    let music: MusicBackend?
    let auth: AuthBackend
    let themeSongs: ThemeSongBackend?

    /// The active session passes the container's own services, so identity checks such as
    /// `sessionBoundReportService` still recognise them.
    init(
        client: JellyfinClient,
        library: LibraryBackend? = nil,
        items: ItemsBackend? = nil,
        playback: MediaPlaybackBackend? = nil,
        liveTV: LiveTVBackend? = nil,
        music: MusicBackend? = nil,
        auth: AuthBackend? = nil
    ) {
        self.client = client
        let library = library ?? JellyfinLibraryService(client: client)
        self.library = library
        self.items = items ?? JellyfinItemService(client: client)
        self.playback = playback ?? JellyfinPlaybackService(client: client)
        self.liveTV = liveTV ?? JellyfinLiveTvService(client: client)
        self.music = music ?? JellyfinMusicService(client: client, libraryService: library)
        self.auth = auth ?? JellyfinAuthService(client: client)
        self.themeSongs = JellyfinThemeSongService(client: client)
    }

    var kind: BackendKind { client.serverKind.backend }

    /// Read off the client's kind each time, so a kind detected after the backend was built shows.
    var capabilities: BackendCapabilities { JellyfinCapabilities.for(client.serverKind) }

    var baseURL: URL? { client.baseURL }

    func imageAuthorization() -> ImageAuthorization? {
        guard let base = client.baseURL, let token = client.verifiedAccessToken, !token.isEmpty else { return nil }
        return ImageAuthorization(baseURL: base, headerName: "X-Emby-Token", token: token)
    }

    /// The address as set and the token only once that address proved itself, the pair the image
    /// service has always read.
    func artworkURL(_ ref: ArtworkRef, maxWidth: Int?, maxHeight: Int?) -> URL? {
        guard let base = client.baseURL else { return nil }
        return JellyfinArtworkResolver.url(for: ref, base: base, token: client.verifiedAccessToken,
                                           maxWidth: maxWidth, maxHeight: maxHeight)
    }

    /// Off the playback service's address, the one the player read these from before.
    func playerArtworkURL(_ ref: ArtworkRef, maxWidth: Int, quality: Int, allowsTagless: Bool) -> URL? {
        guard let base = playback.baseURL else { return nil }
        return JellyfinArtworkResolver.playerURL(for: ref, base: base.absoluteString, maxWidth: maxWidth,
                                                 quality: quality, allowsTagless: allowsTagless)
    }
}

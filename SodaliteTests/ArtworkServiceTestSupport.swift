import Foundation
@testable import Sodalite

/// A backend whose address and token come from closures read on every image, for tests that need
/// an artwork service but no session. `ArtworkURLTests` pins the real wiring through the registry.
@MainActor
final class ArtworkTestBackend: MediaBackend {
    private let inner = JellyfinBackend(client: JellyfinClient(httpClient: HTTPClient()))
    private let base: () -> URL?
    private let token: () -> String?

    init(base: @escaping () -> URL?, token: @escaping () -> String?) {
        self.base = base
        self.token = token
    }

    var kind: BackendKind { inner.kind }
    var connection: any BackendConnection { inner.connection }
    var capabilities: BackendCapabilities { inner.capabilities }
    var library: LibraryBackend { inner.library }
    var items: ItemsBackend { inner.items }
    var playback: MediaPlaybackBackend { inner.playback }
    var liveTV: LiveTVBackend? { inner.liveTV }
    var music: MusicBackend? { inner.music }
    var auth: AuthBackend { inner.auth }
    var themeSongs: ThemeSongBackend? { inner.themeSongs }
    var baseURL: URL? { base() }
    func imageAuthorization() -> ImageAuthorization? { nil }

    func artworkURL(_ ref: ArtworkRef, maxWidth: Int?, maxHeight: Int?) -> URL? {
        guard let base = base() else { return nil }
        return JellyfinArtworkResolver.url(for: ref, base: base, token: token(), maxWidth: maxWidth, maxHeight: maxHeight)
    }

    func playerArtworkURL(_ ref: ArtworkRef, maxWidth: Int, quality: Int, allowsTagless: Bool) -> URL? {
        guard let base = base() else { return nil }
        return JellyfinArtworkResolver.playerURL(for: ref, base: base.absoluteString, maxWidth: maxWidth,
                                                 quality: quality, allowsTagless: allowsTagless)
    }
}

extension ArtworkService {
    /// One server for every item.
    convenience init(baseURLProvider: @escaping () -> URL?, accessTokenProvider: @escaping () -> String? = { nil }) {
        let backend = ArtworkTestBackend(base: baseURLProvider, token: accessTokenProvider)
        self.init(backend: { _ in backend })
    }

    /// Address and token per server id; nil means the active one.
    convenience init(endpoint: @escaping (String?) -> (baseURL: URL, token: String?)?) {
        var backends: [String: ArtworkTestBackend] = [:]
        self.init(backend: { serverID in
            let key = serverID ?? ""
            if let known = backends[key] { return known }
            let made = ArtworkTestBackend(base: { endpoint(serverID)?.baseURL }, token: { endpoint(serverID)?.token })
            backends[key] = made
            return made
        })
    }
}

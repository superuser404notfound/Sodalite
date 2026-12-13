import Foundation

/// Builds the backend for a server a session talks to, picked by the record's `backend`. Emby is a
/// dialect of Jellyfin, carried by the client's `serverKind`.
@MainActor
enum BackendFactory {
    /// The connection is set up in the order the route gate needs. The gate is reset BEFORE the
    /// address is set, so the token cannot go to a LAN address the gate still counts as proved from
    /// before (audit NET-201).
    static func make(
        server: JellyfinServer,
        baseURL: URL?,
        httpClient: HTTPClientProtocol,
        routeGate: RouteGate?,
        token: String?
    ) -> any MediaBackend {
        let backend: any MediaBackend = switch server.backend {
        case .jellyfin:
            JellyfinBackend(client: JellyfinClient(httpClient: httpClient))
        case .silo:
            SiloBackend(client: SiloClient(httpClient: httpClient), serverID: server.id)
        case .plex:
            PlexBackend(client: PlexClient(httpClient: httpClient), serverID: server.id)
        }
        // Silo's client hands its refresh and profile tokens to the same hook.
        backend.connection.onAccessTokenSet = { LogSecrets.register($0) }
        routeGate?.reset()
        backend.connection.routeGate = routeGate
        backend.connection.baseURL = baseURL
        backend.connection.adopt(server)
        backend.connection.accessToken = token
        return backend
    }

    /// The same, for a session on an account with several profiles: the profile it speaks for and
    /// the tokens that keep the account signed in go in with the token.
    static func make(
        server: JellyfinServer,
        baseURL: URL?,
        httpClient: HTTPClientProtocol,
        routeGate: RouteGate?,
        token: String?,
        account: AccountCredentials?
    ) -> any MediaBackend {
        let backend = make(server: server, baseURL: baseURL, httpClient: httpClient, routeGate: routeGate, token: token)
        if let account { backend.connection.adoptAccount(account) }
        return backend
    }

    /// What a server's backend offers, read off its record, for a screen that lists servers no
    /// session talks to.
    static func capabilities(of server: JellyfinServer) -> BackendCapabilities {
        switch server.backend {
        case .jellyfin: JellyfinCapabilities.for(server.kind)
        case .silo: SiloCapabilities.value
        case .plex: PlexCapabilities.value
        }
    }

    /// An image on a server no session talks to yet, asked for without a token. A Plex profile's
    /// avatar is a public plex.tv link whose query is the picture's version, so it goes as it is and
    /// keeps that query in its cache key.
    static func anonymousArtworkURL(_ ref: ArtworkRef, baseURL: URL, maxWidth: Int?) -> URL? {
        if case .url(let url, _) = ref, PlexArtworkResolver.isPlexTVLink(url) { return url }
        if case .url = ref { return SiloArtworkResolver.resolve(ref, base: baseURL) }
        return JellyfinArtworkResolver.url(for: ref, base: baseURL, token: nil, maxWidth: maxWidth, maxHeight: nil)
    }
}

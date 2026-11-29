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
        switch server.backend {
        // Silo builds the Jellyfin backend until its own exists; no record names it yet.
        case .jellyfin, .silo:
            let backend = JellyfinBackend(client: JellyfinClient(httpClient: httpClient))
            backend.connection.onAccessTokenSet = { LogSecrets.register($0) }
            routeGate?.reset()
            backend.connection.routeGate = routeGate
            backend.connection.baseURL = baseURL
            backend.connection.adopt(server)
            backend.connection.accessToken = token
            return backend
        }
    }

    /// An image on a server no session talks to yet, asked for without a token. Every backend is
    /// Jellyfin today.
    static func anonymousArtworkURL(_ ref: ArtworkRef, baseURL: URL, maxWidth: Int?) -> URL? {
        JellyfinArtworkResolver.url(for: ref, base: baseURL, token: nil, maxWidth: maxWidth, maxHeight: nil)
    }
}

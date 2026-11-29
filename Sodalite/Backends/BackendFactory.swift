import Foundation

/// Builds the backend for a server a session talks to. Today that is always Jellyfin.
/// Emby is a dialect of it, carried by the client's `serverKind`.
@MainActor
enum BackendFactory {
    /// The client is set up in the order the route gate needs. The gate is reset BEFORE the address
    /// is set, so the token cannot go to a LAN address the gate still counts as proved from before
    /// (audit NET-201).
    static func make(
        server: JellyfinServer,
        baseURL: URL,
        httpClient: HTTPClientProtocol,
        routeGate: RouteGate?,
        token: String?
    ) -> any MediaBackend {
        let client = JellyfinClient(httpClient: httpClient)
        client.onAccessTokenSet = { LogSecrets.register($0) }
        routeGate?.reset()
        client.routeGate = routeGate
        client.baseURL = baseURL
        client.serverKind = server.kind
        client.accessToken = token
        return JellyfinBackend(client: client)
    }

    /// An image on a server no session talks to yet, asked for without a token. Every backend is
    /// Jellyfin today.
    static func anonymousArtworkURL(_ ref: ArtworkRef, baseURL: URL, maxWidth: Int?) -> URL? {
        JellyfinArtworkResolver.url(for: ref, base: baseURL, token: nil, maxWidth: maxWidth, maxHeight: nil)
    }
}

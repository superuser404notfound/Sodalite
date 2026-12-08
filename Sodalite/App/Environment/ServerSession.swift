import Foundation
import Observation

/// One server's live session, with the backend it talks through (Sodalite#85). The active session's
/// backend is the container's `liveBackend`; when that is rebuilt for another kind of server, the
/// registry builds a new active session around it.
@MainActor
@Observable
final class ServerSession {
    let backend: any MediaBackend
    let isActive: Bool
    private(set) var server: JellyfinServer?
    private(set) var userID: String
    /// A secondary's account as its server sees it, for the policy (Sodalite#202). nil until it has
    /// loaded, and always on the active session, whose user lives in `AppState`.
    private(set) var user: UserProfile?

    init(backend: any MediaBackend, isActive: Bool, server: JellyfinServer?, userID: String) {
        self.backend = backend
        self.isActive = isActive
        self.server = server
        self.userID = userID
    }

    /// The address, token and gate the route resolve, the registry and the download backend work
    /// through. App plumbing only; feature code goes through `backend`.
    var connection: any BackendConnection { backend.connection }

    /// A secondary session on its own connection over the shared HTTPClient, so the request
    /// limit stays one ceiling for every server.
    /// `routeGate` holds its token back from a LAN address until the route resolve has heard that
    /// address answer as this server (audit NET-201), so it starts unsettled.
    static func secondary(
        _ candidate: ParticipantCandidate,
        baseURL: URL,
        httpClient: HTTPClientProtocol,
        routeGate: RouteGate? = nil
    ) -> ServerSession {
        ServerSession(
            backend: BackendFactory.make(
                server: candidate.server, baseURL: baseURL, httpClient: httpClient,
                routeGate: routeGate, token: candidate.credential.token),
            isActive: false,
            server: candidate.server,
            userID: candidate.credential.userID
        )
    }

    var capabilities: BackendCapabilities { backend.capabilities }

    /// Loads `user` once; a server that is away gets asked again on the next refresh or route probe.
    func loadUserIfNeeded() async {
        guard !isActive, user == nil,
              let loaded = try? await backend.auth.getCurrentUser(userID: userID) else { return }
        user = loaded
    }

    /// The same server under a record the app rewrote (a Plex route winner or connection list).
    func adoptRecord(_ server: JellyfinServer) {
        self.server = server
        connection.adopt(server)
    }

    func updateActive(server: JellyfinServer?, userID: String) {
        self.server = server
        self.userID = userID
    }
}

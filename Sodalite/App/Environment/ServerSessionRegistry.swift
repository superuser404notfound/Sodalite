import Foundation
import Observation

/// Every server session the app holds at once: the active one plus, in a combined Home, up to
/// four more (Sodalite#85). Mode off leaves `participants == [active]`.
@MainActor
@Observable
final class ServerSessionRegistry {
    /// Replaced only when the live backend is rebuilt for another kind of server (`replaceActive`).
    private(set) var active: ServerSession
    private(set) var participants: [ServerSession]
    private(set) var participantsRevision: UInt64 = 0
    /// Bumped when a secondary moves to another address, which can turn an unreachable server into a
    /// reachable one without any participant changing.
    private(set) var routesRevision: UInt64 = 0

    @ObservationIgnored private let httpClient: HTTPClientProtocol
    @ObservationIgnored private var secondaries: [String: (session: ServerSession, credential: SessionCredential)] = [:]
    /// The credential each muted server refused. Keyed by credential, not just server, so signing
    /// in again brings the server back at once instead of at the next launch.
    @ObservationIgnored private var muted: [String: SessionCredential] = [:]
    @ObservationIgnored private var lastSignature: [String] = []
    /// Fires when a session joins, leaves, rotates its token or moves address: the container
    /// mirrors the secondaries to the Top Shelf off it (Sodalite#218).
    @ObservationIgnored var onSessionsChanged: (() -> Void)?
    /// Real transport: a secondary built from here on waits for its LAN address to prove itself
    /// before it sends its token (audit NET-201).
    @ObservationIgnored var verifiesServerIdentity = false
    /// Finishes a secondary the registry just built: the container hands an account session its
    /// profile and refresh token here, and listens for the tokens it renews.
    @ObservationIgnored var configureSecondary: ((ServerSession) -> Void)?

    init(activeBackend: any MediaBackend, httpClient: HTTPClientProtocol) {
        self.httpClient = httpClient
        let active = ServerSession(backend: activeBackend, isActive: true, server: nil, userID: "")
        self.active = active
        self.participants = [active]
    }

    /// The live backend was rebuilt for a server of another kind. The active session is rebuilt
    /// around it, with the identity it had, so `active.backend` is always the live one.
    func replaceActive(with backend: any MediaBackend) {
        guard backend !== active.backend else { return }
        let replacement = ServerSession(backend: backend, isActive: true, server: active.server, userID: active.userID)
        active = replacement
        participants = [replacement] + participants.filter { !$0.isActive }
        // The signature may read the same, but every reader of the old session must let go of it.
        lastSignature = []
        noteParticipantsChanged()
    }

    func apply(
        active activeIdentity: (server: JellyfinServer, userID: String)?,
        secondaries candidates: [ParticipantCandidate],
        baseURL: (JellyfinServer) -> URL
    ) {
        active.updateActive(server: activeIdentity?.server, userID: activeIdentity?.userID ?? "")
        let wanted = candidates.filter { muted[$0.server.id] != $0.credential }
        var next: [String: (session: ServerSession, credential: SessionCredential)] = [:]
        for candidate in wanted {
            // A changed address or name builds a fresh session, so its client and route follow.
            if let existing = secondaries[candidate.server.id], existing.credential == candidate.credential,
               let held = existing.session.server, Self.isSameSession(held, candidate.server) {
                if held != candidate.server { existing.session.adoptRecord(candidate.server) }
                next[candidate.server.id] = existing
            } else {
                let session = ServerSession.secondary(
                    candidate, baseURL: baseURL(candidate.server), httpClient: httpClient,
                    routeGate: verifiesServerIdentity ? RouteGate(isEnforced: true) : nil
                )
                configureSecondary?(session)
                next[candidate.server.id] = (session, candidate.credential)
            }
        }
        secondaries = next
        participants = [active] + wanted.compactMap { next[$0.server.id]?.session }
        noteParticipantsChanged()
    }

    /// A Plex record's slots and connection list are written by the app itself (the route pass's
    /// winner, plex.tv's refresh), and the connection adopts them in place. Rebuilding the session
    /// for those would throw away its proved route after every pass.
    private static func isSameSession(_ held: JellyfinServer, _ wanted: JellyfinServer) -> Bool {
        guard held != wanted else { return true }
        guard held.backend == .plex, wanted.backend == .plex else { return false }
        return held.id == wanted.id && held.name == wanted.name && held.version == wanted.version
            && held.kind == wanted.kind && held.owned == wanted.owned && held.sourceTitle == wanted.sourceTitle
    }

    /// A secondary that refused its token sits out until it has a new one; a re-auth prompt for a
    /// server nobody is looking at would be worse than its rows going missing.
    func mute(serverID: String) {
        guard let credential = secondaries[serverID]?.credential, muted[serverID] != credential else { return }
        muted[serverID] = credential
        LogTap.shared.note("[sessions] secondary \(serverID.prefix(8)) refused its token, left out until it signs in again")
        secondaries[serverID] = nil
        participants.removeAll { !$0.isActive && $0.server?.id == serverID }
        noteParticipantsChanged()
    }

    /// A secondary's account renewed its token: the session keeps its connection, and the next
    /// `apply` with the same profile sees the credential it already holds.
    func adoptRefreshedToken(_ token: String, serverID: String) {
        guard let existing = secondaries[serverID] else { return }
        secondaries[serverID] = (existing.session,
                                 SessionCredential(userID: existing.credential.userID, token: token))
        noteParticipantsChanged()
    }

    func session(forServerID serverID: String?) -> ServerSession {
        guard let serverID, serverID != active.server?.id else { return active }
        return secondaries[serverID]?.session ?? active
    }

    /// The session of a server that takes part right now, nil for one that left a combined setup.
    /// For a write that resolves its session late: `session(forServerID:)` would hand it to the
    /// active account instead (audit LTM-201).
    func resolve(serverID: String?) -> ServerSession? {
        guard let serverID, serverID != active.server?.id else { return active }
        return secondaries[serverID]?.session
    }

    func session(for item: MediaItem) -> ServerSession { session(forServerID: item.serverID) }

    /// The secondary session of a server, nil for the active one and for a server not taking part,
    /// where `session(forServerID:)` would fall back to the active one.
    func secondary(serverID: String) -> ServerSession? { secondaries[serverID]?.session }

    func updateRoute(_ url: URL, for session: ServerSession) {
        guard session.connection.baseURL != url else { return }
        session.connection.baseURL = url
        routesRevision &+= 1
        onSessionsChanged?()
    }

    /// The secondaries as the Top Shelf extension reads them, nil while no profile is active.
    var shelfParticipants: ShelfParticipants? {
        guard !active.userID.isEmpty else { return nil }
        let members = participants.filter { !$0.isActive }.compactMap { session -> ShelfParticipants.Member? in
            guard let server = session.server,
                  let url = session.connection.verifiedBaseURL,
                  let token = session.connection.accessToken
            else { return nil }
            // From the record, as the session mirror reads it, so both slots agree on the backend.
            return ShelfParticipants.Member(serverID: server.id, serverURL: url.absoluteString,
                                            userID: session.userID, accessToken: token,
                                            isEmby: server.kind == .emby ? true : nil,
                                            backend: server.backend == .jellyfin ? nil : server.backend.rawValue,
                                            deviceID: server.backend == .silo || server.backend == .plex
                                                ? JellyfinClient.getOrCreateDeviceID() : nil)
        }
        return ShelfParticipants(activeUserID: active.userID, secondaries: members)
    }

    private func noteParticipantsChanged() {
        let signature = participants.map { "\($0.server?.id ?? "")|\($0.userID)|\($0.connection.accessToken ?? "")" }
        guard signature != lastSignature else { return }
        lastSignature = signature
        participantsRevision &+= 1
        onSessionsChanged?()
    }
}

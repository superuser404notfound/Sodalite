import Foundation
import Testing
@testable import Sodalite

/// The live session's address, token and gate reach the app through `BackendConnection`, whatever
/// backend the active server needs, and `pointLive` is the one place that repoints them.
@Suite(.serialized)
@MainActor
struct BackendConnectionTests {
    /// Notes the gate epoch at every address write, so a test can tell whether the gate was reset
    /// before the address moved.
    final class RecordingConnection: BackendConnection {
        var baseURL: URL? {
            didSet { epochsAtAddressWrite.append(routeGate?.epoch) }
        }
        var accessToken: String?
        var routeGate: RouteGate?
        var onAccessTokenSet: ((String) -> Void)?
        private(set) var epochsAtAddressWrite: [UInt64?] = []
        private(set) var adopted: [JellyfinServer] = []

        var verifiedBaseURL: URL? {
            guard let baseURL, routeGate?.allows(baseURL) ?? true else { return nil }
            return baseURL
        }

        var verifiedAccessToken: String? { verifiedBaseURL == nil ? nil : accessToken }

        func admittedBaseURL() async throws -> URL {
            guard let baseURL else { throw APIError.invalidURL }
            return baseURL
        }

        func adopt(_ server: JellyfinServer) { adopted.append(server) }
    }

    /// A backend of another kind, with the Jellyfin services underneath so nothing else needs faking.
    final class OtherKindBackend: MediaBackend {
        private let inner = JellyfinBackend(client: JellyfinClient(httpClient: RecordingHTTPClient()))
        let recording = RecordingConnection()

        var kind: BackendKind { .silo }
        var connection: any BackendConnection { recording }
        var capabilities: BackendCapabilities { inner.capabilities }
        var library: LibraryBackend { inner.library }
        var items: ItemsBackend { inner.items }
        var playback: MediaPlaybackBackend { inner.playback }
        var liveTV: LiveTVBackend? { nil }
        var music: MusicBackend? { nil }
        var auth: AuthBackend { inner.auth }
        var themeSongs: ThemeSongBackend? { nil }
        var baseURL: URL? { recording.baseURL }
        func imageAuthorization() -> ImageAuthorization? { nil }
        func artworkURL(_ ref: ArtworkRef, maxWidth: Int?, maxHeight: Int?) -> URL? { nil }
        func playerArtworkURL(_ ref: ArtworkRef, maxWidth: Int, quality: Int, allowsTagless: Bool) -> URL? { nil }
    }

    private let jellyfinA = JellyfinServer(
        id: "srv-a", name: "A", internalURL: URL(string: "http://10.0.0.1:8096"), externalURL: nil)
    private let embyB = JellyfinServer(
        id: "srv-b", name: "B", internalURL: URL(string: "http://10.0.0.2:8096"), externalURL: nil, kind: .emby)
    private let otherC = JellyfinServer(
        id: "srv-c", name: "C", internalURL: URL(string: "http://10.0.0.3:8080"), externalURL: nil, backend: .silo)
    private let otherD = JellyfinServer(
        id: "srv-d", name: "D", internalURL: URL(string: "http://10.0.0.4:8080"), externalURL: nil, backend: .silo)

    /// A container whose factory hook counts its builds and hands out `OtherKindBackend` for any
    /// server that is not Jellyfin.
    private func makeContainer() -> (DependencyContainer, () -> [BackendKind]) {
        let container = DependencyContainer(
            keychainService: InMemoryKeychain(),
            httpClient: RecordingHTTPClient(),
            defaults: UserDefaults(suiteName: "backend-connection-\(UUID().uuidString)")!
        )
        var builds: [BackendKind] = []
        container.makeLiveBackend = { server, baseURL, httpClient, gate, token in
            builds.append(server.backend)
            guard server.backend != .jellyfin else {
                return BackendFactory.make(server: server, baseURL: baseURL, httpClient: httpClient,
                                           routeGate: gate, token: token)
            }
            let backend = OtherKindBackend()
            gate?.reset()
            backend.recording.routeGate = gate
            backend.recording.baseURL = baseURL
            backend.recording.adopt(server)
            backend.recording.accessToken = token
            return backend
        }
        return (container, { builds })
    }

    /// Makes `server` the active one, the state every session write is in when it calls `pointLive`.
    private func activate(_ server: JellyfinServer, in container: DependencyContainer) throws {
        try container.addServer(server)
        try container.keychainService.save(server.id, for: KeychainKeys.activeServerID)
    }

    @Test func pointLiveRebuildsBackendWhenKindChanges() throws {
        let (container, builds) = makeContainer()
        let first = container.liveBackend
        for server in [jellyfinA, embyB, otherC, otherD] { try container.addServer(server) }

        // Jellyfin to Jellyfin, and to Emby, its dialect: the same backend and client throughout.
        container.pointLive(at: jellyfinA, url: jellyfinA.url, token: "tok-a")
        container.pointLive(at: embyB, url: embyB.url, token: "tok-b")
        #expect(builds().isEmpty)
        #expect(container.liveBackend === first)
        #expect((container.liveBackend as? JellyfinBackend)?.client.serverKind == .emby)

        try activate(otherC, in: container)
        container.pointLive(at: otherC, url: otherC.url, token: "tok-c")
        #expect(builds() == [.silo])
        #expect(container.liveBackend.kind == .silo)
        #expect(container.liveConnection.baseURL == otherC.url)
        #expect(container.liveConnection.accessToken == "tok-c")

        // The same Silo server again repoints the connection without a build; another Silo server
        // gets a backend of its own, since a Silo backend keeps per-server state (final review F3).
        container.pointLive(at: otherC, url: otherC.url, token: "tok-c")
        #expect(builds() == [.silo])
        try activate(otherD, in: container)
        container.pointLive(at: otherD, url: otherD.url, token: "tok-d")
        #expect(builds() == [.silo, .silo])
        #expect(container.liveConnection.baseURL == otherD.url)
        #expect(container.liveConnection.accessToken == "tok-d")

        try activate(jellyfinA, in: container)
        container.pointLive(at: jellyfinA, url: jellyfinA.url, token: "tok-a")
        #expect(builds() == [.silo, .silo, .jellyfin])
        #expect(container.liveBackend is JellyfinBackend)
        #expect(container.liveConnection.accessToken == "tok-a")
    }

    /// A Plex backend holds the server id, so another Plex server gets a build of its own.
    @Test func pointLiveRebuildsForAnotherPlexServer() throws {
        let (container, builds) = makeContainer()
        let plexA = JellyfinServer(id: "plex-a", name: "PA", internalURL: nil,
                                   externalURL: URL(string: "https://a.example.org:32400"), backend: .plex)
        let plexB = JellyfinServer(id: "plex-b", name: "PB", internalURL: nil,
                                   externalURL: URL(string: "https://b.example.org:32400"), backend: .plex)
        for server in [plexA, plexB] { try container.addServer(server) }
        try activate(plexA, in: container)
        container.pointLive(at: plexA, url: plexA.url, token: "tok-a")
        container.pointLive(at: plexA, url: plexA.url, token: "tok-a")
        #expect(builds() == [.plex])
        try activate(plexB, in: container)
        container.pointLive(at: plexB, url: plexB.url, token: "tok-b")
        #expect(builds() == [.plex, .plex])
    }

    /// The token must not reach an address the gate still counts as proved from before, the rule
    /// `BackendFactory.make` follows too (audit NET-201).
    @Test func pointLiveResetsGateBeforeAddress() throws {
        let (container, _) = makeContainer()
        container.pointLive(at: otherC, url: otherC.url, token: "tok-c")
        let recording = try #require(container.liveBackend as? OtherKindBackend).recording
        let gate = try #require(recording.routeGate)
        let before = gate.epoch

        container.pointLive(at: otherD, url: otherD.url, token: "tok-d")

        // Another Silo server gets a backend of its own, on the same gate (final review F3).
        let atD = try #require(container.liveBackend as? OtherKindBackend).recording
        #expect(atD !== recording)
        #expect(atD.routeGate === gate)
        let atWrite = try #require(atD.epochsAtAddressWrite.last ?? nil)
        #expect(atWrite > before)
        #expect(atD.adopted.last == otherD)

        // The rebuild keeps the one live gate, so whoever waits on it keeps waiting on the right one.
        container.pointLive(at: jellyfinA, url: jellyfinA.url, token: "tok-a")
        #expect(container.liveConnection.routeGate === gate)
    }

    @Test func activeSessionWrapsLiveBackend() throws {
        let (container, _) = makeContainer()
        #expect(container.sessionRegistry.active.backend === container.liveBackend)

        container.pointLive(at: otherC, url: otherC.url, token: "tok-c")
        #expect(container.sessionRegistry.active.backend === container.liveBackend)
        #expect(container.sessionRegistry.participants.first === container.sessionRegistry.active)
        #expect(container.sessionRegistry.active.connection === container.liveConnection)

        container.pointLive(at: jellyfinA, url: jellyfinA.url, token: "tok-a")
        #expect(container.sessionRegistry.active.backend === container.liveBackend)
        #expect((container.jellyfinPlaybackService as AnyObject) === (container.liveBackend.playback as AnyObject))
    }

    /// The Top Shelf's participants slot names each server's backend from the record, as the
    /// session mirror does, not from what the client happens to be.
    @Test func participantMirrorReadsServerBackend() throws {
        let http = HTTPClient()
        let live = JellyfinClient(httpClient: http)
        let registry = ServerSessionRegistry(activeBackend: JellyfinBackend(client: live), httpClient: http)
        let credential = SessionCredential(userID: "u", token: "tok")
        registry.apply(
            active: (jellyfinA, "u-a"),
            secondaries: [
                ParticipantCandidate(server: embyB, credential: credential),
                ParticipantCandidate(server: otherC, credential: credential),
            ],
            baseURL: { $0.url })

        let members = try #require(registry.shelfParticipants).secondaries
        let emby = try #require(members.first { $0.serverID == embyB.id })
        let other = try #require(members.first { $0.serverID == otherC.id })
        #expect(emby.isEmby == true)
        #expect(emby.backend == nil)
        #expect(other.isEmby == nil)
        #expect(other.backend == BackendKind.silo.rawValue)
    }

    /// The picker path and a URL edit hand `pointLive` the token the live connection holds. When
    /// that is a rebuild for another server, the token is the previous server's and must stay behind.
    @Test func rebuildNeverCarriesAnotherServersToken() throws {
        let (container, _) = makeContainer()
        try activate(jellyfinA, in: container)
        container.pointLive(at: jellyfinA, url: jellyfinA.url, token: "tok-a")

        // The restore's picker path for a server that is not the active one.
        container.setClientBaseURL(try #require(otherC.url as URL?), server: otherC)
        #expect(container.liveBackend.kind == .silo)
        #expect(container.liveConnection.accessToken == nil)
        #expect(container.liveConnection.baseURL == otherC.url)

        // A session write for the server it just made active carries its own token.
        try activate(jellyfinA, in: container)
        container.pointLive(at: jellyfinA, url: jellyfinA.url, token: "tok-a")
        #expect(container.liveConnection.accessToken == "tok-a")
    }

    /// One rebuild per Silo server, not one per `pointLive`.
    @Test func siloRecordRebuildsOncePerServer() throws {
        let container = DependencyContainer(
            keychainService: InMemoryKeychain(),
            httpClient: RecordingHTTPClient(),
            defaults: UserDefaults(suiteName: "backend-connection-\(UUID().uuidString)")!
        )
        var builds = 0
        container.makeLiveBackend = { server, baseURL, httpClient, gate, token in
            builds += 1
            return BackendFactory.make(server: server, baseURL: baseURL, httpClient: httpClient,
                                       routeGate: gate, token: token)
        }
        let revision = container.sessionRegistry.participantsRevision

        container.pointLive(at: otherC, url: otherC.url, token: nil)
        let silo = container.liveBackend
        container.pointLive(at: otherC, url: otherC.url, token: nil)
        #expect(builds == 1)
        #expect(container.liveBackend === silo)
        #expect(container.sessionRegistry.participantsRevision == revision &+ 1)

        container.pointLive(at: otherD, url: otherD.url, token: nil)
        container.pointLive(at: otherD, url: otherD.url, token: nil)
        #expect(builds == 2)
        #expect(container.liveBackend !== silo)
        // The old backend talks for nobody.
        #expect(silo.connection.baseURL == nil)
    }

    /// Jellyfin, a Silo visit, Jellyfin again: the services the container built at launch still
    /// reach the backend that is live now, not the one the first rebuild cleared.
    @Test func servicesFollowLiveBackendAfterRebuild() async throws {
        let http = RecordingHTTPClient()
        let container = DependencyContainer(
            keychainService: InMemoryKeychain(),
            httpClient: http,
            defaults: UserDefaults(suiteName: "backend-connection-\(UUID().uuidString)")!
        )
        try activate(jellyfinA, in: container)
        container.pointLive(at: jellyfinA, url: jellyfinA.url, token: "tok-a")
        let original = container.liveBackend
        try activate(otherC, in: container)
        container.pointLive(at: otherC, url: otherC.url, token: "tok-c")
        try activate(jellyfinA, in: container)
        container.pointLive(at: jellyfinA, url: jellyfinA.url, token: "tok-a")
        #expect(container.liveBackend !== original)

        try await container.mediaDeletionService.deleteMovie(itemID: "movie-1", tmdbID: nil, cascadeToArrStack: false)

        let delete = try #require(http.sent.last { $0.path.contains("movie-1") })
        #expect(delete.baseURL == jellyfinA.url)
        #expect(delete.headers["Authorization"]?.contains("tok-a") == true)
        #expect((container.trakt.libraryService as AnyObject) === (container.activeLibrary as AnyObject))
        #expect((container.musicPlaybackCoordinator.playbackService as AnyObject)
                === (container.liveBackend.playback as AnyObject))
    }
}

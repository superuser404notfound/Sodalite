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

    @Test func pointLiveRebuildsBackendWhenKindChanges() throws {
        let (container, builds) = makeContainer()
        let first = container.liveBackend

        // Jellyfin to Jellyfin, and to Emby, its dialect: the same backend and client throughout.
        container.pointLive(at: jellyfinA, url: jellyfinA.url, token: "tok-a")
        container.pointLive(at: embyB, url: embyB.url, token: "tok-b")
        #expect(builds().isEmpty)
        #expect(container.liveBackend === first)
        #expect((container.liveBackend as? JellyfinBackend)?.client.serverKind == .emby)

        container.pointLive(at: otherC, url: otherC.url, token: "tok-c")
        #expect(builds() == [.silo])
        #expect(container.liveBackend.kind == .silo)
        #expect(container.liveConnection.baseURL == otherC.url)
        #expect(container.liveConnection.accessToken == "tok-c")

        // Another server of the same kind repoints the connection without a build.
        container.pointLive(at: otherD, url: otherD.url, token: "tok-d")
        #expect(builds() == [.silo])
        #expect(container.liveConnection.baseURL == otherD.url)

        container.pointLive(at: jellyfinA, url: jellyfinA.url, token: "tok-a")
        #expect(builds() == [.silo, .jellyfin])
        #expect(container.liveBackend is JellyfinBackend)
        #expect(container.liveConnection.accessToken == "tok-a")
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

        let atWrite = try #require(recording.epochsAtAddressWrite.last ?? nil)
        #expect(atWrite > before)
        #expect(recording.adopted.last == otherD)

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
}

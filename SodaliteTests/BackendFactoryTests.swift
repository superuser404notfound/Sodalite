import Foundation
import Testing
@testable import Sodalite

/// The backend boundary under `ServerSession` (Plan 1, Task 6). Jellyfin and Emby both come out of
/// the factory as a `JellyfinBackend`, and a Combine secondary keeps the route gate it had.
@Suite(.serialized)
@MainActor
struct BackendFactoryTests {
    private let lanURL = URL(string: "http://192.168.178.30:8096")!

    private func server(kind: ServerKind) -> JellyfinServer {
        JellyfinServer(id: "b", name: "B", internalURL: lanURL, externalURL: nil, kind: kind)
    }

    private func candidate(kind: ServerKind = .jellyfin) -> ParticipantCandidate {
        ParticipantCandidate(server: server(kind: kind), credential: SessionCredential(userID: "u-b", token: "tok-b"))
    }

    @Test func factoryBuildsJellyfinForJellyfinAndEmby() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let backend = BackendFactory.make(
                server: server(kind: kind), baseURL: lanURL, httpClient: HTTPClient(), routeGate: nil, token: "tok-b")
            let jellyfin = try #require(backend as? JellyfinBackend)
            #expect(backend.kind == .jellyfin)
            #expect(backend.capabilities == JellyfinCapabilities.for(kind))
            #expect(backend.baseURL == lanURL)
            #expect(jellyfin.client.serverKind == kind)
            #expect(jellyfin.client.accessToken == "tok-b")
            #expect(backend.liveTV != nil)
            #expect(backend.music != nil)
        }
    }

    /// Review focus: no token leaves for a LAN address the gate has not heard answer as this server.
    @Test func secondaryKeepsItsRouteGateUnsettled() throws {
        let gate = RouteGate(isEnforced: true)
        let session = ServerSession.secondary(candidate(), baseURL: lanURL, httpClient: HTTPClient(), routeGate: gate)
        let client = try #require((session.backend as? JellyfinBackend)?.client)

        #expect(client.routeGate === gate)
        #expect(gate.isSettled == false)
        #expect(client.accessToken == "tok-b")
        #expect(client.verifiedAccessToken == nil)
        #expect(client.verifiedBaseURL == nil)
        #expect(session.backend.imageAuthorization() == nil)

        gate.record(lanURL, identity: .matches, epoch: gate.epoch)

        #expect(client.verifiedAccessToken == "tok-b")
        #expect(client.verifiedBaseURL == lanURL)
        let auth = try #require(session.backend.imageAuthorization())
        #expect(auth.baseURL == lanURL)
        #expect(auth.headerName == "X-Emby-Token")
        #expect(auth.token == "tok-b")
    }

    @Test func secondaryCarriesTheDialect() throws {
        let session = ServerSession.secondary(candidate(kind: .emby), baseURL: lanURL, httpClient: HTTPClient())
        let client = try #require((session.backend as? JellyfinBackend)?.client)
        #expect(client.serverKind == .emby)
        #expect(session.capabilities == JellyfinCapabilities.for(.emby))
    }

    /// The route resolve and every writer of the live client's address and token keep working on
    /// the object the active session reads from.
    @Test func activeSessionWrapsTheContainersLiveClient() throws {
        let container = DependencyContainer(
            keychainService: InMemoryKeychain(),
            httpClient: RecordingHTTPClient(),
            defaults: UserDefaults(suiteName: "backend-factory-\(UUID().uuidString)")!
        )
        let active = container.sessionRegistry.active
        let backend = try #require(active.backend as? JellyfinBackend)
        #expect(backend.client === container.jellyfinClient)
        #expect(active.jellyfinClient === container.jellyfinClient)
        // `sessionBoundReportService` tells the live session apart by this identity.
        #expect((backend.playback as AnyObject) === (container.jellyfinPlaybackService as AnyObject))
        #expect((backend.library as AnyObject) === (container.jellyfinLibraryService as AnyObject))
        // One auth service for the active session, not a second one built inside the backend.
        #expect((backend.auth as AnyObject) === (container.jellyfinAuthService as AnyObject))
    }
}

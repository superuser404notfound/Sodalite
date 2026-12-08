import Foundation
import Testing
@testable import Sodalite

/// A Plex server has a list of connections instead of two URL slots. These pin the order they are
/// tried in, that the best one wins rather than the fastest, and that a LAN address still proves
/// itself before it sees a token (`RouteGate`).
@Suite("Plex connections and the route pass", .serialized)
@MainActor
struct PlexRouteTests {
    private let machineID = "c5b5b46d3741cb6dfd0e5aafcbbd95003b2fac6b"
    private let plexDirect = URL(string: "https://10-20-20-219.0123abcd.plex.direct:32400")!
    private let lanTwin = URL(string: "http://10.20.20.219:32400")!
    private let remote = URL(string: "https://203-0-113-7.0123abcd.plex.direct:32400")!
    private let relay = URL(string: "https://198-51-100-4.0123abcd.plex.direct:8443")!

    private func localTLS(ipv6: Bool = false) -> PlexConnection {
        ipv6
            ? PlexConnection(uri: URL(string: "https://fd00-0-0-0-0-0-0-2.0123abcd.plex.direct:32400")!,
                             isLocal: true, isRelay: false, isIPv6: true, address: "fd00::2", port: 32400)
            : PlexConnection(uri: plexDirect, isLocal: true, isRelay: false, isIPv6: false,
                             address: "10.20.20.219", port: 32400)
    }

    private var listedLocalHTTP: PlexConnection {
        PlexConnection(uri: URL(string: "http://10.20.20.220:32400")!, isLocal: true, isRelay: false, isIPv6: false,
                       address: "10.20.20.220", port: 32400)
    }

    private var remoteTLS: PlexConnection {
        PlexConnection(uri: remote, isLocal: false, isRelay: false, isIPv6: false, address: "203.0.113.7", port: 32400)
    }

    private var remoteHTTP: PlexConnection {
        PlexConnection(uri: URL(string: "http://203.0.113.7:32400")!, isLocal: false, isRelay: false, isIPv6: false,
                       address: "203.0.113.7", port: 32400)
    }

    private var relayTLS: PlexConnection {
        PlexConnection(uri: relay, isLocal: false, isRelay: true, isIPv6: false, address: "198.51.100.4", port: 8443)
    }

    // MARK: Ranking

    @Test func rankingPrefersLocalTLSThenLocalThenRemoteThenRelay() {
        let shuffled = [relayTLS, remoteTLS, listedLocalHTTP, localTLS(ipv6: true), localTLS()]
        #expect(PlexRoutePlanner.candidates(shuffled) == [
            plexDirect,
            lanTwin,
            URL(string: "https://fd00-0-0-0-0-0-0-2.0123abcd.plex.direct:32400")!,
            URL(string: "http://[fd00::2]:32400")!,
            URL(string: "http://10.20.20.220:32400")!,
            remote,
            relay,
        ])
    }

    /// A plain http twin would carry the token in the clear across the internet, and a public address
    /// never waits at the gate. Only a local connection on a LAN address gets one.
    @Test func noHttpTwinForRemote() {
        let candidates = PlexRoutePlanner.candidates([remoteTLS, relayTLS, remoteHTTP])
        #expect(candidates == [remote, relay])
        #expect(!candidates.contains { $0.scheme == "http" })

        // "Local" with a public address (plex.tv says local when the public address matches) gets
        // no twin either: that twin would skip the identity proof.
        let publicLocal = PlexConnection(uri: remote, isLocal: true, isRelay: false, isIPv6: false,
                                         address: "203.0.113.7", port: 32400)
        #expect(PlexRoutePlanner.candidates([publicLocal]) == [remote])
    }

    /// plex.tv flags more than the LAN as local: a global IPv6 address, a CGNAT/Tailscale one, a
    /// server's public interface. Plain http there would get the token with no proof at all.
    @Test func noPlainHttpToAnUngovernedLocalAddress() {
        let globalIPv6 = PlexConnection(uri: URL(string: "http://[2001:db8::5]:32400")!, isLocal: true, isRelay: false,
                                        isIPv6: true, address: "2001:db8::5", port: 32400)
        let tailscale = PlexConnection(uri: URL(string: "http://100.101.102.103:32400")!, isLocal: true,
                                       isRelay: false, isIPv6: false, address: "100.101.102.103", port: 32400)
        #expect(PlexRoutePlanner.candidates([globalIPv6, tailscale]).isEmpty)
        #expect(PlexRoutePlanner.candidates([globalIPv6, tailscale, listedLocalHTTP]) == [URL(string: "http://10.20.20.220:32400")!])
    }

    /// A plex.direct name and its own twin are one way to the server; a relay beside them is a second.
    @Test func alternateRouteCountsKindsNotCandidates() throws {
        let server = try #require(JellyfinServer(plexResource: try Self.ownerResource()))
        #expect(server.routeCandidates.count == 2)
        #expect(!server.hasAlternateRoute)
        #expect(server.withPlexConnections([localTLS(), relayTLS]).hasAlternateRoute)
    }

    /// The measured resource: one LAN https connection. Its twin follows it.
    @Test func measuredResourceYieldsPlexDirectThenItsTwin() throws {
        let resource = try Self.ownerResource()
        let connections = resource.connections.map(PlexConnection.init)
        let candidates = PlexRoutePlanner.candidates(connections)
        #expect(candidates.count == 2)
        #expect(candidates.first?.host()?.hasSuffix(".plex.direct") == true)
        #expect(candidates.last == lanTwin)
    }

    /// The certificate proves a plex.direct host, so it is not a LAN address the gate holds back.
    /// The raw IP twin is.
    @Test func plexDirectIsNotGovernedButTheTwinIs() {
        #expect(!RouteGate.needsProof(plexDirect))
        #expect(RouteGate.needsProof(lanTwin))
    }

    // MARK: Resolver

    @Test func bestRankedWinsNotFastest() async {
        let local = plexDirect
        let resolved = await ServerRouteResolver.resolve(
            candidates: [plexDirect, relay], lastKnown: nil,
            probe: { url in
                if url == local { try? await Task.sleep(for: .milliseconds(300)) }
                return true
            })
        #expect(resolved?.url == plexDirect)
        #expect(resolved?.isReachable == true)
    }

    @Test func aFailedBetterCandidateLetsTheNextOneWin() async {
        let resolved = await ServerRouteResolver.resolve(
            candidates: [plexDirect, lanTwin, relay], lastKnown: nil,
            probe: { [relay] url in url == relay })
        #expect(resolved?.url == relay)
        #expect(resolved?.isReachable == true)
    }

    @Test func noAnswerFallsBackToLastKnown() async {
        let resolved = await ServerRouteResolver.resolve(
            candidates: [plexDirect, relay], lastKnown: relay, probe: { _ in false })
        #expect(resolved?.url == relay)
        #expect(resolved?.isReachable == false)

        let first = await ServerRouteResolver.resolve(candidates: [plexDirect, relay], lastKnown: nil, probe: { _ in false })
        #expect(first?.url == plexDirect)
        #expect(await ServerRouteResolver.resolve(candidates: [], lastKnown: nil, probe: { _ in true }) == nil)
    }

    // MARK: Records

    @Test func plexRecordRoundTripsWithConnections() throws {
        let server = try #require(JellyfinServer(plexResource: try Self.ownerResource()))
        #expect(server.id == machineID)
        #expect(server.name == "Sodalite Plex Test")
        #expect(server.version == "1.43.6.11212-fa660d0cd")
        #expect(server.backend == .plex)
        #expect(server.owned == true)
        #expect(server.sourceTitle == nil)
        #expect(server.internalURL?.host()?.hasSuffix(".plex.direct") == true)
        #expect(server.externalURL == nil)
        #expect(server.plexConnections?.count == 1)

        let data = try JSONEncoder().encode(server)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["backend"] as? String == "plex")
        #expect(json["plexConnections"] != nil)
        #expect(json["owned"] as? Bool == true)
        #expect(json["sourceTitle"] == nil)
        let back = try JSONDecoder().decode(JellyfinServer.self, from: data)
        #expect(back == server)
        #expect(back.plexConnections == server.plexConnections)
    }

    @Test func aSharedServerKeepsItsOwnerName() throws {
        let server = try #require(JellyfinServer(plexResource: try Self.friendResource()))
        #expect(server.owned == false)
        #expect(server.sourceTitle != nil)
        let back = try JSONDecoder().decode(JellyfinServer.self, from: JSONEncoder().encode(server))
        #expect(back.sourceTitle == server.sourceTitle)
    }

    /// A copy made for a URL edit, a version refresh or an iCloud merge keeps the connections.
    @Test func copiesKeepThePlexFields() throws {
        let server = try #require(JellyfinServer(plexResource: try Self.ownerResource()))
        #expect(server.with(kind: .jellyfin).plexConnections == server.plexConnections)
        #expect(server.with(kind: .jellyfin).owned == true)
        let filled = server.fillingEmptyURLSlots(from: server.withPlexRoute(local: nil, remote: relay))
        #expect(filled.plexConnections == server.plexConnections)
        #expect(filled.externalURL == relay)
    }

    @Test func cloudPayloadCarriesConnectionsNotTokens() throws {
        let server = try #require(JellyfinServer(plexResource: try Self.ownerResource()))
        let payload = ServerSyncPayload(
            updatedAt: Date(timeIntervalSinceReferenceDate: 790_000_000), server: server,
            rememberedUsers: [], seerrSessions: [])
        let data = try JSONEncoder().encode(payload)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.contains("plexConnections"))
        #expect(text.contains("plex.direct"))
        #expect(!text.contains("TOKEN"))
        #expect(!text.lowercased().contains("accesstoken"))
        let back = try JSONDecoder().decode(ServerSyncPayload.self, from: data)
        #expect(back.server.plexConnections == server.plexConnections)
    }

    /// An iCloud record whose URL slots lose to this device's still brings its connection list.
    @Test func aCloudRecordKeepsConnectionsWhenLocalURLsWin() throws {
        let device = DependencyContainer(
            keychainService: InMemoryKeychain(),
            defaults: UserDefaults(suiteName: "plex-route-cloud-\(UUID().uuidString)")!)
        let server = try #require(JellyfinServer(plexResource: try Self.ownerResource()))
        try device.addServer(server)
        try device.updateServerURLs(serverID: server.id, internalURL: server.internalURL, externalURL: relay)
        let edited = try #require(device.listKnownServers().first)
        #expect(edited.plexConnections == server.plexConnections)

        var remote = server.withPlexConnections([relayTLS])
        remote = remote.withPlexRoute(local: nil, remote: relay)
        device.applyServerPayload(ServerSyncPayload(
            updatedAt: Date(timeIntervalSinceReferenceDate: 1), server: remote, rememberedUsers: [], seerrSessions: []))
        let stored = try #require(device.listKnownServers().first)
        #expect(stored.backend == .plex)
        #expect(stored.plexConnections != nil)
        #expect(stored.owned == true)
    }

    // MARK: Route pass

    private func container(
        http: RecordingHTTPClient,
        connections: [PlexConnection],
        answer: @escaping @Sendable (URL) async -> ServerProbe.Answer
    ) throws -> DependencyContainer {
        let container = DependencyContainer(
            keychainService: InMemoryKeychain(),
            httpClient: http,
            defaults: UserDefaults(suiteName: "plex-route-\(UUID().uuidString)")!)
        container.verifiesServerIdentity = true
        container.currentPathReading = { nil }
        container.serverAnswer = { url, _, _ in await answer(url) }
        container.serverIdentity = { url, _, _ in await answer(url).identity }
        let base = try #require(JellyfinServer(plexResource: try Self.ownerResource()))
        let server = base.withPlexConnections(connections)
            .withPlexRoute(local: PlexRoutePlanner.candidates(connections).first, remote: nil)
        try container.saveSession(
            server: server,
            user: try JSONDecoder().decode(UserProfile.self, from: Data(#"{"Id":"1","Name":"Owner","ServerId":"c5b5b46d3741cb6dfd0e5aafcbbd95003b2fac6b"}"#.utf8)),
            token: "plex-server-token-0123")
        return container
    }

    private func settle(_ container: DependencyContainer) async {
        while let pass = container.routeResolveTask {
            await pass.value
            if container.routeResolveTask == pass { break }
        }
    }

    /// The reporter's worst case away from home: the plex.direct name does not resolve (DNS rebinding
    /// protection) and the raw LAN twin answers as somebody else's Plex. It must not win, it must not
    /// be admitted, and no request may go there.
    @Test func foreignLanAddressGetsNoTokenWithoutIdentity() async throws {
        let http = RecordingHTTPClient()
        http.responses["/library/sections"] = Data("{}".utf8)
        let twin = lanTwin, relay = relay
        let container = try container(http: http, connections: [localTLS(), relayTLS]) { url in
            switch url {
            case twin: ServerProbe.Answer(identity: .otherServer, isReady: false)
            case relay: Self.ready
            default: Self.silent
            }
        }
        await settle(container)

        #expect(container.liveConnection.baseURL == relay)
        #expect(container.liveConnection.routeGate?.allows(twin) == false)
        #expect(container.liveConnection.routeGate?.hasVerified(twin) == false)
        let client = try #require(container.liveConnection as? PlexClient)
        _ = try await client.sendData(PlexRequest("/library/sections"))
        #expect(http.sent.map(\.baseURL) == [relay])
        #expect(!http.sent.contains { $0.baseURL == twin })
    }

    /// At home the twin that names this server is admitted like any proved LAN address.
    @Test func aMatchingTwinIsAdmitted() async throws {
        let http = RecordingHTTPClient()
        let twin = lanTwin
        let container = try container(http: http, connections: [localTLS(), relayTLS]) { url in
            url == twin ? Self.ready : Self.silent
        }
        await settle(container)
        #expect(container.liveConnection.baseURL == twin)
        #expect(container.liveConnection.routeGate?.allows(twin) == true)
        #expect(container.activeJellyfinRoute == .internal)
        #expect(container.activeServer?.internalURL == twin)
    }

    @Test func noConnectionAnswersRefreshesFromPlexTV() async throws {
        let http = RecordingHTTPClient()
        let fresh = remote
        let container = try container(http: http, connections: [localTLS()]) { url in
            url == fresh ? Self.ready : Self.silent
        }
        // The pass the sign-in started ran without the seam; only the pass below may ask.
        await settle(container)
        let calls = CallCounter()
        let remoteTLS = remoteTLS
        container.plexConnectionRefresh = { server in
            calls.increment()
            #expect(server.id == "c5b5b46d3741cb6dfd0e5aafcbbd95003b2fac6b")
            return [remoteTLS]
        }
        await container.scheduleRouteResolve().value
        await settle(container)

        #expect(calls.count == 1)
        #expect(container.liveConnection.baseURL == remote)
        let stored = try #require(container.activeServer)
        #expect(stored.plexConnections == [remoteTLS])
        #expect(stored.externalURL == remote)
        #expect(container.activeJellyfinRoute == .external)
    }

    /// A slow link: the best address misses the two second cap but answers the second probe. That is
    /// the server answering, so plex.tv is not asked.
    @Test func aSecondProbeAnswerAsksPlexTVNothing() async throws {
        let http = RecordingHTTPClient()
        let tries = CallCounter()
        let container = try container(http: http, connections: [localTLS()]) { _ in Self.silent }
        await settle(container)
        let local = plexDirect
        container.serverAnswer = { url, _, _ in
            guard url == local else { return Self.silent }
            tries.increment()
            return tries.count >= 2 ? Self.ready : Self.silent
        }
        let calls = CallCounter()
        container.plexConnectionRefresh = { _ in
            calls.increment()
            return nil
        }
        await container.scheduleRouteResolve().value
        #expect(calls.count == 0)
        #expect(container.liveConnection.baseURL == plexDirect)
    }

    /// Once per pass: a refresh that brings nothing that answers is not asked again in that pass.
    @Test func theRefreshRunsOncePerPass() async throws {
        let http = RecordingHTTPClient()
        let container = try container(http: http, connections: [localTLS()]) { _ in Self.silent }
        await settle(container)
        let calls = CallCounter()
        let relayTLS = relayTLS
        container.plexConnectionRefresh = { _ in
            calls.increment()
            return [relayTLS]
        }
        await container.scheduleRouteResolve().value
        #expect(calls.count == 1)
    }

    @Test func relayWinnerIsFlagged() async throws {
        let http = RecordingHTTPClient()
        let relay = relay
        let container = try container(http: http, connections: [localTLS(), relayTLS]) { url in
            url == relay ? Self.ready : Self.silent
        }
        await settle(container)
        #expect(container.liveConnection.baseURL == relay)
        #expect(container.isOnPlexRelay)

        // A relay that stops answering is a fallback, not a relay session.
        container.serverAnswer = { _, _, _ in Self.silent }
        await container.scheduleRouteResolve().value
        #expect(!container.isOnPlexRelay)

        // Back home the relay flag goes.
        let local = plexDirect
        container.serverAnswer = { url, _, _ in url == local ? Self.ready : Self.silent }
        await container.scheduleRouteResolve().value
        #expect(container.liveConnection.baseURL == plexDirect)
        #expect(!container.isOnPlexRelay)
    }

    nonisolated static let ready = ServerProbe.Answer(identity: .matches, isReady: true)
    nonisolated static let silent = ServerProbe.Answer(identity: .noAnswer, isReady: false)

    // MARK: Fixtures

    static func ownerResource() throws -> PlexResource {
        try #require(try resources("plex-resources-owner").first { $0.isServer })
    }

    static func friendResource() throws -> PlexResource {
        try #require(try resources("plex-resources-friend").first { $0.isServer })
    }

    private static func resources(_ name: String) throws -> [PlexResource] {
        try JSONDecoder().decode(PlexResourceListDTO.self, from: ServerProbeBackendTests.fixture(name)).resources
    }

}

private nonisolated final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    nonisolated var count: Int { lock.withLock { value } }
    nonisolated func increment() { lock.withLock { value += 1 } }
}

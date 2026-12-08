import Foundation
import Testing
@testable import Sodalite

/// A Plex server as a secondary of a combined Home (Sodalite#85): it joins on the same terms as
/// the live server. A PIN Home user stays out, its route is ranked and proved, a refused token is
/// renewed for that server alone, its titles merge with another server's by provider id, and its
/// reports carry its own token.
@Suite("Plex in a combined Home", .serialized)
@MainActor
struct PlexCombineTests {
    typealias D = PlexTestData

    /// Every request any server or plex.tv gets, with the address and token it went out with. A
    /// Plex server answers `/library/sections` for the tokens in `accepts` and 401 otherwise, the
    /// movie detail for item 1, and an empty container for the rest.
    nonisolated final class Wire: HTTPClientProtocol, @unchecked Sendable {
        struct Sent: Sendable {
            let base: URL
            let path: String
            let token: String?
        }

        private let lock = NSLock()
        private var _accepts: Set<String>
        private var _sent: [Sent] = []

        init(accepts: Set<String>) { _accepts = accepts }

        var sent: [Sent] { lock.withLock { _sent } }

        func requestData(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
            let token = headers["X-Plex-Token"]
            let accepted = lock.withLock {
                _sent.append(Sent(base: baseURL, path: endpoint.path, token: token))
                return token.map { _accepts.contains($0) } ?? false
            }
            let empty = Data(#"{"MediaContainer":{"size":0}}"#.utf8)
            let (status, body): (Int, Data) = switch endpoint.path {
            case "/library/sections": accepted ? (200, empty) : (401, Data())
            case "/library/metadata/1": (200, (try? ServerProbeBackendTests.fixture("plex-movie-detail")) ?? Data())
            case "/:/timeline": (200, empty)
            default: (404, Data())
            }
            let response = HTTPURLResponse(url: baseURL.appendingPathComponent(endpoint.path), statusCode: status,
                                           httpVersion: nil, headerFields: nil)!
            return (body, response)
        }

        func request<T: Decodable>(baseURL: URL, endpoint: APIEndpoint, headers: [String: String], responseType: T.Type) async throws -> T {
            throw APIError.invalidResponse
        }

        func request(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws {}
    }

    static let jellyfin = JellyfinServer(id: "plex-combine-jf", name: "Jelly", url: URL(string: "https://jelly.example.com")!)
    static let one = JellyfinServer(id: D.serverOne, name: "One", url: URL(string: "https://one.example.com:32400")!, backend: .plex)
    static let two = JellyfinServer(id: D.serverTwo, name: "Two", url: URL(string: "https://two.example.com:32400")!, backend: .plex)
    static let kidsID = "910148789"

    private func user(_ id: String, server: String) throws -> UserProfile {
        try JSONDecoder().decode(UserProfile.self, from: Data(#"{"Id":"\#(id)","Name":"\#(id)-name","ServerId":"\#(server)"}"#.utf8))
    }

    /// plex.tv answers `resources` for account A's plex.tv token with `tokens` (server id to token).
    private func plexTV(_ tokens: [String: String]) -> PlexTVStub {
        PlexTVStub { sent in
            guard sent.route == "GET resources", sent.token == "plextv-\(D.accountA)" else { return .init(status: 404) }
            return .init(body: D.json(tokens.map { D.resourceObject(id: $0.key, name: $0.key, owned: true, token: $0.value) }))
        }
    }

    private func makeContainer(_ wire: Wire, plexTV: PlexTVStub = PlexTVStub { _ in .init(status: 500) }) -> DependencyContainer {
        let container = DependencyContainer(
            keychainService: InMemoryKeychain(), httpClient: wire,
            defaults: UserDefaults(suiteName: "plex-combine-\(UUID().uuidString)")!)
        container.plexAccountClientOverride = {
            PlexAccountClient(httpClient: plexTV, deviceID: "plex-test-device", keyStore: PlexTestKeyStore())
        }
        return container
    }

    /// A Plex server with account A's profile (or Kids, a Home user with a PIN) on it. `slot` also
    /// makes it this device's session for the server, as a sign-in leaves it.
    private func addPlex(_ container: DependencyContainer, _ server: JellyfinServer, profile: String = D.accountA,
                         token: String, slot: Bool = true) throws {
        try container.addServer(server)
        let isKids = profile == Self.kidsID
        try container.rememberUser(RememberedUser(
            id: profile, serverID: server.id, name: isKids ? "Kids" : "sodaliteplexa", imageTag: nil, token: token,
            accountID: PlexAccountRecord.profileAccountID(D.accountA), pinLocked: isKids ? true : nil))
        if slot {
            try container.keychainService.save(token, for: KeychainKeys.accessToken(serverID: server.id))
            try container.keychainService.save(profile, for: KeychainKeys.userID(serverID: server.id))
        }
    }

    private func saveAccount(_ container: DependencyContainer) throws {
        try container.plexAccounts.save(PlexAccountRecord(
            accountID: D.accountA, name: "sodaliteplexa", token: D.token(D.accountA),
            members: [.init(id: D.accountA, uuid: "a-uuid", name: "sodaliteplexa", isProtected: false, userToken: nil),
                      .init(id: Self.kidsID, uuid: "kids-uuid", name: "Kids", isProtected: true, userToken: nil)]))
    }

    /// Jellyfin is the active server, signed in last, with Combine on.
    private func activateJellyfinAndCombine(_ container: DependencyContainer) throws {
        try container.saveSession(server: Self.jellyfin, user: try user("jf-user", server: Self.jellyfin.id), token: "jf-token")
        container.setCombiningServers(true)
    }

    private func settle(_ container: DependencyContainer) async {
        while let pass = container.routeResolveTask {
            await pass.value
            if container.routeResolveTask == pass { break }
        }
    }

    // MARK: PIN

    /// Review focus 5: nobody entered Kids' PIN for this combined Home, so its rows never show,
    /// whether its token sits in the server's slot or only on the card.
    @Test func pinHomeUserNeverJoinsCombine() async throws {
        for slot in [true, false] {
            let container = makeContainer(Wire(accepts: ["srv1-kids"]))
            try saveAccount(container)
            try addPlex(container, Self.one, profile: Self.kidsID, token: "srv1-kids", slot: slot)
            try activateJellyfinAndCombine(container)

            #expect(container.secondaryCredential(serverID: D.serverOne) == nil, "slot: \(slot)")
            #expect(container.sessionRegistry.secondary(serverID: D.serverOne) == nil, "slot: \(slot)")
            #expect(container.sessionRegistry.participants.count == 1, "slot: \(slot)")
            #expect(container.combinedServerStatus(Self.one) == .pinLocked(userName: "Kids"), "slot: \(slot)")
        }
    }

    // MARK: Route

    private let plexDirect = URL(string: "https://10-20-20-219.0123abcd.plex.direct:32400")!
    private let lanTwin = URL(string: "http://10.20.20.219:32400")!
    private let relay = URL(string: "https://198-51-100-4.0123abcd.plex.direct:8443")!

    private var connections: [PlexConnection] {
        [PlexConnection(uri: plexDirect, isLocal: true, isRelay: false, isIPv6: false, address: "10.20.20.219", port: 32400),
         PlexConnection(uri: relay, isLocal: false, isRelay: true, isIPv6: false, address: "198.51.100.4", port: 8443)]
    }

    private func routedContainer(
        _ wire: Wire, answer: @escaping @Sendable (URL) async -> ServerProbe.Answer
    ) throws -> DependencyContainer {
        let container = makeContainer(wire)
        container.verifiesServerIdentity = true
        container.currentPathReading = { nil }
        container.serverAnswer = { url, _, _ in await answer(url) }
        container.serverIdentity = { url, _, _ in await answer(url).identity }
        try saveAccount(container)
        let record = Self.one.withPlexConnections(connections)
            .withPlexRoute(local: PlexRoutePlanner.candidates(connections).first, remote: nil)
        try addPlex(container, record, token: "srv1-a")
        try activateJellyfinAndCombine(container)
        return container
    }

    /// Away from home the plex.direct name does not resolve and the raw LAN twin answers as someone
    /// else's Plex. The secondary takes the relay, its gate never admits the twin, and no request
    /// goes there. At home the twin outranks the relay that also answers, as for the live server.
    @Test func plexSecondaryRunsRankedRoutePass() async throws {
        let twin = lanTwin, relay = relay

        let away = Wire(accepts: ["srv1-a"])
        let foreign = try routedContainer(away) { url in
            switch url {
            case twin: ServerProbe.Answer(identity: .otherServer, isReady: false)
            case relay, Self.jellyfin.url: Self.ready
            default: Self.silent
            }
        }
        await settle(foreign)
        let awaySession = try #require(foreign.sessionRegistry.secondary(serverID: D.serverOne))
        #expect(awaySession.connection.baseURL == relay)
        #expect(awaySession.connection.routeGate?.allows(twin) == false)
        _ = try await awaySession.backend.auth.getCurrentUser(userID: D.accountA)
        #expect(away.sent.contains { $0.base == relay && $0.token == "srv1-a" })
        #expect(!away.sent.contains { $0.base == twin })

        let home = Wire(accepts: ["srv1-a"])
        let atHome = try routedContainer(home) { url in
            switch url {
            case twin, relay, Self.jellyfin.url: Self.ready
            default: Self.silent
            }
        }
        await settle(atHome)
        let homeSession = try #require(atHome.sessionRegistry.secondary(serverID: D.serverOne))
        #expect(homeSession.connection.baseURL == twin)
        #expect(homeSession.connection.routeGate?.allows(twin) == true)

        // The pass wrote its winner into the record. That is not a new server: the session and
        // its proved route stay, and it reads the record as stored now.
        #expect(atHome.listKnownServers().first { $0.id == D.serverOne }?.internalURL == twin)
        atHome.refreshSessionRegistry()
        #expect(atHome.sessionRegistry.secondary(serverID: D.serverOne) === homeSession)
        #expect(homeSession.server?.internalURL == twin)
        #expect(homeSession.connection.routeGate?.allows(twin) == true)

        // A new name is not the app's own write: the session is built again.
        let stored = try #require(atHome.listKnownServers().first { $0.id == D.serverOne })
        try atHome.updateKnownServer(JellyfinServer(
            id: stored.id, name: "Renamed", internalURL: stored.internalURL, externalURL: stored.externalURL,
            version: stored.version, kind: stored.kind, backend: stored.backend,
            plexConnections: stored.plexConnections, owned: stored.owned, sourceTitle: stored.sourceTitle))
        atHome.refreshSessionRegistry()
        let renamed = try #require(atHome.sessionRegistry.secondary(serverID: D.serverOne))
        #expect(renamed !== homeSession)
        #expect(renamed.server?.name == "Renamed")
    }

    /// Only the fields the app writes into a Plex record (the two winner slots and plex.tv's
    /// connection list) keep a session. Every change to a Jellyfin or Silo record, its addresses
    /// included, rebuilds it as before.
    @Test func onlyAppWrittenRoutesKeepASession() {
        let a = URL(string: "http://10.0.0.5:8096")!, b = URL(string: "https://media.example.com")!
        let jellyfin = JellyfinServer(id: "jf", name: "Jelly", internalURL: a, externalURL: nil)
        let movedJellyfin = JellyfinServer(id: "jf", name: "Jelly", internalURL: b, externalURL: nil)
        #expect(ServerSessionRegistry.isSameSession(jellyfin, jellyfin))
        #expect(!ServerSessionRegistry.isSameSession(jellyfin, movedJellyfin))

        let silo = JellyfinServer(id: "silo", name: "Silo", internalURL: a, externalURL: nil, backend: .silo)
        let movedSilo = JellyfinServer(id: "silo", name: "Silo", internalURL: a, externalURL: b, backend: .silo)
        #expect(!ServerSessionRegistry.isSameSession(silo, movedSilo))

        let connection = PlexConnection(uri: b, isLocal: false, isRelay: false, isIPv6: false)
        let plex = JellyfinServer(id: "px", name: "Plex", internalURL: a, externalURL: nil, backend: .plex,
                                  plexConnections: [], owned: true)
        let routed = JellyfinServer(id: "px", name: "Plex", internalURL: nil, externalURL: b, backend: .plex,
                                    plexConnections: [connection], owned: true)
        #expect(ServerSessionRegistry.isSameSession(plex, routed))
        let renamed = JellyfinServer(id: "px", name: "Other", internalURL: a, externalURL: nil, backend: .plex,
                                     plexConnections: [], owned: true)
        #expect(!ServerSessionRegistry.isSameSession(plex, renamed))
        let shared = JellyfinServer(id: "px", name: "Plex", internalURL: a, externalURL: nil, backend: .plex,
                                    plexConnections: [], owned: false, sourceTitle: "Anna")
        #expect(!ServerSessionRegistry.isSameSession(plex, shared))
    }

    nonisolated static let ready = ServerProbe.Answer(identity: .matches, isReady: true)
    nonisolated static let silent = ServerProbe.Answer(identity: .noAnswer, isReady: false)

    // MARK: Token

    /// Server One refuses the secondary's token. plex.tv hands out a new one for One, and only One
    /// takes it: Two (same account, also a secondary) and the active Jellyfin keep theirs, and no
    /// token of another server goes to One's address (R17).
    @Test func plexSecondaryTokenRefetchStaysOnItsServer() async throws {
        let wire = Wire(accepts: ["srv1-new", "srv2-a"])
        let stub = plexTV([D.serverOne: "srv1-new", D.serverTwo: "srv2-new"])
        let container = makeContainer(wire, plexTV: stub)
        try saveAccount(container)
        try addPlex(container, Self.one, token: "srv1-old")
        try addPlex(container, Self.two, token: "srv2-a")
        try activateJellyfinAndCombine(container)

        let one = try #require(container.sessionRegistry.secondary(serverID: D.serverOne))
        let two = try #require(container.sessionRegistry.secondary(serverID: D.serverTwo))
        let user = try await one.backend.auth.getCurrentUser(userID: D.accountA)

        #expect(user.id == D.accountA)
        #expect(one.connection.accessToken == "srv1-new")
        #expect(two.connection.accessToken == "srv2-a")
        #expect(container.liveConnection.accessToken == "jf-token")
        #expect(container.listRememberedUsers(serverID: D.serverOne).first?.token == "srv1-new")
        #expect(container.listRememberedUsers(serverID: D.serverTwo).first?.token == "srv2-a")
        #expect(try container.keychainService.loadString(for: KeychainKeys.accessToken(serverID: D.serverTwo)) == "srv2-a")
        let toOne = wire.sent.filter { $0.base.host() == Self.one.url.host() }
        #expect(toOne.allSatisfy { $0.token == "srv1-old" || $0.token == "srv1-new" })
        #expect(stub.sent.allSatisfy { $0.token == "plextv-\(D.accountA)" })
        // A refresh afterwards keeps the session it renewed instead of building a new one.
        container.refreshSessionRegistry()
        #expect(container.sessionRegistry.secondary(serverID: D.serverOne) === one)
    }

    // MARK: Merge

    /// The same film on a Jellyfin server and on a Plex server, both matched to TMDB 603, is one
    /// card in Continue Watching and in Latest, with Plex's ids read off its `Guid` list.
    @Test func jellyfinAndPlexRowsMergeByProviderIDs() async throws {
        let plexMovie = #"{"ratingKey":"77","key":"/library/metadata/77","type":"movie","title":"The Matrix","#
            + #""viewOffset":600000,"lastViewedAt":1796670000,"addedAt":1796600000,"#
            + #""Guid":[{"id":"imdb://tt0133093"},{"id":"tmdb://603"}]}"#
        let stub = PlexTVStub { sent in
            switch sent.path {
            case "/hubs/continueWatching":
                .init(body: Data(#"{"MediaContainer":{"Hub":[{"hubIdentifier":"home.continue","Metadata":[\#(plexMovie)]}]}}"#.utf8))
            case "/hubs/home/recentlyAdded":
                .init(body: Data(#"{"MediaContainer":{"Metadata":[\#(plexMovie)]}}"#.utf8))
            default: .init(body: Data(#"{"MediaContainer":{"size":0}}"#.utf8))
            }
        }
        let client = PlexClient(httpClient: stub, deviceID: "device-1")
        client.baseURL = Self.one.url
        client.accessToken = "srv1-a"
        let plex = PlexBackend(client: client, serverID: D.serverOne)

        let resume = try await plex.library.getResumeItems(userID: D.accountA, mediaType: "Video", limit: 10).items
        let latest = try await plex.library.getLatestMedia(userID: D.accountA, parentID: nil, kinds: [.movie], limit: 10)
        #expect(resume.map(\.externalIDs.tmdb) == ["603"])
        #expect(latest.map(\.externalIDs.tmdb) == ["603"])

        let jellyfin = try JSONDecoder().decodeJellyfinItem(from: Data(
            #"{"Id":"jf-matrix","Name":"The Matrix","Type":"Movie","ServerId":"plex-combine-jf","ProviderIds":{"Tmdb":"603"},"#
            .appending(#""DateCreated":"2026-11-01T00:00:00Z","UserData":{"LastPlayedDate":"2026-10-01T00:00:00Z"}}"#).utf8))

        let continueWatching = HomeMerger.merge([[jellyfin], resume], type: .continueWatching, mergedContinueWatching: false)
        #expect(continueWatching.count == 1)
        #expect(continueWatching.first?.id == "77", "the copy with progress")
        let latestMovies = HomeMerger.merge([[jellyfin], latest], type: .latestMovies, mergedContinueWatching: false)
        #expect(latestMovies.count == 1)
    }

    // MARK: Reports

    /// Playing a title of the Plex secondary: the stream and every report carry the secondary's
    /// own token to its own address, never the active Jellyfin session's.
    @Test func plexReportsFromSecondaryUseItsToken() async throws {
        let wire = Wire(accepts: ["srv1-a"])
        let container = makeContainer(wire)
        try saveAccount(container)
        try addPlex(container, Self.one, token: "srv1-a")
        try activateJellyfinAndCombine(container)

        let secondary = try #require(container.sessionRegistry.secondary(serverID: D.serverOne))
        let playback = secondary.backend.playback
        let offer = try await playback.offer(PlaybackRequest(
            itemID: "1", userID: D.accountA, capabilities: .aetherEngine(), purpose: .stream))
        let source = try #require(offer.sources.first)
        let route = try await playback.openRoute(for: source, options: RouteOpenOptions(
            startPosition: nil, audioTrack: nil, subtitleTrack: nil, quality: .original))
        #expect(route.url.host() == Self.one.url.host())
        #expect(route.url.query?.contains("X-Plex-Token=srv1-a") == true)

        let session = PlaybackSession(itemID: "1", versionID: source.id, handle: route.session) { playback }
            .pinned(to: container.sessionBoundReportService(for: playback))
        try await session.start(at: .zero, method: route.method)
        try await session.progress(at: .seconds(70), isPaused: false, method: route.method)
        try await session.stop(at: .seconds(72), method: route.method, liveTuner: nil)

        let reports = wire.sent.filter { $0.path == "/:/timeline" }
        #expect(reports.count == 3)
        #expect(reports.allSatisfy { $0.token == "srv1-a" && $0.base.host() == Self.one.url.host() })
        #expect(!wire.sent.contains { $0.token == "jf-token" })
    }
}

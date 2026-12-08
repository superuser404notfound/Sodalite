import Foundation
import Testing
@testable import Sodalite

/// The Plex client core: what every request carries, when it may go, and how the answers read.
@Suite("Plex client", .serialized)
@MainActor
struct PlexClientTests {
    /// Answers every request with one status and body, and writes down what it was asked.
    private nonisolated final class StubHTTP: HTTPClientProtocol, @unchecked Sendable {
        struct Sent: Sendable {
            let baseURL: URL
            let path: String
            let query: [URLQueryItem]
            let headers: [String: String]
        }

        private let lock = NSLock()
        private var asked: [Sent] = []
        let status: Int
        let body: Data

        init(status: Int = 200, body: Data = Data()) {
            self.status = status
            self.body = body
        }

        var sent: [Sent] { lock.withLock { asked } }

        func request<T: Decodable>(
            baseURL: URL, endpoint: APIEndpoint, headers: [String: String], responseType: T.Type
        ) async throws -> T { throw APIError.invalidResponse }

        func request(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws {}

        func requestData(
            baseURL: URL, endpoint: APIEndpoint, headers: [String: String]
        ) async throws -> (Data, HTTPURLResponse) {
            lock.withLock {
                asked.append(Sent(baseURL: baseURL, path: endpoint.path, query: endpoint.queryItems ?? [], headers: headers))
            }
            return (body, HTTPURLResponse(url: baseURL, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    private nonisolated struct Identity: Decodable, Sendable {
        let machineIdentifier: String
        let size: Int?
    }

    private let lan = URL(string: "http://192.168.1.50:32400")!
    private let token = "kQ3vN8xRz2LmWp5TdY7a"

    private func client(_ http: StubHTTP, base: URL? = nil, gate: RouteGate? = nil) -> PlexClient {
        let client = PlexClient(httpClient: http, deviceID: "device-1")
        client.baseURL = base ?? lan
        client.accessToken = token
        client.routeGate = gate
        return client
    }

    private static let machineID = "c5b5b46d3741cb6dfd0e5aafcbbd95003b2fac6b"

    // MARK: Probe

    private nonisolated final class PathStub: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String] = []
        let body: Data
        init(body: Data) { self.body = body }
        var paths: [String] { lock.withLock { asked } }
        var fetch: ServerProbe.Fetch {
            { [self] url, _ in
                lock.withLock { asked.append(url.path) }
                return .answered(body, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
    }

    @Test func plexIdentityReadsMachineIdentifier() async throws {
        let stub = PathStub(body: try ServerProbeBackendTests.fixture("plex-identity"))

        let answer = await ServerProbe.answer(lan, backend: .plex, expectedServerID: Self.machineID, fetch: stub.fetch)
        #expect(answer == .ready)
        // Readiness and identity are one route, so one request answers both.
        #expect(stub.paths == ["/identity"])
        let upper = await ServerProbe.identity(
            lan, backend: .plex, expectedServerID: Self.machineID.uppercased(), fetch: stub.fetch)
        #expect(upper == .matches)
        #expect(ServerProbe.identityPath(for: .plex) == "identity")
        #expect(ServerProbe.readinessPath(for: .plex) == "identity")
        #expect(ServerProbe.isSameServer("ABC", "abc", backend: .plex))
    }

    @Test func plexProbeIgnoresOtherServersID() async throws {
        let stub = PathStub(body: try ServerProbeBackendTests.fixture("plex-identity"))
        let answer = await ServerProbe.answer(lan, backend: .plex, expectedServerID: "ffffffff", fetch: stub.fetch)
        #expect(answer.identity == .otherServer)
        #expect(!answer.isReady)
        let identity = await ServerProbe.identity(lan, backend: .plex, expectedServerID: "ffffffff", fetch: stub.fetch)
        #expect(identity == .otherServer)
    }

    @Test func plexIdentityRequestAsksForJSON() {
        let url = URL(string: "https://host.example.com/proxy/api/identity")!
        #expect(ServerProbe.probeRequest(url, backend: .plex).value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(ServerProbe.probeRequest(url, backend: .jellyfin).value(forHTTPHeaderField: "Accept") == nil)
        #expect(ServerProbe.probeRequest(url, backend: .silo).value(forHTTPHeaderField: "Accept") == nil)
    }

    // MARK: Records

    @Test func unknownBackendStillReadsJellyfin() throws {
        #expect(try JSONDecoder().decode(BackendKind.self, from: Data(#""plex""#.utf8)) == .plex)
        #expect(try JSONDecoder().decode(BackendKind.self, from: Data(#""kodi""#.utf8)) == .jellyfin)
        #expect(try JSONDecoder().decode(BackendKind.self, from: Data(#""silo""#.utf8)) == .silo)
    }

    @Test func jellyfinRecordBytesUnchangedWithPlexCase() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let server = JellyfinServer(
                id: "a", name: "Home", internalURL: URL(string: "http://10.0.0.2:8096"), externalURL: nil, kind: kind)
            let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(server)) as? [String: Any])
            #expect(Set(json.keys) == ["id", "name", "internalURL", "url", "kind"])
        }
        let plex = JellyfinServer(id: "p", name: "Plex", internalURL: nil, externalURL: URL(string: "https://x.example.org"), backend: .plex)
        let data = try JSONEncoder().encode(plex)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["backend"] as? String == "plex")
        #expect(try JSONDecoder().decode(JellyfinServer.self, from: data) == plex)
    }

    @Test func factoryBuildsPlexBackend() throws {
        let server = JellyfinServer(id: "p", name: "Plex", internalURL: nil, externalURL: lan, backend: .plex)
        let backend = BackendFactory.make(
            server: server, baseURL: lan, httpClient: StubHTTP(), routeGate: nil, token: token)
        #expect(backend.kind == .plex)
        #expect(backend.connection.baseURL == lan)
        #expect(backend.connection.accessToken == token)
        #expect(backend.liveTV is PlexLiveTVService)
    }

    // MARK: Requests

    @Test func everyRequestCarriesClientHeaders() async throws {
        let http = StubHTTP(body: try ServerProbeBackendTests.fixture("plex-identity"))
        let client = client(http)

        _ = try await client.send(PlexRequest("/identity"), as: Identity.self)

        let headers = try #require(http.sent.first).headers
        #expect(Set(headers.keys) == [
            "X-Plex-Client-Identifier", "X-Plex-Product", "X-Plex-Version", "X-Plex-Platform",
            "X-Plex-Platform-Version", "X-Plex-Device", "X-Plex-Device-Name", "X-Plex-Model",
            "X-Plex-Token", "Accept",
        ])
        #expect(headers["X-Plex-Client-Identifier"] == "device-1")
        #expect(headers["X-Plex-Product"] == "Sodalite")
        #expect(headers["X-Plex-Device"] == ClientDevice.name)
        #expect(headers["X-Plex-Device-Name"] == ClientDevice.name)
        #expect(headers["X-Plex-Model"] == ClientDevice.modelIdentifier)
        #expect(headers["X-Plex-Platform"] == PlexClientHeaders.platform)
        #expect(headers["Accept"] == "application/json")
    }

    @Test func tokenTravelsInHeaderNotQuery() async throws {
        let http = StubHTTP(body: try ServerProbeBackendTests.fixture("plex-identity"))
        let client = client(http)

        _ = try await client.send(
            PlexRequest("/library/sections/1/all", query: [URLQueryItem(name: "type", value: "1")]),
            as: Identity.self)

        let sent = try #require(http.sent.first)
        #expect(sent.headers["X-Plex-Token"] == token)
        #expect(sent.query.map(\.name) == ["type"])
        #expect(!sent.query.contains { $0.name.lowercased().contains("token") })
        #expect(sent.path == "/library/sections/1/all")
    }

    @Test func noRequestBeforeGateAdmits() async throws {
        let http = StubHTTP(body: try ServerProbeBackendTests.fixture("plex-identity"))
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        let client = client(http, gate: gate)
        let epoch = gate.epoch

        #expect(client.verifiedAccessToken == nil)
        let pending = Task { try await client.send(PlexRequest("/identity"), as: Identity.self) }
        await Task.yield()
        await Task.yield()
        #expect(http.sent.isEmpty)

        gate.record(lan, identity: .matches, epoch: epoch)
        _ = try await pending.value
        #expect(http.sent.count == 1)
        #expect(http.sent.first?.headers["X-Plex-Token"] == token)
    }

    @Test func aLANAddressThatNeverProvedItselfGetsNothing() async throws {
        let http = StubHTTP(body: try ServerProbeBackendTests.fixture("plex-identity"))
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        let client = client(http, gate: gate)
        let pending = Task { try await client.send(PlexRequest("/identity"), as: Identity.self) }
        await Task.yield()
        gate.settle(epoch: gate.epoch)
        await #expect(throws: APIError.self) { _ = try await pending.value }
        #expect(http.sent.isEmpty)
    }

    @Test func maintenance503IsTransient() async throws {
        for status in [503, 429] {
            let client = client(StubHTTP(status: status, body: Data("busy".utf8)))
            await #expect(throws: APIError.self) {
                do {
                    _ = try await client.send(PlexRequest("/identity"), as: Identity.self)
                } catch APIError.serverUnreachable {
                    throw APIError.serverUnreachable
                } catch {
                    Issue.record("status \(status) read as \(error)")
                    throw error
                }
            }
        }
    }

    @Test func unauthorizedAndOtherStatusesKeepTheirMeaning() async throws {
        let unauthorized = client(StubHTTP(status: 401))
        do {
            try await unauthorized.send(PlexRequest("/library/sections"))
            Issue.record("a 401 must throw")
        } catch APIError.unauthorized {
        }
        let missing = client(StubHTTP(status: 404))
        do {
            try await missing.send(PlexRequest("/nope"))
            Issue.record("a 404 must throw")
        } catch APIError.httpError(let code, _) {
            #expect(code == 404)
        }
    }

    @Test func containerEnvelopeUnwraps() async throws {
        let client = client(StubHTTP(body: try ServerProbeBackendTests.fixture("plex-identity")))
        let identity = try await client.send(PlexRequest("/identity"), as: Identity.self)
        #expect(identity.machineIdentifier == Self.machineID)
        #expect(identity.size == 0)
    }

    @Test func lenientHelpersReadStringsNumbersAndFlags() throws {
        struct Row: Decodable {
            let a: Int?, b: Int?, c: Bool?, d: Bool?, e: String?, f: Int?
            enum Keys: String, CodingKey { case a, b, c, d, e, f }
            init(from decoder: Decoder) throws {
                let k = try decoder.container(keyedBy: Keys.self)
                a = k.lenientInt(forKey: .a); b = k.lenientInt(forKey: .b)
                c = k.lenientBool(forKey: .c); d = k.lenientBool(forKey: .d)
                e = k.lenientString(forKey: .e); f = k.lenientInt(forKey: .f)
            }
        }
        let huge = try JSONDecoder().decode(Row.self, from: Data(#"{"a":"1e30","b":1e300,"f":" 42 "}"#.utf8))
        #expect(huge.a == nil)
        #expect(huge.b == nil)
        #expect(huge.f == 42)
        let row = try JSONDecoder().decode(Row.self, from: Data(#"{"a":"42","b":7.0,"c":1,"d":"false","e":12}"#.utf8))
        #expect(row.a == 42)
        #expect(row.b == 7)
        #expect(row.c == true)
        #expect(row.d == false)
        #expect(row.e == "12")
        #expect(row.f == nil)
    }

    @Test func favoritesCapabilityOffOnPlex() {
        #expect(PlexCapabilities.value.favorites == false)
        #expect(JellyfinCapabilities.for(.jellyfin).favorites)
        #expect(JellyfinCapabilities.for(.emby).favorites)
        #expect(SiloCapabilities.value.favorites)
        #expect(PlexCapabilities.value.offsetPaging)
        #expect(PlexCapabilities.value.letterIndex)
        #expect(PlexCapabilities.value.liveTV)
    }
}

import Testing
import Foundation
@testable import Sodalite

/// GDM discovery and manual entry for Plex, against fakes. The local PMS sits on loopback, where
/// the multicast question gets no answer, so the parser and the identity gate run without a network.
@MainActor
struct PlexDiscoveryTests {
    private let machineID = "c5b5b46d3741cb6dfd0e5aafcbbd95003b2fac6b"

    private func gdm(id: String? = nil, name: String = "Sodalite Plex Test", port: String = "32400",
                     type: String = "plex/media-server") -> Data {
        var lines = ["HTTP/1.0 200 OK", "Content-Type: \(type)", "Name: \(name)", "Port: \(port)",
                     "Version: 1.43.6.11212-fa660d0cd", "Updated-At: 1700000000"]
        lines.append("Resource-Identifier: \(id ?? machineID)")
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    private nonisolated struct NoPins: TrustPinStorage {
        func loadPins() -> [String: String] { [:] }
        func savePins(_ pins: [String: String]) {}
    }

    private nonisolated struct FakeTransport: PlexGDMTransport {
        let answers: [PlexGDMAnswer]
        func receive() -> AsyncStream<PlexGDMAnswer> {
            AsyncStream { continuation in
                for answer in answers { continuation.yield(answer) }
                continuation.finish()
            }
        }
    }

    private nonisolated final class FakeDetect: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [URL] = []
        let ids: [URL: String]
        init(ids: [URL: String]) { self.ids = ids }
        var asked: [URL] { lock.withLock { calls } }
        var detect: @Sendable (URL) async -> DiscoveredPlex? {
            { [self] url in
                lock.withLock { calls.append(url) }
                guard let id = ids[url] else { return nil }
                return DiscoveredPlex(machineIdentifier: id, version: "1.43", baseURL: url)
            }
        }
    }

    private func collect(_ discovery: PlexDiscovery) async -> [DiscoveredServer] {
        var found: [DiscoveredServer] = []
        for await server in discovery.discover() { found.append(server) }
        return found
    }

    @Test("a GDM answer reads name, port and id, and the sender is the address")
    func gdmAnswerParses() throws {
        let entry = try #require(PlexDiscovery.parse(gdm(), sender: "192.168.1.20"))
        #expect(entry.id == machineID)
        #expect(entry.name == "Sodalite Plex Test")
        #expect(entry.address == URL(string: "http://192.168.1.20:32400"))
    }

    @Test("an answer that is not a Plex media server parses to nothing")
    func gdmRejectsForeignAnswers() {
        #expect(PlexDiscovery.parse(gdm(type: "plex/media-player"), sender: "10.0.0.2") == nil)
        #expect(PlexDiscovery.parse(Data("HTTP/1.0 404 Not Found\r\n\r\n".utf8), sender: "10.0.0.2") == nil)
        #expect(PlexDiscovery.parse(gdm(port: "x"), sender: "10.0.0.2") == nil)
        #expect(PlexDiscovery.parse(Data([0xff, 0xfe, 0x00]), sender: "10.0.0.2") == nil)
    }

    @Test("a header name is read without regard to case")
    func gdmHeaderCase() throws {
        let text = "HTTP/1.0 200 OK\r\ncontent-type: plex/media-server\r\nname: Den\r\nport: 32400\r\nresource-identifier: abc\r\n\r\n"
        let entry = try #require(PlexDiscovery.parse(Data(text.utf8), sender: "10.0.0.3"))
        #expect(entry.id == "abc")
        #expect(entry.name == "Den")
    }

    @Test("an entry is listed only when its address answers /identity with the same id")
    func gdmEntryNeedsMatchingIdentity() async {
        let url = URL(string: "http://192.168.1.20:32400")!
        let liar = FakeDetect(ids: [url: "ffffffffffffffffffffffffffffffffffffffff"])
        let rejected = await collect(PlexDiscovery(
            transport: FakeTransport(answers: [PlexGDMAnswer(data: gdm(), sender: "192.168.1.20")]),
            detect: liar.detect))
        #expect(rejected.isEmpty)
        #expect(liar.asked == [url])

        let honest = FakeDetect(ids: [url: machineID.uppercased()])
        let listed = await collect(PlexDiscovery(
            transport: FakeTransport(answers: [PlexGDMAnswer(data: gdm(), sender: "192.168.1.20")]),
            detect: honest.detect))
        #expect(listed == [DiscoveredServer(id: machineID, name: "Sodalite Plex Test", address: url, backend: .plex)])
    }

    @Test("a repeated answer is probed and listed once")
    func gdmRepeatedAnswerOnce() async {
        let url = URL(string: "http://192.168.1.20:32400")!
        let detect = FakeDetect(ids: [url: machineID])
        let answer = PlexGDMAnswer(data: gdm(), sender: "192.168.1.20")
        let found = await collect(PlexDiscovery(
            transport: FakeTransport(answers: [answer, answer, answer]), detect: detect.detect))
        #expect(found.count == 1)
        #expect(detect.asked == [url])
    }

    @Test("a bare host is tried on Plex's port, a typed scheme gets it added")
    func bareHostTriesPlexPort() {
        let bare = DiscoveryCandidates.build(from: "192.168.1.20", ports: .plex)
        #expect(bare.contains(URL(string: "http://192.168.1.20:32400")!))
        let typed = DiscoveryCandidates.build(from: "https://plex.example.com", ports: .plex)
        #expect(typed.contains(URL(string: "https://plex.example.com:32400")!))
        #expect(typed.first == URL(string: "https://plex.example.com")!)
    }

    @Test("PlexProbe reads /identity with no token and names the machine")
    func probeReadsIdentity() async throws {
        let body = try ServerProbeBackendTests.fixture("plex-identity")
        let stub = PlexTVStub { _ in .init(body: body) }
        let found = try await PlexProbe.probe(URL(string: "http://127.0.0.1:32400")!, httpClient: stub)
        #expect(found.machineIdentifier == machineID)
        #expect(found.version == "1.43.6.11212-fa660d0cd")
        #expect(stub.sent.map(\.route) == ["GET /identity"])
        #expect(stub.sent.allSatisfy { $0.token == nil })
    }

    @Test("an answer without a machine id is not a Plex server")
    func probeRejectsOtherJSON() async {
        let stub = PlexTVStub { _ in .init(body: Data(#"{"Id":"abc","ServerName":"Jelly"}"#.utf8)) }
        let found = await PlexProbe.detect(URL(string: "http://127.0.0.1:8096")!, httpClient: stub)
        #expect(found == nil)
    }

    private func raceStub(plex: Bool) throws -> PlexTVStub {
        let identity = try ServerProbeBackendTests.fixture("plex-identity")
        let jelly = Data(#"{"Id":"abc123","ServerName":"Jelly","Version":"10.11.0","ProductName":"Jellyfin Server"}"#.utf8)
        return PlexTVStub { sent in
            switch sent.path {
            case "/identity": plex ? .init(body: identity) : .init(status: 404)
            case "/System/Info/Public": .init(body: jelly)
            default: .init(status: 404)
            }
        }
    }

    @Test("a host that answers as Plex and as Jellyfin is a Plex")
    func plexWinsOverJellyfin() async throws {
        let service = ServerDiscoveryService(httpClient: try raceStub(plex: true))
        let result = await service.discoverServer(input: "192.168.1.20")
        guard case .success(_, let info) = result else { Issue.record("no answer"); return }
        #expect(info.backend == .plex)
        #expect(info.id == machineID)
    }

    /// A host whose Silo answers after its Plex: answering first must not decide it.
    private nonisolated final class SlowSiloHost: HTTPClientProtocol, @unchecked Sendable {
        func requestData(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
            let fixture: String? = switch endpoint.path {
            case "/identity": "plex-identity"
            case "/api/v2/system/info": "system-info"
            case "/api/v2/system/identity": "system-identity"
            case "/api/v2/theme/branding": "branding"
            default: nil
            }
            let isSilo = endpoint.path.hasPrefix("/api/v2/")
            guard let fixture, (endpoint.path == "/identity") == (baseURL.port == 32400), !isSilo || baseURL.port == 8080 else {
                throw APIError.httpError(statusCode: 404, data: nil)
            }
            if isSilo { try await Task.sleep(for: .milliseconds(400)) }
            let url = baseURL.appending(path: endpoint.path)
            return (try ServerProbeBackendTests.fixture(fixture), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        func request<T: Decodable>(baseURL: URL, endpoint: APIEndpoint, headers: [String: String], responseType: T.Type) async throws -> T {
            throw APIError.invalidResponse
        }

        func request(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws {}
    }

    @Test("a host that answers as Plex and as Silo is a Silo, whichever answers first")
    func siloWinsOverPlex() async throws {
        let result = await ServerDiscoveryService(httpClient: SlowSiloHost()).discoverServer(input: "192.168.1.20")
        #expect(result.backend == .silo)
    }

    @Test("a host that is only Jellyfin stays Jellyfin")
    func jellyfinStillWorks() async throws {
        let service = ServerDiscoveryService(httpClient: try raceStub(plex: false))
        let result = await service.discoverServer(input: "192.168.1.20")
        #expect(result.backend == .jellyfin)
    }

    @Test("a known Plex record asks only Plex")
    func knownPlexAsksOnlyPlex() async throws {
        let stub = try raceStub(plex: true)
        let service = ServerDiscoveryService(httpClient: stub)
        let result = await service.discoverServer(input: "http://192.168.1.20:32400", backend: .plex)
        #expect(result.backend == .plex)
        #expect(stub.sent.allSatisfy { $0.path == "/identity" })
    }

    @Test("a typed Plex address opens the Plex sign-in with the server preselected")
    func manualPlexResultOpensPlexSignIn() async throws {
        let service = ServerDiscoveryService(httpClient: try raceStub(plex: true))
        let model = ServerAddressEntryViewModel(discoveryService: service, trustStore: ServerTrustStore(storage: NoPins()))
        model.serverAddress = "192.168.1.20"
        await model.connectToServer()
        let server = try #require(model.discoveredServer)
        #expect(server.backend == .plex)
        #expect(ServerSignInRoute(server) == .plex(serverID: machineID, serverName: server.name))
    }

    @Test("a Jellyfin or Silo record still goes to the user picker")
    func otherBackendsKeepUserPicker() {
        let jelly = JellyfinServer(id: "a", name: "J", url: URL(string: "http://h:8096")!, version: "1")
        #expect(ServerSignInRoute(jelly) == .userPicker(jelly))
    }
}

import Testing
import Foundation
@testable import Sodalite

/// The identity probe and manual entry, per backend (plan 4 task 2). Silo is asked at its own
/// `/api/v2`; Jellyfin keeps the exact requests it sent before.
@MainActor
struct ServerProbeBackendTests {
    private nonisolated final class BundleToken {}

    nonisolated static func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }

    /// The native id of the local Silo the fixtures were recorded from.
    nonisolated static let siloID = "10ccca5f-ccb4-4f5c-9120-4f4a4eb983ee"
    /// What the same server's `/api/v1/health` and its Jellyfin compat layer call themselves.
    nonisolated static let compatID = "b2d9e6c9-1237-5add-a687-5dae547ece33"

    /// Answers probe requests by path and writes down every path it was asked.
    private nonisolated final class PathStub: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String] = []
        let bodies: [String: Data]

        init(bodies: [String: Data]) { self.bodies = bodies }

        var paths: [String] { lock.withLock { asked } }

        var fetch: ServerProbe.Fetch {
            { [self] url, _ in
                lock.withLock { asked.append(url.path) }
                guard let body = bodies[url.path] else {
                    return .answered(Data("404 page not found".utf8),
                                     HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
                }
                return .answered(body, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
    }

    private func siloStub() throws -> PathStub {
        PathStub(bodies: [
            "/api/v2/system/info": try Self.fixture("system-info"),
            "/api/v2/system/identity": try Self.fixture("system-identity"),
            "/api/v1/health": Data(#"{"status":"ok","server_name":"Silo","server_id":"\#(Self.compatID)"}"#.utf8),
        ])
    }

    private let base = URL(string: "http://192.168.1.50:8080")!

    @Test("a Silo is known by /system/identity, never by /api/v1/health")
    func siloIdentityReadsSystemIdentityNotHealth() async throws {
        let stub = try siloStub()

        let ours = await ServerProbe.answer(base, backend: .silo, expectedServerID: Self.siloID, fetch: stub.fetch)
        #expect(ours == .ready)
        let upper = await ServerProbe.identity(
            base, backend: .silo, expectedServerID: Self.siloID.uppercased(), fetch: stub.fetch)
        #expect(upper == .matches)

        let health = await ServerProbe.answer(base, backend: .silo, expectedServerID: Self.compatID, fetch: stub.fetch)
        #expect(health.identity == .otherServer)
        #expect(!health.isReady)
        let healthIdentity = await ServerProbe.identity(
            base, backend: .silo, expectedServerID: Self.compatID, fetch: stub.fetch)
        #expect(healthIdentity == .otherServer)

        #expect(!stub.paths.contains("/api/v1/health"))
        #expect(stub.paths.contains("/api/v2/system/identity"))
        #expect(stub.paths.contains("/api/v2/system/info"))
    }

    @Test("a Silo that answers another api_major is not ready")
    func siloReadinessNeedsAPIMajorTwo() async throws {
        let stub = PathStub(bodies: [
            "/api/v2/system/info": Data(#"{"server_version":"x","api_major":3}"#.utf8),
            "/api/v2/system/identity": try Self.fixture("system-identity"),
        ])
        let answer = await ServerProbe.answer(base, backend: .silo, expectedServerID: Self.siloID, fetch: stub.fetch)
        #expect(answer.identity == .matches)
        #expect(!answer.isReady)
    }

    @Test("Jellyfin is asked exactly what it was asked before")
    func jellyfinProbeUnchanged() async throws {
        let id = "0f1e2d3c4b5a69788796a5b4c3d2e1f0"
        let stub = PathStub(bodies: [
            "/System/Info/Public": Data(#"{"Id":"\#(id)","ServerName":"Home"}"#.utf8),
            "/Users/Public": Data("[]".utf8),
        ])
        let jellyfin = URL(string: "http://192.168.1.50:8096")!

        let answer = await ServerProbe.answer(jellyfin, backend: .jellyfin, expectedServerID: id, fetch: stub.fetch)
        #expect(answer == .ready)
        #expect(Set(stub.paths) == ["/System/Info/Public", "/Users/Public"])

        let identity = await ServerProbe.identity(jellyfin, backend: .jellyfin, expectedServerID: id, fetch: stub.fetch)
        #expect(identity == .matches)
        #expect(stub.paths.filter { $0 == "/System/Info/Public" }.count == 2)
        #expect(stub.paths.count == 3)

        #expect(ServerProbe.identityPath(for: .jellyfin) == "System/Info/Public")
        #expect(ServerProbe.readinessPath(for: .jellyfin) == "Users/Public")
        // Jellyfin ids still compare without dashes or case.
        #expect(ServerProbe.isSameServer("0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0", id))
    }

    // MARK: Manual entry

    /// A Silo host: native API on 8080, the Jellyfin compat layer on 8096 under another id.
    private nonisolated final class SiloHostClient: HTTPClientProtocol, @unchecked Sendable {
        let siloPort: Int?
        let jellyfinPort: Int?
        init(siloPort: Int?, jellyfinPort: Int?) {
            self.siloPort = siloPort
            self.jellyfinPort = jellyfinPort
        }

        func request<T: Decodable>(
            baseURL: URL, endpoint: APIEndpoint, headers: [String: String], responseType: T.Type
        ) async throws -> T { throw APIError.invalidResponse }

        func request(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws {}

        func requestData(
            baseURL: URL, endpoint: APIEndpoint, headers: [String: String]
        ) async throws -> (Data, HTTPURLResponse) {
            let url = baseURL.appending(path: endpoint.path)
            let port = baseURL.port
            let body: Data
            if port != nil, port == siloPort, endpoint.path == "/api/v2/system/info" {
                body = try ServerProbeBackendTests.fixture("system-info")
            } else if port != nil, port == siloPort, endpoint.path == "/api/v2/system/identity" {
                body = try ServerProbeBackendTests.fixture("system-identity")
            } else if port != nil, port == siloPort, endpoint.path == "/api/v2/theme/branding" {
                body = try ServerProbeBackendTests.fixture("branding")
            } else if port != nil, port == jellyfinPort, endpoint.path == "/System/Info/Public" {
                body = Data(#"{"ServerName":"Silo","Version":"12.1.0","ProductName":"Jellyfin Server","Id":"\#(ServerProbeBackendTests.compatID)"}"#.utf8)
            } else if port != nil, port == siloPort || port == jellyfinPort {
                throw APIError.httpError(statusCode: 404, data: Data("404 page not found".utf8))
            } else {
                throw APIError.serverUnreachable
            }
            return (body, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private final class NoPinStorage: TrustPinStorage, @unchecked Sendable {
        nonisolated func loadPins() -> [String: String] { [:] }
        nonisolated func savePins(_ pins: [String: String]) {}
    }

    @Test("a typed Silo host becomes a Silo record, even though its compat layer answers as Jellyfin")
    func manualEntryPrefersSiloOnSiloHost() async throws {
        let service = ServerDiscoveryService(httpClient: SiloHostClient(siloPort: 8080, jellyfinPort: 8096))
        let vm = ServerAddressEntryViewModel(
            discoveryService: service, trustStore: ServerTrustStore(storage: NoPinStorage()))
        vm.serverAddress = "192.168.1.50"

        await vm.connectToServer()

        let server = try #require(vm.discoveredServer)
        #expect(server.backend == .silo)
        #expect(server.id == Self.siloID)
        #expect(server.version == "f87aae6a")
        #expect(server.name == "Silo")
        #expect(server.url.absoluteString == "http://192.168.1.50:8080")
    }

    @Test("a Jellyfin host still becomes a Jellyfin record")
    func manualEntryKeepsJellyfinOnJellyfinHost() async throws {
        let service = ServerDiscoveryService(httpClient: SiloHostClient(siloPort: nil, jellyfinPort: 8096))
        let result = await service.discoverServer(input: "192.168.1.50")

        guard case .success(let url, let info) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(info.backend == .jellyfin)
        #expect(result.backend == .jellyfin)
        #expect(info.id == Self.compatID)
        #expect(url.absoluteString == "http://192.168.1.50:8096")
    }

    @Test("a bare host is also tried on Silo's port 8080, beside Jellyfin's 8096")
    func bareHostTriesSiloPortToo() async throws {
        let service = ServerDiscoveryService(httpClient: SiloHostClient(siloPort: 8080, jellyfinPort: nil))
        let candidates = service.siloCandidateURLs(from: "192.168.1.50").map(\.absoluteString)
        #expect(candidates.contains("http://192.168.1.50:8080"))
        #expect(service.siloCandidateURLs(from: "silo.example.com").map(\.absoluteString)
            .contains("http://silo.example.com:8080"))
        // Jellyfin's own list is untouched.
        #expect(service.buildCandidateURLs(from: "192.168.1.50").map(\.absoluteString).contains("http://192.168.1.50:8096"))
        #expect(!service.buildCandidateURLs(from: "192.168.1.50").map(\.absoluteString).contains("http://192.168.1.50:8080"))

        let result = await service.discoverServer(input: "192.168.1.50")
        guard case .success(let url, let info) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(info.backend == .silo)
        #expect(url.absoluteString == "http://192.168.1.50:8080")
    }

    /// A NAS mid-migration: Jellyfin on 8096, a Silo on 8080. Editing the Jellyfin record's address
    /// must find that Jellyfin, not the Silo discovery would prefer for an unknown host.
    @Test("a Jellyfin record's address edit ignores a Silo on the same host")
    func jellyfinRecordEditIgnoresSiloOnSameHost() async throws {
        let service = ServerDiscoveryService(httpClient: SiloHostClient(siloPort: 8080, jellyfinPort: 8096))
        let discover = ServerAddressResolution.server(
            service, expectedServerID: Self.compatID, backend: .jellyfin)

        let outcome = await ServerAddressResolution.resolve("192.168.1.50", discover: discover)

        #expect(outcome == .resolved(URL(string: "http://192.168.1.50:8096")!))

        // A Silo record's edit on the same host finds the Silo.
        let silo = ServerAddressResolution.server(service, expectedServerID: Self.siloID, backend: .silo)
        #expect(await ServerAddressResolution.resolve("192.168.1.50", discover: silo)
            == .resolved(URL(string: "http://192.168.1.50:8080")!))
    }
}

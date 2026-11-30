import Foundation
import Testing
@testable import Sodalite

/// The shared response cache keys by URL alone. Silo scopes an answer by its profile headers, so a
/// Silo answer is neither read from it nor left in it; Jellyfin's requests keep the cache as before
/// (final review F5).
@Suite("Response cache scope", .serialized)
struct ResponseCacheScopeTests {
    nonisolated final class CachingStub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var profiles: [String?] = []
        private static let lock = NSLock()

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            Self.lock.withLock { Self.profiles.append(request.value(forHTTPHeaderField: "X-Profile-Id")) }
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": "application/json", "ETag": "\"v1\"", "Cache-Control": "max-age=3600",
            ])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
            client?.urlProtocol(self, didLoad: Data(#"{"sections":[]}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private struct Endpoint: APIEndpoint {
        var path: String
        var method: HTTPMethod { .get }
        var bypassesResponseCache: Bool
    }

    private func http(_ cache: URLCache) -> HTTPClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CachingStub.self]
        config.urlCache = cache
        config.requestCachePolicy = .reloadRevalidatingCacheData
        return HTTPClient(session: URLSession(configuration: config))
    }

    @Test func onlyAScopedEndpointChangesThePolicy() throws {
        let client = HTTPClient(session: URLSession(configuration: .ephemeral))
        let base = URL(string: "https://cache.example.com")!
        let scoped = try client.buildRequest(baseURL: base, endpoint: Endpoint(path: "/api/v2/home/sections", bypassesResponseCache: true), headers: [:])
        let plain = try client.buildRequest(baseURL: base, endpoint: JellyfinEndpoint.sessionLogout, headers: [:])
        #expect(scoped.cachePolicy == .reloadIgnoringLocalCacheData)
        #expect(plain.cachePolicy == .useProtocolCachePolicy)
    }

    @MainActor
    @Test func siloAnswersStayOutOfTheCache() async throws {
        let cache = URLCache(memoryCapacity: 1 << 20, diskCapacity: 0, directory: nil)
        let client = SiloClient(httpClient: http(cache), deviceID: "device-1")
        client.baseURL = URL(string: "https://silo-cache-scope.example.com")!
        client.accessToken = "access"
        CachingStub.profiles = []

        client.profileID = "parent"
        _ = try await client.sendData(SiloRequest("home/sections", scope: .profile))
        client.profileID = "child"
        _ = try await client.sendData(SiloRequest("home/sections", scope: .profile))

        // Both profiles reached the server; neither answer was served from or left in the cache.
        #expect(CachingStub.profiles == ["parent", "child"])
        let url = URL(string: "https://silo-cache-scope.example.com/api/v2/home/sections")!
        #expect(cache.cachedResponse(for: URLRequest(url: url)) == nil)
    }

    /// The control: the same stub caches a Jellyfin-shaped request, so the test above measures the
    /// bypass and not a stub that never caches.
    @Test func otherAnswersStillCache() async throws {
        let cache = URLCache(memoryCapacity: 1 << 20, diskCapacity: 0, directory: nil)
        let base = URL(string: "https://jelly-cache-scope.example.com")!
        _ = try await http(cache).requestData(baseURL: base, endpoint: Endpoint(path: "/Users/u/Items", bypassesResponseCache: false), headers: [:])
        #expect(cache.cachedResponse(for: URLRequest(url: base.appendingPathComponent("/Users/u/Items"))) != nil)
    }
}

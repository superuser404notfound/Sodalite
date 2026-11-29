import Foundation
import Testing
@testable import Sodalite

@MainActor
struct ImageAuthTests {
    private func registry() -> ServerSessionRegistry {
        let http = HTTPClient()
        let live = JellyfinClient(httpClient: http)
        live.baseURL = URL(string: "http://nas:8096")
        live.accessToken = "tok-a"
        let registry = ServerSessionRegistry(activeClient: live, httpClient: http)
        registry.apply(
            active: (JellyfinServer(id: "a", name: "A", internalURL: URL(string: "http://nas:8096"), externalURL: nil), "u-a"),
            secondaries: [ParticipantCandidate(
                server: JellyfinServer(id: "b", name: "B", internalURL: URL(string: "http://nas:8097"), externalURL: nil),
                credential: SessionCredential(userID: "u-b", token: "tok-b"))],
            baseURL: { $0.url })
        return registry
    }

    @Test func sameHostDifferentPortGetsItsOwnToken() {
        let auth = ImageAuth.snapshot(registry())
        #expect(auth.authorization(for: URL(string: "http://nas:8096/Items/1/Images/Primary")!)?.token == "tok-a")
        #expect(auth.authorization(for: URL(string: "http://nas:8097/Items/1/Images/Primary")!)?.token == "tok-b")
    }

    @Test func foreignHostsGetNothing() {
        let auth = ImageAuth.snapshot(registry())
        #expect(auth.authorization(for: URL(string: "https://image.tmdb.org/t/p/w500/x.jpg")!)?.token == nil)
        #expect(auth.authorization(for: URL(string: "http://nas:9000/x")!)?.token == nil)
    }

    @Test func defaultPortsMatchImplicitly() {
        let auth = ImageAuth([jellyfinImageAuth("https://jf.example", "tok")])
        #expect(auth.authorization(for: URL(string: "https://jf.example/Items/1")!)?.token == "tok")
        #expect(auth.authorization(for: URL(string: "https://jf.example:443/Items/1")!)?.token == "tok")
        #expect(auth.authorization(for: URL(string: "http://jf.example/Items/1")!)?.token == nil)
    }

    /// Review focus (Plan 1, Task 7): two combined servers behind one host, told apart by path.
    /// Each artwork request carries its own server's token, under the header its backend names,
    /// and never the other one's.
    @Test func imageAuthPicksEachServersOwnHeaderAndToken() throws {
        func backend(_ id: String, _ base: String, _ token: String) -> any MediaBackend {
            let url = URL(string: base)!
            return BackendFactory.make(
                server: JellyfinServer(id: id, name: id, internalURL: url, externalURL: nil),
                baseURL: url, httpClient: HTTPClient(), routeGate: nil, token: token)
        }
        let backends = [
            backend("a", "https://media.example.com/jfA", "tok-a"),
            backend("b", "https://media.example.com/jfB/", "tok-b"),
        ]
        let auth = ImageAuth(backends.compactMap { $0.imageAuthorization() })
        let urlA = URL(string: "https://media.example.com/jfA/Items/1/Images/Primary")!
        let urlB = URL(string: "https://media.example.com/jfB/Items/1/Images/Primary")!

        let a = try #require(auth.authorization(for: urlA))
        #expect(a.headerName == "X-Emby-Token")
        #expect(a.token == "tok-a")
        let b = try #require(auth.authorization(for: urlB))
        #expect(b.headerName == "X-Emby-Token")
        #expect(b.token == "tok-b")

        #expect(ImageCache.request(for: urlA, auth: auth).value(forHTTPHeaderField: "X-Emby-Token") == "tok-a")
        #expect(ImageCache.request(for: urlB, auth: auth).value(forHTTPHeaderField: "X-Emby-Token") == "tok-b")
        let neither = URL(string: "https://media.example.com/jfC/Items/1/Images/Primary")!
        #expect(auth.authorization(for: neither) == nil)
        #expect(ImageCache.request(for: neither, auth: auth).value(forHTTPHeaderField: "X-Emby-Token") == nil)
    }

    /// The header comes from the backend, so another backend's name reaches the request as is.
    @Test func imageRequestUsesTheBackendsHeaderName() {
        let auth = ImageAuth([ImageAuthorization(
            baseURL: URL(string: "http://nas:32400")!, headerName: "X-Other-Token", token: "tok-o")])
        let request = ImageCache.request(for: URL(string: "http://nas:32400/photo/1")!, auth: auth)
        #expect(request.value(forHTTPHeaderField: "X-Other-Token") == "tok-o")
        #expect(request.value(forHTTPHeaderField: "X-Emby-Token") == nil)
    }
}

/// A Jellyfin image authorization for the matching tests.
func jellyfinImageAuth(_ base: String, _ token: String) -> ImageAuthorization {
    ImageAuthorization(baseURL: URL(string: base)!, headerName: "X-Emby-Token", token: token)
}

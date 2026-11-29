import Foundation
import Testing
@testable import Sodalite

@Suite("Backend kind") struct BackendKindTests {
    @Test("Jellyfin and Emby both run on the Jellyfin backend")
    func dialectsShareBackend() {
        #expect(ServerKind.jellyfin.backend == .jellyfin)
        #expect(ServerKind.emby.backend == .jellyfin)
    }

    @Test("a stored record round-trips without a new key, so older builds still read it")
    func recordWireFormatUnchanged() throws {
        let server = JellyfinServer(
            id: "a", name: "Home", internalURL: URL(string: "http://10.0.0.2:8096"), externalURL: nil, kind: .emby)
        let data = try JSONEncoder().encode(server)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["id", "name", "internalURL", "url", "kind"])
        #expect(try JSONDecoder().decode(JellyfinServer.self, from: data).backend == .jellyfin)
    }
}

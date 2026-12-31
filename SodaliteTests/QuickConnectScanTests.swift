import Foundation
import Testing
@testable import Sodalite

/// Sodalite#297: the QR code beside a Quick Connect code.
@MainActor
struct QuickConnectScanTests {
    @Test("Jellyfin's page opens with the code filled in, below a subpath too", arguments: [
        ("http://10.0.0.5:8096", "http://10.0.0.5:8096/web/#/quickconnect?code=123456"),
        ("https://tv.example.com/", "https://tv.example.com/web/#/quickconnect?code=123456"),
        ("https://me:secret@tv.example.com", "https://tv.example.com/web/#/quickconnect?code=123456"),
        ("https://example.com/jellyfin", "https://example.com/jellyfin/web/#/quickconnect?code=123456"),
    ])
    func jellyfinPage(server: String, page: String) throws {
        let url = try #require(URL(string: server))
        #expect(JellyfinAuthService.quickConnectPage(server: url, code: "123456")?.absoluteString == page)
    }

    @Test("a server that names its own page is scanned there")
    func namedPage() {
        let page = URL(string: "https://silo.example.com/activate?code=1")
        #expect(QuickConnectCode(secret: "s", code: "1", verificationURL: page).scanURL == page)
        #expect(QuickConnectCode(secret: "s", code: "1").scanURL == nil)
    }
}

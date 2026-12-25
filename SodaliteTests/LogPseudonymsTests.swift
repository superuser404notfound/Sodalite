import Foundation
import Testing
@testable import Sodalite

/// A shared log must not say who watches or where the server lives. Hosts here are unique per test,
/// because a registered host stays registered for the life of the process.
@Suite("Diagnostic log pseudonyms")
struct LogPseudonymsTests {

    private func register(_ url: String) { LogHostAliases.register(URL(string: url)) }

    @Test("a public server host becomes its alias, port and path survive")
    func publicHost() {
        register("https://jelly.pseudonym-a.example:8920")
        let alias = LogHostAliases.alias(for: "jelly.pseudonym-a.example")
        #expect(LogHostAliases.apply(to: "GET https://jelly.pseudonym-a.example:8920/Items/42 -> 500")
            == "GET https://\(alias):8920/Items/42 -> 500")
        #expect(LogHostAliases.apply(to: "reachable at jelly.pseudonym-a.example") == "reachable at \(alias)")
        #expect(LogHostAliases.apply(to: "url=https%3A%2F%2Fjelly.pseudonym-a.example%2Fweb")
            == "url=https%3A%2F%2F\(alias)%2Fweb")
    }

    @Test("a host typed in capitals is found in both spellings and has one alias")
    func capitals() {
        register("https://Jelly.Pseudonym-B.example")
        let alias = LogHostAliases.alias(for: "jelly.pseudonym-b.example")
        #expect(LogHostAliases.apply(to: "Jelly.Pseudonym-B.example jelly.pseudonym-b.example") == "\(alias) \(alias)")
    }

    @Test("LAN addresses stay readable", arguments: [
        "http://192.168.77.5:8096", "http://jelly-pseudonym.local:8096", "http://pseudonymnas:8096",
        "https://192-168-77-6.0123456789abcdef0123456789abcdef.plex.direct:32400",
    ])
    func lanStays(url: String) {
        register(url)
        #expect(LogHostAliases.apply(to: "GET \(url)/x") == "GET \(url)/x")
    }

    @Test("a host nobody registered stays readable")
    func foreignHost() {
        #expect(LogHostAliases.apply(to: "GET https://image.tmdb.org/t/p/x.jpg") == "GET https://image.tmdb.org/t/p/x.jpg")
    }

    @Test("a public address does not match inside a longer one")
    func addressBoundary() {
        register("http://203.0.113.4:8096")
        let alias = LogHostAliases.alias(for: "203.0.113.4")
        #expect(LogHostAliases.apply(to: "203.0.113.45 203.0.113.4:8096") == "203.0.113.45 \(alias):8096")
    }

    @Test("a host inside a longer, unrelated one stays, the own domain behind a dot goes")
    func nameBoundary() {
        register("https://pseudonym-d.example")
        let alias = LogHostAliases.alias(for: "pseudonym-d.example")
        for foreign in ["notpseudonym-d.example", "my-pseudonym-d.example", "pseudonym-d.examples"] {
            #expect(LogHostAliases.apply(to: foreign) == foreign)
        }
        #expect(LogHostAliases.apply(to: "auth.pseudonym-d.example->x") == "auth.\(alias)->x")
    }

    @Test("a half typed LAN address is not taken out of the full one")
    func partialAddress() {
        register("http://192.168.78")
        #expect(LogHostAliases.apply(to: "http://192.168.78.50:8096") == "http://192.168.78.50:8096")
    }

    @Test("a redirect to a sibling of the server is hidden, one to an image host is not")
    func redirects() {
        let server = URL(string: "https://tv.pseudonym-e.example/a")
        register("https://tv.pseudonym-e.example")
        LogHostAliases.registerRedirect(from: server, to: URL(string: "https://auth.pseudonym-e.example/login"))
        LogHostAliases.registerRedirect(from: server, to: URL(string: "https://images.pseudonym-cdn.example/p.jpg"))
        #expect(LogHostAliases.apply(to: "auth.pseudonym-e.example")
            == LogHostAliases.alias(for: "auth.pseudonym-e.example"))
        #expect(LogHostAliases.apply(to: "images.pseudonym-cdn.example") == "images.pseudonym-cdn.example")
    }

    @Test("the public address in a plex.direct name goes, although the redactor took its hash first")
    func plexDirect() {
        let url = "https://203-0-113-9.0123456789abcdef0123456789abcdef.plex.direct:32400"
        register(url)
        let line = LogHostAliases.apply(to: LogRedaction.redact("GET \(url)/identity"))
        #expect(!line.contains("203-0-113-9"))
        #expect(line.hasSuffix(":32400/identity"))
    }

    @Test("the alias is applied on the way into the buffer")
    @MainActor
    func tapAppliesAlias() async {
        register("https://jelly.pseudonym-c.example")
        let tap = LogTap()
        tap.note("[test] https://jelly.pseudonym-c.example/x?api_key=9f2c1ab34de5470f")
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(tap.lines.contains { $0.contains("host-") && $0.contains("api_key=<redacted>") })
        #expect(!tap.lines.contains { $0.contains("pseudonym-c") })
    }

    @Test("an item id becomes one alias in every spelling")
    func itemIDs() {
        let id = "0ed2bbfa3d4c880c78c195fa1a91ba25"
        let dashed = "0ED2BBFA-3D4C-880C-78C1-95FA1A91BA25"
        let alias = LogIDAliases.alias(for: id)
        #expect(LogIDAliases.apply(to: "GET /Videos/\(id)/stream.mkv?MediaSourceId=\(id)&Static=true")
            == "GET /Videos/\(alias)/stream.mkv?MediaSourceId=\(alias)&Static=true")
        #expect(LogIDAliases.apply(to: "from=\(id) to=\(dashed)") == "from=\(alias) to=\(alias)")
        #expect(LogIDAliases.apply(to: "url=%2FVideos%2F\(id)%2Fstream") == "url=%2FVideos%2F\(alias)%2Fstream")
        #expect(LogIDAliases.apply(to: "url=%252FVideos%252F\(id)%252Fstream") == "url=%252FVideos%252F\(alias)%252Fstream")
        #expect(LogIDAliases.apply(to: alias) == alias)
    }

    @Test("a shortened live id still pairs with the full one in the log")
    @MainActor
    func liveTokenPairs() {
        let id = "0ed2bbfa3d4c880c78c195fa1a91ba25"
        let tail = PlayerViewModel.liveLogToken(id).dropFirst()
        #expect(tail.count == 8)
        #expect(LogIDAliases.apply(to: "path=/LiveTv/LiveStreamFiles/\(id)/stream.ts").contains("id-\(tail)/"))
        #expect(PlayerViewModel.liveLogToken("channel_\(id)").hasSuffix(tail))
    }

    @Test("longer hex, short ids and plain text stay", arguments: [
        "0ed2bbfa3d4c880c78c195fa1a91ba25ff", "efaccea4c0d98a74aac6b77c9c8fff487346839b", "server abcdef12",
        "Items/4711 offset=1048576 dur=5400.250", "x0ed2bbfa3d4c880c78c195fa1a91ba25", "Jürgen läuft um die Häuser, 23:15 Uhr",
    ])
    func idBoundary(line: String) {
        #expect(LogIDAliases.apply(to: line) == line)
    }

    @Test("the id alias is applied on the way into the buffer")
    @MainActor
    func tapAliasesIDs() async {
        let id = "7c1e5a90d3b24f6881aa02de94c7b315"
        let tap = LogTap()
        tap.note("[NextEp] start_playback_enter id=\(id)")
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(tap.lines.contains { $0.hasSuffix("id=\(LogIDAliases.alias(for: id))") })
        #expect(!tap.lines.contains { $0.contains(id) })
    }

    @Test("the launch line names neither the server nor the profile")
    @MainActor
    func launchLine() {
        let server = JellyfinServer(id: "abcdef1234567890", name: "Smith Family", url: URL(string: "http://10.0.0.2:8096")!)
        #expect(!RestoreOutcome.picker(server: server, syncSeerr: false).logDescription.contains("Smith"))
        #expect(LogName.server(server.id) == "server abcdef12")
        #expect(LogName.profile("u1", serverID: server.id)
            == "profile \(ProfileKey(serverID: server.id, userID: "u1").fingerprint)")
    }

    /// The names went into the log one interpolation at a time, so the next one is caught here.
    @Test("no log line interpolates a server's or a profile's name")
    func sourcesNameNobody() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sodalite")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        let name = /\\\([^)]*\b(server|user|activeUser|entry|person|profile|remembered|resumable|recovered|successor|resource)\.(name|serverName|title)\b/
        var scanned = 0
        var offenders: [String] = []
        for case let file as URL in files where file.pathExtension == "swift" {
            scanned += 1
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains("sessionNote(") || line.contains("LogTap.shared.note(") {
                // A call that ends on its own line is that line, else the next few belong to it.
                let call = line.hasSuffix(")") ? line : lines[index ..< min(index + 6, lines.count)].joined(separator: "\n")
                if call.contains(name) { offenders.append("\(file.lastPathComponent):\(index + 1)") }
            }
        }
        #expect(scanned > 100)
        #expect(offenders.isEmpty)
    }
}

import Foundation
import Testing
@testable import Sodalite

/// The import against plex.tv and the local test server. Run with
///
///     TEST_RUNNER_SODALITE_PLEX_URL=http://127.0.0.1:32400
///     TEST_RUNNER_SODALITE_PLEX_TOKEN=… (account A, owns the test server)
///     TEST_RUNNER_SODALITE_PLEX_HOME_PIN=… (the Home user Kids' PIN)
///
/// Skipped without them. A fresh install identity per run, like `PlexAccountLiveTests`; no wrong PIN
/// is ever sent, so Kids never locks.
nonisolated enum PlexLiveServer {
    static var url: URL? {
        ProcessInfo.processInfo.environment["SODALITE_PLEX_URL"].flatMap { $0.isEmpty ? nil : URL(string: $0) }
    }
}

@Suite("Plex live server", .serialized,
       .enabled(if: PlexAccountLiveConfig.current != nil && PlexLiveServer.url != nil))
@MainActor
struct PlexLiveServerTests {

    private static let serverID = "c5b5b46d3741cb6dfd0e5aafcbbd95003b2fac6b"
    private static let ownerAccountID = "910126640"
    private static let kidsID = "910148789"

    private let config = PlexAccountLiveConfig.current!

    private func importedContainer() async throws -> DependencyContainer {
        let deviceID = "sodalite-live-" + UUID().uuidString
        let keyStore = PlexTestKeyStore()
        let container = DependencyContainer(keychainService: InMemoryKeychain(), httpClient: RecordingHTTPClient())
        container.plexAccountClientOverride = { PlexAccountClient(deviceID: deviceID, keyStore: keyStore) }
        let client = container.plexAccountClient()
        let token = PlexAccountToken(accountID: Self.ownerAccountID, token: config.ownerToken, expiresAt: nil)
        let servers = try await client.servers(token: token.token)
        let users = try await client.homeUsers(token: token.token)
        try await container.importPlexAccount(token: token, servers: servers, homeUsers: users)
        return container
    }

    /// `GET /library/sections` on the local server with a stored token, as the backend will send it.
    private func sectionCount(token: String) async throws -> Int {
        let url = try #require(PlexLiveServer.url).appendingPathComponent("library/sections")
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let container = object?["MediaContainer"] as? [String: Any]
        return (container?["Directory"] as? [Any])?.count ?? 0
    }

    @Test func importSeesOwnedServer() async throws {
        let container = try await importedContainer()
        let record = try #require(container.listKnownServers().first { $0.id == Self.serverID })
        #expect(record.backend == .plex)
        #expect(record.owned == true)
        #expect(record.plexConnections?.isEmpty == false)

        let owner = try #require(container.listRememberedUsers(serverID: Self.serverID).first { $0.id == Self.ownerAccountID })
        #expect(owner.accountID == "plex:\(Self.ownerAccountID)")
        #expect(try await sectionCount(token: owner.token) == 2)

        // Kids has a Home PIN: listed, locked, no token until entered.
        let kids = try #require(container.listRememberedUsers(serverID: Self.serverID).first { $0.id == Self.kidsID })
        #expect(kids.asksServerPIN)
        #expect(kids.token.isEmpty)
    }

    /// Kids entered with the right PIN gets its own server token, which sees only what was shared
    /// with Kids (Movies).
    @Test(.enabled(if: PlexAccountLiveConfig.current?.homePIN != nil))
    func kidsEnteredWithPINSeesOnlyItsShare() async throws {
        let container = try await importedContainer()
        let server = try #require(container.listKnownServers().first { $0.id == Self.serverID })
        let pin = try #require(config.homePIN)
        #expect(await container.unlockPlexProfile(Self.kidsID, server: server, pin: pin) == .unlocked)
        let kids = try #require(container.listRememberedUsers(serverID: Self.serverID).first { $0.id == Self.kidsID })
        #expect(!kids.token.isEmpty)
        #expect(try await sectionCount(token: kids.token) == 1)
    }
}

import Foundation
import Testing
@testable import Sodalite

nonisolated struct PlexAccountLiveConfig: Sendable {
    let ownerToken: String
    let friendToken: String?
    let homePIN: String?

    static var current: PlexAccountLiveConfig? {
        let env = ProcessInfo.processInfo.environment
        guard let owner = env["SODALITE_PLEX_TOKEN"], !owner.isEmpty else { return nil }
        return PlexAccountLiveConfig(
            ownerToken: owner,
            friendToken: env["SODALITE_PLEX_FRIEND_TOKEN"].flatMap { $0.isEmpty ? nil : $0 },
            homePIN: env["SODALITE_PLEX_HOME_PIN"].flatMap { $0.isEmpty ? nil : $0 }
        )
    }
}

/// plex.tv itself, with the test accounts' legacy tokens. Run with
///
///     TEST_RUNNER_SODALITE_PLEX_TOKEN=… (account A, owns the test server)
///     TEST_RUNNER_SODALITE_PLEX_FRIEND_TOKEN=… (account B, the server is shared with it)
///     TEST_RUNNER_SODALITE_PLEX_HOME_PIN=… (the Home user Kids' PIN)
///
/// Skipped without them. Each test makes a handful of requests and never loops, because plex.tv
/// rate-limits; none sends a wrong PIN, so the Home user never locks.
@Suite("Plex account live", .serialized, .enabled(if: PlexAccountLiveConfig.current != nil))
@MainActor
struct PlexAccountLiveTests {
    /// The test server's `machineIdentifier`.
    private static let serverID = "c5b5b46d3741cb6dfd0e5aafcbbd95003b2fac6b"
    private static let ownerAccountID = "910126640"
    private static let kidsUUID = "ca3f1c7f9bacea4a"

    private nonisolated final class MemoryKeyStore: PlexDeviceKeyStore, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Data?
        func loadKey() -> Data? { lock.withLock { stored } }
        func saveKey(_ data: Data) { lock.withLock { stored = data } }
    }

    private let config = PlexAccountLiveConfig.current!

    /// A fresh install: its own client identifier and key, so a run never touches the identity
    /// the stored legacy tokens were issued to.
    private func freshClient() -> PlexAccountClient {
        PlexAccountClient(deviceID: "sodalite-live-" + UUID().uuidString, keyStore: MemoryKeyStore())
    }

    @Test func resourcesListTheTestServer() async throws {
        let servers = try await freshClient().servers(token: config.ownerToken)
        let server = try #require(servers.first { $0.clientIdentifier == Self.serverID })
        #expect(server.owned == true)
        #expect(server.accessToken?.isEmpty == false)
        #expect(!server.connections.isEmpty)
        #expect(servers.allSatisfy { $0.isServer })
    }

    @Test func friendSeesSharedServer() async throws {
        let friendToken = try #require(config.friendToken)
        let client = freshClient()
        let owner = try #require(try await client.servers(token: config.ownerToken).first { $0.clientIdentifier == Self.serverID })
        let shared = try #require(try await client.servers(token: friendToken).first { $0.clientIdentifier == Self.serverID })
        #expect(shared.owned == false)
        #expect(shared.sourceTitle?.isEmpty == false)
        let sharedToken = try #require(shared.accessToken)
        #expect(sharedToken != owner.accessToken)
        #expect(sharedToken != friendToken)
    }

    @Test func homeUsersListKids() async throws {
        let client = freshClient()
        let users = try await client.homeUsers(token: config.ownerToken)
        let kids = try #require(users.first { $0.uuid == Self.kidsUUID })
        #expect(kids.protected)
        #expect(kids.restricted)
        #expect(!kids.admin)
        #expect(users.contains { $0.admin && $0.id == Self.ownerAccountID })

        let pin = try #require(config.homePIN)
        guard case .switched(let kidsToken) = try await client.switchUser(uuid: Self.kidsUUID, pin: pin, token: config.ownerToken) else {
            Issue.record("the right PIN must switch")
            return
        }
        // Kids is shared only the Movies library of the test server, which its own resources show.
        let kidsServers = try await client.servers(token: kidsToken)
        let server = try #require(kidsServers.first { $0.clientIdentifier == Self.serverID })
        #expect(server.accessToken?.isEmpty == false)
    }

    /// The whole device-key flow against plex.tv: a code created with the install's key, entered
    /// for account A (plex.tv/link, done here with A's token the way plexapi's `link` does it), a
    /// signed poll that gets a Plex JWT, a refresh with a fresh nonce, and the refreshed JWT used
    /// for the server list. Each run adds one "Sodalite" device to account A.
    @Test func deviceKeySignInAndRefresh() async throws {
        let client = freshClient()
        let code = try await client.startSignIn()
        #expect(code.code.count == 4)
        #expect(try await client.pollSignIn(code) == nil)

        try await link(code.code, token: config.ownerToken)

        let token = try #require(try await client.pollSignIn(code))
        #expect(token.accountID == Self.ownerAccountID)
        #expect(token.token != config.ownerToken)
        let expiry = try #require(token.expiresAt)
        #expect(expiry.timeIntervalSinceNow > 6 * 86_400)

        let refreshed = try await client.refresh(token)
        #expect(refreshed.accountID == Self.ownerAccountID)
        #expect(refreshed.token != token.token)
        let newExpiry = try #require(refreshed.expiresAt)
        #expect(newExpiry >= expiry)

        let servers = try await client.servers(token: refreshed.token)
        #expect(servers.contains { $0.clientIdentifier == Self.serverID && $0.owned == true })

        // A user with a plex.tv login of its own, switched to by an install that has a device key.
        // plex.tv refused this token while the switch went out under the key's identifier.
        let owner = try #require(try await client.homeUsers(token: refreshed.token).first { $0.id == Self.ownerAccountID })
        guard case .switched(let ownerToken) = try await client.switchUser(uuid: owner.uuid, pin: nil, token: refreshed.token) else {
            Issue.record("the owner has no PIN, so the switch must answer a token")
            return
        }
        let seen = try await client.servers(token: ownerToken)
        #expect(seen.contains { $0.clientIdentifier == Self.serverID && $0.accessToken?.isEmpty == false })
    }

    /// What plex.tv/link does once a signed-in viewer types the code. plex.tv refuses it for a
    /// product it does not trust (403, code 1068), so it goes out as Plex SSO, like plexapi's `link`.
    private func link(_ code: String, token: String) async throws {
        var request = URLRequest(url: URL(string: "https://plex.tv/api/v2/pins/link")!)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Plex SSO", forHTTPHeaderField: "X-Plex-Product")
        request.setValue("sodalite-live-linker", forHTTPHeaderField: "X-Plex-Client-Identifier")
        request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        request.httpBody = Data("code=\(code)".utf8)
        let (_, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 204)
    }
}

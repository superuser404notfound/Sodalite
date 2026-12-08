import Foundation
import Testing
@testable import Sodalite

/// A Plex profile's session on the server: the switch probe that keeps or rolls back a server
/// switch, and the server token plex.tv hands out again after the server refused it (spec 3).
@Suite("Plex sessions", .serialized)
@MainActor
struct PlexSessionTests {
    typealias D = PlexTestData

    /// A Plex Media Server that answers `/library/sections` for the tokens in `accepts` and 401
    /// for every other one. Writes down the token of each request.
    nonisolated final class PMS: HTTPClientProtocol, @unchecked Sendable {
        private let lock = NSLock()
        private var _accepts: Set<String>
        private var _sent: [(path: String, token: String?)] = []

        init(accepts: Set<String>) { _accepts = accepts }

        var sent: [(path: String, token: String?)] { lock.withLock { _sent } }

        func requestData(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
            let token = headers["X-Plex-Token"]
            let accepted = lock.withLock {
                _sent.append((endpoint.path, token))
                return token.map { _accepts.contains($0) } ?? false
            }
            let (status, body): (Int, String) = switch endpoint.path {
            case "/library/sections": accepted ? (200, #"{"MediaContainer":{"size":0}}"#) : (401, "")
            default: (404, "")
            }
            let response = HTTPURLResponse(url: baseURL.appendingPathComponent(endpoint.path), statusCode: status,
                                           httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), response)
        }

        func request<T: Decodable>(baseURL: URL, endpoint: APIEndpoint, headers: [String: String], responseType: T.Type) async throws -> T {
            throw APIError.invalidResponse
        }

        func request(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws {}
    }

    static let jellyfin = JellyfinServer(id: "plex-session-jf", name: "Jelly", url: URL(string: "https://jelly.example.com")!)
    static let plex = JellyfinServer(id: D.serverOne, name: "One", url: URL(string: "https://plex.example.com:32400")!, backend: .plex)
    static let kidsID = "910148789"

    /// plex.tv: `resources` answers per plex.tv token with this server's token, nil for a failure.
    private func plexTV(_ serverToken: @escaping @Sendable (String?) -> String??) -> PlexTVStub {
        PlexTVStub { sent in
            guard sent.route == "GET resources" else { return .init(status: 404) }
            guard let answer = serverToken(sent.token) else { return .init(status: 500) }
            guard let token = answer else { return .init(body: D.json([] as [Any])) }
            return .init(body: D.json([D.resourceObject(id: D.serverOne, name: "One", owned: true, token: token)]))
        }
    }

    private func makeContainer(_ pms: PMS, _ plexTV: PlexTVStub) -> DependencyContainer {
        let container = DependencyContainer(
            keychainService: InMemoryKeychain(), httpClient: pms,
            defaults: UserDefaults(suiteName: "plex-session-\(UUID().uuidString)")!)
        container.plexAccountClientOverride = {
            PlexAccountClient(httpClient: plexTV, deviceID: "plex-test-device", keyStore: PlexTestKeyStore())
        }
        return container
    }

    /// Account A signed in on the Plex server as itself (or as Kids, a Home user with a PIN whose
    /// plex.tv token this device does not hold), plus a Jellyfin server that is active.
    private func seed(_ container: DependencyContainer, profile: String = D.accountA, token: String) throws {
        try container.addServer(Self.jellyfin)
        try container.addServer(Self.plex)
        try container.plexAccounts.save(PlexAccountRecord(
            accountID: D.accountA, name: "sodaliteplexa", token: D.token(D.accountA),
            members: [.init(id: D.accountA, uuid: "a-uuid", name: "sodaliteplexa", isProtected: false, userToken: nil),
                      .init(id: Self.kidsID, uuid: "kids-uuid", name: "Kids", isProtected: true, userToken: nil)]))
        let isKids = profile == Self.kidsID
        try container.rememberUser(RememberedUser(
            id: profile, serverID: D.serverOne, name: isKids ? "Kids" : "sodaliteplexa",
            imageTag: "https://plex.tv/users/x/avatar.png", token: token,
            accountID: PlexAccountRecord.profileAccountID(D.accountA), pinLocked: isKids ? true : nil))
        try container.keychainService.save(token, for: KeychainKeys.accessToken(serverID: D.serverOne))
        try container.keychainService.save(profile, for: KeychainKeys.userID(serverID: D.serverOne))

        try container.rememberUser(RememberedUser(id: "jf-user", serverID: Self.jellyfin.id, name: "Jo", imageTag: nil, token: "jf-token"))
        try container.keychainService.save("jf-token", for: KeychainKeys.accessToken(serverID: Self.jellyfin.id))
        try container.keychainService.save("jf-user", for: KeychainKeys.userID(serverID: Self.jellyfin.id))
        try container.keychainService.save(Self.jellyfin.id, for: KeychainKeys.activeServerID)
        container.pointLive(at: Self.jellyfin, url: Self.jellyfin.url, token: "jf-token")
    }

    // MARK: C1

    /// The switch probe asks the Plex server with the profile's token and keeps the switch.
    @Test func switchingToAPlexServerStaysSwitched() async throws {
        let pms = PMS(accepts: ["srv1-a"])
        let container = makeContainer(pms, plexTV { _ in nil })
        try seed(container, token: "srv1-a")

        try container.switchServer(to: D.serverOne)
        let user = try #require(try await container.probeActiveUser())

        #expect(user.id == D.accountA)
        #expect(user.name == "sodaliteplexa")
        #expect(user.serverID == D.serverOne)
        #expect(container.activeServer?.id == D.serverOne)
        #expect(pms.sent.contains { $0.path == "/library/sections" && $0.token == "srv1-a" })
    }

    /// Removing the active Jellyfin server promotes the Plex survivor, and its probe holds.
    @Test func removingTheActiveServerPromotesAPlexSurvivor() async throws {
        let container = makeContainer(PMS(accepts: ["srv1-a"]), plexTV { _ in nil })
        try seed(container, token: "srv1-a")

        try container.removeServer(id: Self.jellyfin.id)
        let user = try #require(try await container.probeActiveUser())

        #expect(container.activeServer?.id == D.serverOne)
        #expect(user.id == D.accountA)
        #expect(container.listRememberedUsers(serverID: D.serverOne).map(\.id) == [D.accountA])
    }

    // MARK: I2

    /// The server refused the stored token: plex.tv is asked with the account's plex.tv token, the
    /// new server token lands everywhere, and the request goes out once more with it.
    @Test func aRefusedTokenIsFetchedAgainFromPlexTV() async throws {
        let pms = PMS(accepts: ["srv1-new"])
        let stub = plexTV { $0 == "plextv-\(D.accountA)" ? .some("srv1-new") : nil }
        let container = makeContainer(pms, stub)
        try seed(container, token: "srv1-old")

        try container.switchServer(to: D.serverOne)
        let user = try #require(try await container.probeActiveUser())

        #expect(user.id == D.accountA)
        #expect(stub.sent.map(\.route) == ["GET resources"])
        #expect(stub.sent.first?.token == "plextv-\(D.accountA)")
        #expect(pms.sent.filter { $0.path == "/library/sections" }.map(\.token) == ["srv1-old", "srv1-new"])
        #expect(container.listRememberedUsers(serverID: D.serverOne).first?.token == "srv1-new")
        #expect(try container.keychainService.loadString(for: KeychainKeys.accessToken(serverID: D.serverOne)) == "srv1-new")
        #expect(container.liveConnection.accessToken == "srv1-new")
    }

    /// A Home user with a PIN whose plex.tv token is not stored here cannot be renewed: the session
    /// ends, the card stays, and the picker asks the PIN again.
    @Test func aRefusedPINUserFallsBackToThePicker() async throws {
        let stub = plexTV { _ in nil }
        let container = makeContainer(PMS(accepts: []), stub)
        try seed(container, profile: Self.kidsID, token: "srv1-kids")

        try container.keychainService.save(D.serverOne, for: KeychainKeys.activeServerID)
        container.pointLive(at: Self.plex, url: Self.plex.url, token: "srv1-kids")
        let user = try await container.probeActiveUser()

        #expect(user == nil)
        #expect(stub.sent.isEmpty)
        let kids = try #require(container.listRememberedUsers(serverID: D.serverOne).first { $0.id == Self.kidsID })
        #expect(kids.token.isEmpty)
        #expect(kids.asksServerPIN)
        let slot = try? container.keychainService.loadString(for: KeychainKeys.userID(serverID: D.serverOne))
        #expect(slot == nil)
    }

    /// plex.tv no longer lists the server for the profile: the refusal stands and the profile goes.
    @Test func aRefusalPlexTVConfirmsDropsTheProfile() async throws {
        let container = makeContainer(PMS(accepts: []), plexTV { _ in .some(nil) })
        try seed(container, token: "srv1-old")

        try container.switchServer(to: D.serverOne)
        let user = try await container.probeActiveUser()

        #expect(user == nil)
        #expect(container.listRememberedUsers(serverID: D.serverOne).isEmpty)
    }

    /// plex.tv cannot be asked: nothing was learned, so the profile stays and the switch rolls back.
    @Test func plexTVAwayKeepsTheProfile() async throws {
        let container = makeContainer(PMS(accepts: []), plexTV { _ in nil })
        try seed(container, token: "srv1-old")

        try container.switchServer(to: D.serverOne)
        await #expect(throws: APIError.self) { try await container.probeActiveUser() }

        #expect(container.listRememberedUsers(serverID: D.serverOne).map(\.token) == ["srv1-old"])
    }
}

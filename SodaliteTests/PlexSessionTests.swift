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
        private var _sent: [(path: String, token: String?, base: URL)] = []
        private var _holdToken: String?
        private var held: CheckedContinuation<Void, Never>?

        init(accepts: Set<String>) { _accepts = accepts }

        var sent: [(path: String, token: String?, base: URL)] { lock.withLock { _sent } }
        var isHolding: Bool { lock.withLock { held != nil } }

        /// The next request with this token waits for `release()` before it is answered: a 401
        /// that lands after the client changed hands.
        func hold(_ token: String) { lock.withLock { _holdToken = token } }

        func release() {
            let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                defer { held = nil }
                return held
            }
            continuation?.resume()
        }

        func requestData(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
            let token = headers["X-Plex-Token"]
            let holds = lock.withLock { () -> Bool in
                guard let token, token == _holdToken else { return false }
                _holdToken = nil
                return true
            }
            if holds {
                await withCheckedContinuation { continuation in
                    lock.withLock { held = continuation }
                }
            }
            let accepted = lock.withLock {
                _sent.append((endpoint.path, token, baseURL))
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

        // A request that read the old token before the renewal still counts as the same profile.
        #expect(container.isPlexTokenRenewal(of: "srv1-old", to: "srv1-new", serverID: D.serverOne))
        #expect(!container.isPlexTokenRenewal(of: "srv1-new", to: "srv1-old", serverID: D.serverOne))
        #expect(!container.isPlexTokenRenewal(of: "srv1-old", to: "jf-token", serverID: D.serverOne))
        let live = try #require(container.liveConnection as? PlexClient)
        #expect(live.isRenewal?("srv1-old", "srv1-new") == true)
    }

    /// The renewal reaches the Top Shelf slot of the active session: the fresh server token, and
    /// still no plex.tv token of the account.
    @Test func aRefetchRewritesTheShelfSlotWithTheServerToken() async throws {
        let pms = PMS(accepts: ["srv1-new"])
        let container = makeContainer(pms, plexTV { $0 == "plextv-\(D.accountA)" ? .some("srv1-new") : nil })
        try seed(container, token: "srv1-old")
        var slots: [Data] = []
        container.sessionMirrorWrite = { slots.append($0) }

        try container.switchServer(to: D.serverOne)
        container.mirroredSessionURL = Self.plex.url
        _ = try #require(try await container.probeActiveUser())

        let slot = try #require(slots.last)
        let payload = try JSONDecoder().decode(SharedSessionMirror.Payload.self, from: slot)
        #expect(payload.accessToken == "srv1-new")
        #expect(payload.backend == BackendKind.plex.rawValue)
        #expect(payload.userID == D.accountA)
        let text = String(decoding: slot, as: UTF8.self)
        #expect(!text.contains("plextv-"), "no plex.tv token in the slot")
        #expect(!text.contains("srv1-old"))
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

    /// plex.tv repeats the refused token: that proves nothing about the profile, so it stays and
    /// nothing is resent (R17).
    @Test func plexTVRepeatingTheRefusedTokenKeepsTheProfile() async throws {
        let pms = PMS(accepts: [])
        let container = makeContainer(pms, plexTV { _ in .some("srv1-old") })
        try seed(container, token: "srv1-old")

        try container.switchServer(to: D.serverOne)
        await #expect(throws: APIError.self) { try await container.probeActiveUser() }

        #expect(container.listRememberedUsers(serverID: D.serverOne).map(\.token) == ["srv1-old"])
        #expect(pms.sent.filter { $0.path == "/library/sections" }.count == 1)
    }

    // MARK: R17

    /// A 401 that lands on the Plex server's client after a switch to a second Plex server: the old
    /// client asks nothing and resends nothing, and the second server's token never goes to the
    /// first server's address.
    @Test func lateRefusalOnAnOldServerClientSendsNoOtherServersToken() async throws {
        let pms = PMS(accepts: ["srv2-a"])
        let stub = plexTV { _ in .some("srv2-new") }
        let container = makeContainer(pms, stub)
        try seed(container, token: "srv1-a")
        let two = JellyfinServer(id: D.serverTwo, name: "Two", url: URL(string: "https://two.example.com:32400")!, backend: .plex)
        try container.addServer(two)
        try container.rememberUser(RememberedUser(
            id: D.accountA, serverID: D.serverTwo, name: "sodaliteplexa", imageTag: nil, token: "srv2-a",
            accountID: PlexAccountRecord.profileAccountID(D.accountA)))
        try container.keychainService.save("srv2-a", for: KeychainKeys.accessToken(serverID: D.serverTwo))
        try container.keychainService.save(D.accountA, for: KeychainKeys.userID(serverID: D.serverTwo))

        try container.switchServer(to: D.serverOne)
        let old = container.liveBackend
        pms.hold("srv1-a")
        let late = Task { try await old.auth.getCurrentUser(userID: D.accountA) }
        while !pms.isHolding { await Task.yield() }
        try container.switchServer(to: D.serverTwo)
        pms.release()
        _ = await late.result

        #expect(stub.sent.isEmpty)
        #expect(!pms.sent.contains { $0.base.host() == Self.plex.url.host() && $0.token != "srv1-a" })
        #expect(container.listRememberedUsers(serverID: D.serverTwo).first?.token == "srv2-a")
    }

    /// A 401 for profile A that lands after a switch to Guest on the same server is not resent
    /// under Guest's token.
    @Test func refusalAfterProfileSwitchIsNotResentUnderTheNewProfile() async throws {
        let pms = PMS(accepts: ["srv1-guest"])
        let stub = plexTV { _ in .some("srv1-new") }
        let container = makeContainer(pms, stub)
        try seed(container, token: "srv1-a")
        let guest = RememberedUser(id: "910148790", serverID: D.serverOne, name: "Guest", imageTag: nil,
                                   token: "srv1-guest", accountID: PlexAccountRecord.profileAccountID(D.accountA))
        try container.rememberUser(guest)

        try container.switchServer(to: D.serverOne)
        let backend = container.liveBackend
        pms.hold("srv1-a")
        let late = Task { try await backend.auth.getCurrentUser(userID: D.accountA) }
        while !pms.isHolding { await Task.yield() }
        try container.switchToUser(guest, server: Self.plex)
        pms.release()
        let result = await late.result

        #expect((try? result.get()) == nil)
        #expect(pms.sent.filter { $0.path == "/library/sections" }.map(\.token) == ["srv1-a"])
        #expect(stub.sent.isEmpty)
        #expect(container.liveConnection.accessToken == "srv1-guest")
    }

    // MARK: R18

    /// Another client on the same server (a Combine secondary, an account backend) renewed the
    /// profile's token while a request on the live client was on its way under the old one. The
    /// live request is sent once more with the renewed token instead of ending as cancelled, and
    /// plex.tv is asked once.
    @Test func renewalByAnotherClientDoesNotCancelLiveRequests() async throws {
        let pms = PMS(accepts: ["srv1-new"])
        let stub = plexTV { $0 == "plextv-\(D.accountA)" ? .some("srv1-new") : nil }
        let container = makeContainer(pms, stub)
        try seed(container, token: "srv1-old")
        try container.switchServer(to: D.serverOne)

        let other = PlexClient(httpClient: pms, deviceID: "other-client")
        other.baseURL = Self.plex.url
        other.accessToken = "srv1-old"
        container.wirePlexHooks(other, serverID: D.serverOne)

        let backend = container.liveBackend
        pms.hold("srv1-old")
        let live = Task { try await backend.auth.getCurrentUser(userID: D.accountA) }
        while !pms.isHolding { await Task.yield() }
        _ = try await other.sendData(PlexRequest("/library/sections"))
        #expect(container.liveConnection.accessToken == "srv1-new")
        pms.release()
        let user = try await live.value

        #expect(user.id == D.accountA)
        #expect(stub.sent.map(\.route) == ["GET resources"])
        #expect(pms.sent.filter { $0.path == "/library/sections" }.map(\.token)
                == ["srv1-old", "srv1-new", "srv1-old", "srv1-new"])
        #expect(other.accessToken == "srv1-new")
    }

    /// The live slot holds Kids under `srv1-kids`, but Kids' card lost its token when a PIN was set
    /// on plex.tv and the pad was cancelled. The server refuses the slot's token and plex.tv lists
    /// none for Kids: the session ends into the picker, which asks the PIN, instead of reading as
    /// unreachable.
    @Test func unmatchedLiveSlotRefusalRoutesToPicker() async throws {
        let stub = plexTV { $0 == "kids-switch" ? .some(nil) : nil }
        let container = makeContainer(PMS(accepts: []), stub)
        try seed(container, profile: Self.kidsID, token: "srv1-kids")
        try container.plexAccounts.save(PlexAccountRecord(
            accountID: D.accountA, name: "sodaliteplexa", token: D.token(D.accountA),
            members: [.init(id: D.accountA, uuid: "a-uuid", name: "sodaliteplexa", isProtected: false, userToken: nil),
                      .init(id: Self.kidsID, uuid: "kids-uuid", name: "Kids", isProtected: true, userToken: "kids-switch")]))
        let kids = try #require(container.listRememberedUsers(serverID: D.serverOne).first { $0.id == Self.kidsID })
        try container.storeAccountEntry(kids.withToken(""))

        try container.keychainService.save(D.serverOne, for: KeychainKeys.activeServerID)
        container.pointLive(at: Self.plex, url: Self.plex.url, token: "srv1-kids")
        guard case .rejected = await container.checkActiveSession() else {
            Issue.record("expected the session to end into the picker")
            return
        }

        #expect(stub.sent.map(\.token) == ["kids-switch"])
        let card = try #require(container.listRememberedUsers(serverID: D.serverOne).first { $0.id == Self.kidsID })
        #expect(card.asksServerPIN)
        #expect((try? container.keychainService.loadString(for: KeychainKeys.userID(serverID: D.serverOne))) == nil)
    }

    /// A refused token the slot does not hold either belongs to nobody here: nothing is asked and
    /// the refusal reads as unreachable.
    @Test func refusalOfATokenNobodyHoldsStaysUnreachable() async throws {
        let stub = plexTV { _ in .some(nil) }
        let container = makeContainer(PMS(accepts: []), stub)
        try seed(container, profile: Self.kidsID, token: "srv1-kids")
        let kids = try #require(container.listRememberedUsers(serverID: D.serverOne).first { $0.id == Self.kidsID })
        try container.storeAccountEntry(kids.withToken(""))

        try container.keychainService.save(D.serverOne, for: KeychainKeys.activeServerID)
        container.pointLive(at: Self.plex, url: Self.plex.url, token: "srv1-stranger")
        guard case .unreachable(let error) = await container.checkActiveSession() else {
            Issue.record("expected unreachable")
            return
        }

        #expect((error as? APIError).map { if case .serverUnreachable = $0 { true } else { false } } == true)
        #expect(stub.sent.isEmpty)
        #expect((try? container.keychainService.loadString(for: KeychainKeys.userID(serverID: D.serverOne))) == Self.kidsID)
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

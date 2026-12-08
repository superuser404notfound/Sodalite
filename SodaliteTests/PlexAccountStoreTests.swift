import Foundation
import Testing
@testable import Sodalite

/// What a "Sign in with Plex" leaves on the device: server records, one profile per Home user and
/// server, the account item, and how PINs, refreshes and sign-outs change that.
@Suite("Plex accounts", .serialized)
@MainActor
struct PlexAccountStoreTests {
    typealias D = PlexTestData

    // MARK: Fixture

    /// Account A: admin plus the Home users Guest (no PIN, sees server one only) and Kids (PIN 4321).
    /// Account B: a friend with a share of server one.
    private nonisolated static func plexTV(kidsSeesServerTwo: Bool = false,
                                           refuseRefreshOf refused: String? = nil) -> PlexTVStub {
        PlexTVStub { sent in
            switch sent.route {
            case "POST home/users/guest-uuid/switch":
                return .init(body: D.json(["authToken": "plextv-guest"]))
            case "POST home/users/kids-uuid/switch":
                let pin = sent.query.first { $0.name == "pin" }?.value
                guard pin == "4321" else {
                    return .init(status: 403, body: D.json(["errors": [["code": 1041, "message": "A valid PIN is required", "status": 403]]]))
                }
                return .init(body: D.json(["authToken": "plextv-kids"]))
            case "GET resources":
                switch sent.token {
                case "plextv-guest":
                    return .init(body: D.json([D.resourceObject(id: D.serverOne, name: "One", owned: false, sourceTitle: "a", token: "srv1-guest")]))
                case "plextv-kids":
                    var list = [D.resourceObject(id: D.serverOne, name: "One", owned: false, sourceTitle: "a", token: "srv1-kids")]
                    if kidsSeesServerTwo {
                        list.append(D.resourceObject(id: D.serverTwo, name: "Two", owned: false, sourceTitle: "a", token: "srv2-kids"))
                    }
                    return .init(body: D.json(list))
                default:
                    return .init(body: D.json([D.resourceObject(id: D.serverOne, name: "One", owned: true, token: "srv1-\(sent.token ?? "")")]))
                }
            case "GET auth/nonce":
                return .init(body: D.json(["nonce": "n-1"]))
            case "POST auth/token":
                return .init(status: 422)
            case "POST auth/jwk":
                // Only plex.tv's answer for a dead token: the account is over.
                return .init(status: sent.token == refused.map { "plextv-\($0)" } ? 401 : 422)
            default:
                return .init(status: 404)
            }
        }
    }

    private func makeContainer(_ stub: PlexTVStub, keychain: InMemoryKeychain = InMemoryKeychain()) -> DependencyContainer {
        let container = DependencyContainer(keychainService: keychain, httpClient: RecordingHTTPClient())
        container.plexAccountClientOverride = {
            PlexAccountClient(httpClient: stub, deviceID: "plex-test-device", keyStore: PlexTestKeyStore())
        }
        return container
    }

    private var bothServers: [PlexResource] {
        [D.resource(id: D.serverOne, name: "One", token: "srv1-a"),
         D.resource(id: D.serverTwo, name: "Two", token: "srv2-a")]
    }

    private var homeOfA: [PlexHomeUser] {
        [D.homeUser(id: D.accountA, uuid: "a-uuid", title: "sodaliteplexa", admin: true),
         D.homeUser(id: "910148790", uuid: "guest-uuid", title: "Guest"),
         D.homeUser(id: "910148789", uuid: "kids-uuid", title: "Kids", protected: true)]
    }

    private func profiles(_ container: DependencyContainer, _ serverID: String) -> [String: RememberedUser] {
        Dictionary(uniqueKeysWithValues: container.listRememberedUsers(serverID: serverID).map { ($0.name, $0) })
    }

    // MARK: Import

    @Test func importWithoutHomeMakesOneProfilePerServer() async throws {
        let container = makeContainer(Self.plexTV())
        let alone = [D.homeUser(id: D.accountA, uuid: "a-uuid", title: "sodaliteplexa", admin: true)]
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: alone)

        #expect(Set(container.listKnownServers().map(\.id)) == [D.serverOne, D.serverTwo])
        #expect(container.listKnownServers().allSatisfy { $0.backend == .plex })
        let one = container.listRememberedUsers(serverID: D.serverOne)
        let two = container.listRememberedUsers(serverID: D.serverTwo)
        #expect(one.map(\.id) == [D.accountA])
        #expect(one.first?.token == "srv1-a")
        #expect(two.map(\.token) == ["srv2-a"])
        #expect(one.first?.asksServerPIN == false)
        // Also with an empty Home list the account is its own profile.
        let again = makeContainer(Self.plexTV())
        try await again.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: [])
        #expect(again.listRememberedUsers(serverID: D.serverTwo).map(\.id) == [D.accountA])
    }

    @Test func nonProtectedUserGetsOnlyServersItCanSee() async throws {
        let container = makeContainer(Self.plexTV())
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)

        #expect(profiles(container, D.serverOne)["Guest"]?.token == "srv1-guest")
        #expect(profiles(container, D.serverTwo)["Guest"] == nil)
        // The switch went out without a PIN, with the account's plex.tv token.
        let account = try #require(container.plexAccounts.load(D.accountA))
        #expect(account.member("910148790")?.userToken == "plextv-guest")
    }

    @Test func protectedUserListedUnderEveryServer() async throws {
        let stub = Self.plexTV()
        let container = makeContainer(stub)
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)

        for server in [D.serverOne, D.serverTwo] {
            let kids = try #require(profiles(container, server)["Kids"])
            #expect(kids.asksServerPIN)
            #expect(kids.token.isEmpty)
        }
        // Nobody was asked for the PIN at import.
        #expect(!stub.sent.contains { $0.path.contains("kids-uuid") })
        // A PIN profile never resumes on its own.
        #expect(container.resumableProfile(serverID: D.serverOne)?.name != "Kids")
    }

    @Test func protectedUserWithAccessIsEnteredWithItsOwnToken() async throws {
        let container = makeContainer(Self.plexTV())
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)
        let server = try #require(container.listKnownServers().first { $0.id == D.serverOne })

        #expect(await container.unlockPlexProfile("910148789", server: server, pin: "1111") == .wrong)
        #expect(await container.unlockPlexProfile("910148789", server: server, pin: "4321") == .unlocked)
        let kids = try #require(profiles(container, D.serverOne)["Kids"])
        #expect(kids.token == "srv1-kids")
        #expect(kids.asksServerPIN)
        #expect(container.plexAccounts.load(D.accountA)?.member("910148789")?.userToken == "plextv-kids")
    }

    @Test func protectedUserWithoutAccessIsRemovedFromThatServerOnly() async throws {
        let container = makeContainer(Self.plexTV(kidsSeesServerTwo: false))
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)
        let two = try #require(container.listKnownServers().first { $0.id == D.serverTwo })

        #expect(await container.unlockPlexProfile("910148789", server: two, pin: "4321") == .noAccess)
        #expect(profiles(container, D.serverTwo)["Kids"] == nil)
        #expect(profiles(container, D.serverOne)["Kids"] != nil)
        // Nobody signed out: the account and its other profiles stay, and no tombstone was written.
        #expect(profiles(container, D.serverTwo)["sodaliteplexa"] != nil)
        #expect(container.plexAccounts.load(D.accountA) != nil)
        #expect(container.listForgottenUsers(serverID: D.serverTwo).isEmpty)
    }

    @Test func knownServerIsUpdatedNotDuplicated() async throws {
        let container = makeContainer(Self.plexTV())
        // The record as another device published it through iCloud: same id, older name, no
        // connections yet, and no profile on this device.
        let synced = JellyfinServer(id: D.serverOne, name: "Old Name",
                                    internalURL: URL(string: "https://10-20-20-219.c5b5b46d.plex.direct:32400"),
                                    externalURL: nil, backend: .plex)
        container.isApplyingCloudChanges = true
        try container.addServer(synced)
        container.isApplyingCloudChanges = false

        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)

        let records = container.listKnownServers().filter { $0.id == D.serverOne }
        #expect(records.count == 1)
        #expect(records.first?.name == "One")
        #expect(records.first?.plexConnections?.isEmpty == false)
        #expect(records.first?.owned == true)
        #expect(container.listKnownServers().count == 2)
    }

    @Test func accountIDIsPrefixed() async throws {
        let keychain = InMemoryKeychain()
        let container = makeContainer(Self.plexTV(), keychain: keychain)
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)

        let all = container.listRememberedUsers(serverID: D.serverOne)
        #expect(Set(all.compactMap(\.accountID)) == ["plex:\(D.accountA)"])
        #expect(all.allSatisfy { $0.isAccountProfile })
        // The keychain item is keyed by the bare plex.tv id (R6).
        #expect(try keychain.loadData(for: KeychainKeys.plexAccount(accountID: D.accountA)) != nil)
        #expect(container.plexAccounts.accountIDs == [D.accountA])
    }

    @Test func importRaisesThePickerOfAnOwnedServer() async throws {
        let container = makeContainer(Self.plexTV())
        let appState = AppState()
        container.appState = appState
        let servers = [D.resource(id: D.serverTwo, name: "Shared", owned: false, sourceTitle: "Anna", token: "s2"),
                       D.resource(id: D.serverOne, name: "Mine", owned: true, token: "s1")]
        try await container.importPlexAccount(token: D.token(D.accountA), servers: servers, homeUsers: [])
        #expect(appState.pendingProfilePickerServerID == D.serverOne)
        #expect(container.listKnownServers().first { $0.id == D.serverTwo }?.sharedBy == "Anna")
    }

    @Test func unreachableServerIsSkipped() async throws {
        let container = makeContainer(Self.plexTV())
        let servers = [D.resource(id: D.serverOne, name: "One", token: "s1"),
                       D.resource(id: D.serverTwo, name: "Two", token: "s2", reachable: false)]
        try await container.importPlexAccount(token: D.token(D.accountA), servers: servers, homeUsers: [])
        #expect(container.listKnownServers().map(\.id) == [D.serverOne])
    }

    // MARK: Several accounts

    @Test func signOutKeepsOtherAccountsProfiles() async throws {
        let container = makeContainer(Self.plexTV())
        let one = [D.resource(id: D.serverOne, name: "One", token: "srv1-a")]
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: [])
        try await container.importPlexAccount(token: D.token(D.accountB), servers: one, homeUsers: [])
        #expect(container.listRememberedUsers(serverID: D.serverOne).count == 2)

        container.signOutPlexAccount(D.accountA)

        #expect(container.listRememberedUsers(serverID: D.serverOne).map(\.id) == [D.accountB])
        #expect(container.listKnownServers().map(\.id) == [D.serverOne])
        #expect(container.plexAccounts.load(D.accountA) == nil)
        #expect(container.plexAccounts.accountIDs == [D.accountB])
        #expect(container.listForgottenUsers(serverID: D.serverOne).isEmpty)
    }

    @Test func refusedRefreshEndsOnlyThatAccount() async throws {
        let now = Date.now
        let container = makeContainer(Self.plexTV(refuseRefreshOf: D.accountA))
        let one = [D.resource(id: D.serverOne, name: "One", token: "srv1-b")]
        try await container.importPlexAccount(token: D.token(D.accountA, expiresIn: 3600, now: now),
                                              servers: bothServers, homeUsers: [])
        try await container.importPlexAccount(token: D.token(D.accountB, now: now), servers: one, homeUsers: [])

        await container.refreshPlexAccounts(now: now)

        #expect(container.plexAccounts.accountIDs == [D.accountB])
        #expect(container.listRememberedUsers(serverID: D.serverOne).map(\.id) == [D.accountB])
        // Server two had only A's profile, so it went too.
        #expect(container.listKnownServers().map(\.id) == [D.serverOne])
    }

    @Test func tokenFarFromExpiryIsNotRefreshed() async throws {
        let stub = Self.plexTV()
        let container = makeContainer(stub)
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: [])
        await container.refreshPlexAccounts()
        #expect(!stub.sent.contains { $0.path.hasPrefix("auth/") })
    }

    // MARK: iCloud and Combine

    @Test func plexProfileNeverSyncsToCloud() async throws {
        let container = makeContainer(Self.plexTV())
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)

        let payload = try #require(container.collectServerPayload(serverID: D.serverOne, stamp: .now))
        #expect(payload.rememberedUsers.isEmpty)
        #expect(payload.server.plexConnections?.isEmpty == false)
        // Removing one writes no tombstone either.
        try container.forgetUser(id: D.accountA, serverID: D.serverOne)
        #expect(container.listForgottenUsers(serverID: D.serverOne).isEmpty)
    }

    @Test func combineTakesOnlyAProfileWithoutPIN() async throws {
        let keychain = InMemoryKeychain()
        let container = makeContainer(Self.plexTV(), keychain: keychain)
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)
        let server = try #require(container.listKnownServers().first { $0.id == D.serverOne })
        _ = await container.unlockPlexProfile("910148789", server: server, pin: "4321")

        // Kids entered once has a token, and still never joins.
        try keychain.save("srv1-kids", for: KeychainKeys.accessToken(serverID: D.serverOne))
        try keychain.save("910148789", for: KeychainKeys.userID(serverID: D.serverOne))
        #expect(container.secondaryCredential(serverID: D.serverOne) == nil)

        try keychain.save("srv1-guest", for: KeychainKeys.accessToken(serverID: D.serverOne))
        try keychain.save("910148790", for: KeychainKeys.userID(serverID: D.serverOne))
        #expect(container.secondaryCredential(serverID: D.serverOne)?.userID == "910148790")
    }

    @Test func connectionRefreshAsksWithTheProfilesPlexToken() async throws {
        let stub = Self.plexTV()
        let keychain = InMemoryKeychain()
        let container = makeContainer(stub, keychain: keychain)
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)
        try keychain.save("910148790", for: KeychainKeys.userID(serverID: D.serverOne))
        let server = try #require(container.listKnownServers().first { $0.id == D.serverOne })

        let connections = try #require(await container.refreshedPlexConnections(for: server))
        #expect(!connections.isEmpty)
        // Guest's own plex.tv token, never a server token.
        #expect(stub.sent.last?.route == "GET resources")
        #expect(stub.sent.last?.token == "plextv-guest")
    }
}

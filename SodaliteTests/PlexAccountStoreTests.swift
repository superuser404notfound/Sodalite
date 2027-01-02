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
    /// What `home/users` answers: the ids that have a PIN, or nil for a failed read.
    private nonisolated final class HomeAnswer: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Set<String>? = ["910148789"]
        var protectedIDs: Set<String>? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    private nonisolated static func plexTV(kidsSeesServerTwo: Bool = false,
                                           refuseRefreshOf refused: String? = nil,
                                           home: HomeAnswer = HomeAnswer(),
                                           accountName: String? = nil,
                                           refreshTo: String? = nil,
                                           accountListsServerTwo: Bool = false) -> PlexTVStub {
        PlexTVStub { sent in
            switch sent.route {
            case "GET home/users":
                guard let ids = home.protectedIDs else { return .init(status: 500) }
                let users = [(D.accountA, "a-uuid", "sodaliteplexa"), ("910148790", "guest-uuid", "Guest"),
                             ("910148789", "kids-uuid", "Kids")].map {
                    D.homeUserObject(id: $0.0, uuid: $0.1, title: $0.2, protected: ids.contains($0.0), admin: $0.0 == D.accountA)
                }
                return .init(body: D.json(["users": users]))
            case "GET user":
                guard let accountName else { return .init(status: 500) }
                return .init(body: D.json(["id": Int(D.accountA)!, "title": accountName, "username": accountName]))
            case "POST home/users/guest-uuid/switch":
                return .init(body: D.json(["authToken": "plextv-guest"]))
            case "POST home/users/b-uuid/switch":
                // B is a member of A's Home too; switching to B gives B's own plex.tv token.
                return .init(body: D.json(["authToken": "plextv-\(D.accountB)"]))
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
                    var list = [D.resourceObject(id: D.serverOne, name: "One", owned: true, token: "srv1-\(sent.token ?? "")")]
                    if accountListsServerTwo {
                        list.append(D.resourceObject(id: D.serverTwo, name: "Two", owned: true, token: "srv2-\(sent.token ?? "")"))
                    }
                    return .init(body: D.json(list))
                }
            case "GET auth/nonce":
                return .init(body: D.json(["nonce": "n-1"]))
            case "POST auth/token":
                guard let refreshTo else { return .init(status: 422) }
                return .init(body: D.json(["auth_token": refreshTo]))
            case "POST auth/jwk":
                // Only plex.tv's answer for a dead token: the account is over.
                return .init(status: sent.token == refused.map { "plextv-\($0)" } ? 401 : 422)
            default:
                return .init(status: 404)
            }
        }
    }

    private func makeContainer(_ stub: any HTTPClientProtocol, keychain: InMemoryKeychain = InMemoryKeychain()) -> DependencyContainer {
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
         D.homeUser(id: "910148789", uuid: "kids-uuid", title: "Kids", protected: true),
         D.homeUser(id: D.accountB, uuid: "b-uuid", title: "sodaliteplexb")]
    }

    private func profiles(_ container: DependencyContainer, _ serverID: String) -> [String: RememberedUser] {
        Dictionary(uniqueKeysWithValues: container.listRememberedUsers(serverID: serverID).map { ($0.name, $0) })
    }

    // MARK: Import

    /// A record stored before `ownedServerIDs` existed reads with every field as written and owns
    /// nothing; one written now carries the list.
    @Test func accountRecordWrittenBeforeOwnershipDecodes() throws {
        let old = Data("""
        {"accountID":"910126640","name":"sodaliteplexa",\
        "token":{"accountID":"910126640","token":"plextv-910126640"},\
        "members":[{"id":"910126640","uuid":"a-uuid","name":"sodaliteplexa","isProtected":false},\
        {"id":"910148789","uuid":"kids-uuid","name":"Kids","isProtected":true,"userToken":"plextv-kids"}]}
        """.utf8)
        let record = try JSONDecoder().decode(PlexAccountRecord.self, from: old)
        #expect(record == PlexAccountRecord(
            accountID: D.accountA, name: "sodaliteplexa",
            token: PlexAccountToken(accountID: D.accountA, token: "plextv-910126640", expiresAt: nil),
            members: [.init(id: D.accountA, uuid: "a-uuid", name: "sodaliteplexa", isProtected: false, userToken: nil),
                      .init(id: "910148789", uuid: "kids-uuid", name: "Kids", isProtected: true, userToken: "plextv-kids")]))
        #expect(record.ownedServerIDs.isEmpty)
        #expect(!record.owns(D.serverOne))

        var owner = record
        owner.ownedServerIDs = [D.serverOne]
        let again = try JSONDecoder().decode(PlexAccountRecord.self, from: JSONEncoder().encode(owner))
        #expect(again == owner)
        #expect(again.owns(D.serverOne))
    }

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

    /// plex.tv can refuse the very token its switch answered. That says nothing about the account,
    /// which stays with all its profiles.
    @Test func refusedSwitchTokenKeepsTheAccount() async throws {
        let plexTV = Self.plexTV()
        let refusing = PlexTVStub { sent in
            sent.route == "GET resources" && sent.token == "plextv-kids" ? .init(status: 401) : plexTV.reply(to: sent)
        }
        let container = makeContainer(refusing)
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)
        let server = try #require(container.listKnownServers().first { $0.id == D.serverOne })
        let before = Set(profiles(container, D.serverOne).keys)

        #expect(await container.unlockPlexProfile("910148789", server: server, pin: "4321") == .failed)
        #expect(container.plexAccounts.load(D.accountA) != nil)
        #expect(Set(profiles(container, D.serverOne).keys) == before)
    }

    /// The switch carries the account's own token, so a 401 there does mean the account is over.
    @Test func refusedSwitchEndsTheAccount() async throws {
        let plexTV = Self.plexTV()
        let refusing = PlexTVStub { sent in
            sent.route == "POST home/users/kids-uuid/switch" ? .init(status: 401) : plexTV.reply(to: sent)
        }
        let container = makeContainer(refusing)
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)
        let server = try #require(container.listKnownServers().first { $0.id == D.serverOne })

        #expect(await container.unlockPlexProfile("910148789", server: server, pin: "4321") == .failed)
        #expect(container.plexAccounts.load(D.accountA) == nil)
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

    /// Opened from a discovery row or a typed address: the picker comes up on that server, even
    /// when the account owns another one.
    @Test func importRaisesThePickerOfThePreselectedServer() async throws {
        let container = makeContainer(Self.plexTV())
        let appState = AppState()
        container.appState = appState
        let servers = [D.resource(id: D.serverOne, name: "Mine", owned: true, token: "s1"),
                       D.resource(id: D.serverTwo, name: "Shared", owned: false, sourceTitle: "Anna", token: "s2")]
        try await container.importPlexAccount(token: D.token(D.accountA), servers: servers, homeUsers: [],
                                              pickerServerID: D.serverTwo)
        #expect(appState.pendingProfilePickerServerID == D.serverTwo)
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

    /// A and B are both in one Plex Home, and both list every member. B signing in after A leaves
    /// A's profiles with A (R16), and signing B out again takes only B's own profile.
    @Test func secondAccountOfOneHomeLeavesTheFirstAccountsProfiles() async throws {
        let container = makeContainer(Self.plexTV())
        try await importOneHome(container)

        let held = profiles(container, D.serverOne)
        #expect(held["sodaliteplexa"]?.accountID == "plex:\(D.accountA)")
        #expect(held["Guest"]?.accountID == "plex:\(D.accountA)")
        #expect(held["Kids"]?.accountID == "plex:\(D.accountA)")
        // B's own profile is B's, with B's own server token, even though A held it first.
        #expect(held["sodaliteplexb"]?.accountID == "plex:\(D.accountB)")
        #expect(held["sodaliteplexb"]?.token == "srv1-b")
        #expect(held["Guest"]?.token == "srv1-guest")

        container.signOutPlexAccount(D.accountB)

        let left = profiles(container, D.serverOne)
        #expect(Set(left.keys) == ["sodaliteplexa", "Guest", "Kids"])
        #expect(left.values.allSatisfy { $0.accountID == "plex:\(D.accountA)" })
    }

    /// Signing A out of that Home: A's own profile goes, the members B's Home lists move to B with
    /// their tokens.
    @Test func signingOutTheFirstAccountHandsSharedMembersOn() async throws {
        let container = makeContainer(Self.plexTV())
        try await importOneHome(container)

        container.signOutPlexAccount(D.accountA)

        let left = profiles(container, D.serverOne)
        #expect(Set(left.keys) == ["sodaliteplexb", "Guest", "Kids"])
        #expect(left.values.allSatisfy { $0.accountID == "plex:\(D.accountB)" })
        #expect(left["Guest"]?.token == "srv1-guest")
        #expect(left["Kids"]?.asksServerPIN == true)
        #expect(container.listKnownServers().map(\.id) == [D.serverOne])
    }

    private func importOneHome(_ container: DependencyContainer) async throws {
        let one = [D.resource(id: D.serverOne, name: "One", token: "srv1-a")]
        try await container.importPlexAccount(token: D.token(D.accountA), servers: one, homeUsers: homeOfA)
        // A's import already made a profile for B under A, since B is in A's Home.
        #expect(profiles(container, D.serverOne)["sodaliteplexb"]?.accountID == "plex:\(D.accountA)")
        try await container.importPlexAccount(token: D.token(D.accountB),
                                              servers: [D.resource(id: D.serverOne, name: "One", token: "srv1-b")],
                                              homeUsers: homeOfA)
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

    // MARK: Pre-merge review

    /// The token refresh writes only the token: a member token or the ownership another writer
    /// stored while plex.tv answered stays.
    @Test func aRefreshKeepsWhatAnotherWriterStoredMeanwhile() async throws {
        let now = Date.now
        let hooked = HookedPlexStub(Self.plexTV(refreshTo: "plextv-renewed"))
        let container = makeContainer(hooked)
        try await container.importPlexAccount(token: D.token(D.accountA, expiresIn: 3600, now: now),
                                              servers: bothServers, homeUsers: homeOfA)
        hooked.before = { sent in
            guard sent.route == "POST auth/token", var record = container.plexAccounts.load(D.accountA),
                  let index = record.members.firstIndex(where: { $0.id == "910148789" }) else { return }
            record.members[index].userToken = "plextv-kids-meanwhile"
            record.ownedServerIDs = [D.serverTwo]
            try? container.plexAccounts.save(record)
        }

        let returned = await container.validPlexAccount(D.accountA, now: now)

        let stored = try #require(container.plexAccounts.load(D.accountA))
        #expect(stored.token.token == "plextv-renewed")
        #expect(stored.member("910148789")?.userToken == "plextv-kids-meanwhile")
        #expect(stored.ownedServerIDs == [D.serverTwo])
        #expect(returned == stored)
    }

    /// An account that ended while its refresh was out is not written back.
    @Test func aRefreshDoesNotBringBackAnEndedAccount() async throws {
        let now = Date.now
        let hooked = HookedPlexStub(Self.plexTV(refreshTo: "plextv-renewed"))
        let container = makeContainer(hooked)
        try await container.importPlexAccount(token: D.token(D.accountA, expiresIn: 3600, now: now),
                                              servers: bothServers, homeUsers: [])
        hooked.before = { sent in
            if sent.route == "POST auth/token" { container.plexAccounts.remove(D.accountA) }
        }
        #expect(await container.validPlexAccount(D.accountA, now: now) == nil)
        #expect(container.plexAccounts.load(D.accountA) == nil)
    }

    /// The PIN check writes only the member's PIN state onto the record as it is now.
    @Test func aPINStateReadKeepsWhatAnotherWriterStoredMeanwhile() async throws {
        let home = HomeAnswer()
        let hooked = HookedPlexStub(Self.plexTV(home: home))
        let container = makeContainer(hooked)
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)
        let server = try #require(container.listKnownServers().first { $0.id == D.serverOne })
        let guest = try #require(profiles(container, D.serverOne)["Guest"])
        home.protectedIDs = ["910148789", "910148790"]
        hooked.before = { sent in
            guard sent.route == "GET home/users", var record = container.plexAccounts.load(D.accountA) else { return }
            record.token = PlexAccountToken(accountID: D.accountA, token: "plextv-meanwhile", expiresAt: nil)
            try? container.plexAccounts.save(record)
        }

        _ = await container.refreshPlexPINState(guest, server: server)

        let stored = try #require(container.plexAccounts.load(D.accountA))
        #expect(stored.token.token == "plextv-meanwhile")
        #expect(stored.member("910148790")?.isProtected == true)
        #expect(stored.member("910148790")?.userToken == nil)
    }

    /// An unlock writes only the member's user token onto the record as it is now.
    @Test func anUnlockKeepsWhatAnotherWriterStoredMeanwhile() async throws {
        let hooked = HookedPlexStub(Self.plexTV())
        let container = makeContainer(hooked)
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)
        let server = try #require(container.listKnownServers().first { $0.id == D.serverOne })
        hooked.before = { sent in
            guard sent.route == "POST home/users/kids-uuid/switch",
                  var record = container.plexAccounts.load(D.accountA) else { return }
            record.token = PlexAccountToken(accountID: D.accountA, token: "plextv-meanwhile", expiresAt: nil)
            record.ownedServerIDs = [D.serverTwo]
            try? container.plexAccounts.save(record)
        }

        #expect(await container.unlockPlexProfile("910148789", server: server, pin: "4321") == .unlocked)

        let stored = try #require(container.plexAccounts.load(D.accountA))
        #expect(stored.token.token == "plextv-meanwhile")
        #expect(stored.ownedServerIDs == [D.serverTwo])
        #expect(stored.member("910148789")?.userToken == "plextv-kids")
    }

    /// The signed-in profile's plex.tv answer does not list the server (Kids lost the share), so the
    /// next profile's token is asked, and its answer names the connections.
    @Test func connectionsComeFromTheNextProfileWhenTheFirstAnswerLacksTheServer() async throws {
        let keychain = InMemoryKeychain()
        let stub = Self.plexTV(kidsSeesServerTwo: false, accountListsServerTwo: true)
        let container = makeContainer(stub, keychain: keychain)
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)
        let one = try #require(container.listKnownServers().first { $0.id == D.serverOne })
        #expect(await container.unlockPlexProfile("910148789", server: one, pin: "4321") == .unlocked)
        let two = try #require(container.listKnownServers().first { $0.id == D.serverTwo })
        try keychain.save("910148789", for: KeychainKeys.userID(serverID: D.serverTwo))
        let before = stub.sent.count

        let connections = await container.plexConnectionsFromAccounts(for: two)

        #expect(connections?.isEmpty == false)
        let asked = stub.sent.dropFirst(before).filter { $0.route == "GET resources" }.map(\.token)
        #expect(asked == ["plextv-kids", "plextv-\(D.accountA)"])
    }

    /// "Sign out on all devices" is offered where the backend can end a session on the server, and
    /// never on Plex, whose auth has no such route.
    @Test func signOutEverywhereIsNotOfferedOnPlex() async throws {
        let keychain = InMemoryKeychain()
        let container = makeContainer(Self.plexTV(), keychain: keychain)
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: [])
        let one = try #require(container.listKnownServers().first { $0.id == D.serverOne })
        try keychain.save(D.serverOne, for: KeychainKeys.activeServerID)
        container.pointLive(at: one, url: one.internalURL, token: "srv1-a")
        #expect(!container.offersSignOutEverywhere(serverID: D.serverOne))

        let jellyfin = DependencyContainer(keychainService: InMemoryKeychain(), httpClient: RecordingHTTPClient())
        let server = JellyfinServer(id: "jf", name: "Home", internalURL: URL(string: "http://10.0.0.2:8096"), externalURL: nil)
        try jellyfin.addServer(server)
        jellyfin.pointLive(at: server, url: server.internalURL, token: "t")
        #expect(jellyfin.offersSignOutEverywhere(serverID: "jf"))
    }

    /// "Add another profile" on a stored Plex record opens the plex.tv sign-in for that server; on
    /// any other record it stays the user picker.
    @Test func addingAProfileToAPlexServerSignsInThroughPlexTV() async throws {
        let container = makeContainer(Self.plexTV())
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: [])
        let one = try #require(container.listKnownServers().first { $0.id == D.serverOne })
        #expect(ServerSignInRoute(one) == .plex(serverID: D.serverOne, serverName: "One"))

        let jellyfin = JellyfinServer(id: "jf", name: "Home", internalURL: URL(string: "http://10.0.0.2:8096"), externalURL: nil)
        #expect(ServerSignInRoute(jellyfin) == .userPicker(jellyfin))
        let silo = JellyfinServer(id: "silo", name: "Silo", internalURL: URL(string: "http://10.0.0.3:8080"),
                                  externalURL: nil, backend: .silo)
        #expect(ServerSignInRoute(silo) == .userPicker(silo))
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

    /// A server only a Home user sees is missing from the account's own `resources`, so the stored
    /// Home user's token is asked for it (final review M7).
    @Test func connectionRefreshAsksHomeUsersForServersTheAccountDoesNotList() async throws {
        let stub = Self.plexTV(kidsSeesServerTwo: true)
        let container = makeContainer(stub)
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)
        let two = try #require(container.listKnownServers().first { $0.id == D.serverTwo })
        #expect(await container.unlockPlexProfile("910148789", server: two, pin: "4321") == .unlocked)
        _ = container.storePlexRecord(two.withPlexConnections([]))

        await container.refreshPlexConnectionsIfDue()

        #expect(container.listKnownServers().first { $0.id == D.serverTwo }?.plexConnections?.isEmpty == false)
        #expect(stub.sent.contains { $0.route == "GET resources" && $0.token == "plextv-kids" })
    }

    /// New connections reach the live connection too, so `isLocal` reads the list plex.tv names now
    /// (final review M1).
    @Test func refreshedConnectionsReachTheLiveConnection() async throws {
        let keychain = InMemoryKeychain()
        let container = makeContainer(Self.plexTV(), keychain: keychain)
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: [])
        let one = try #require(container.listKnownServers().first { $0.id == D.serverOne })
        try keychain.save(D.serverOne, for: KeychainKeys.activeServerID)
        container.pointLive(at: one, url: one.internalURL, token: "srv1-a")
        let moved = [PlexConnection(uri: URL(string: "https://10-20-20-220.abc.plex.direct:32400")!,
                                    isLocal: true, isRelay: false, isIPv6: false)]

        #expect(container.storeRefreshedPlexConnections(moved, serverID: D.serverOne) != nil)

        let live = try #require(container.liveConnection as? PlexClient)
        #expect(live.connections == moved)
    }

    // MARK: Fix round 1

    /// A PIN set on plex.tv after the import is asked on the next entry, and the token stored
    /// without it is gone (SHELL-202 class).
    @Test func pinAddedOnPlexTVIsAskedOnNextEntry() async throws {
        let home = HomeAnswer()
        let keychain = InMemoryKeychain()
        let container = makeContainer(Self.plexTV(home: home), keychain: keychain)
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)
        let server = try #require(container.listKnownServers().first { $0.id == D.serverOne })
        let guest = try #require(profiles(container, D.serverOne)["Guest"])
        #expect(!guest.asksServerPIN)

        home.protectedIDs = ["910148789", "910148790"]
        let current = await container.refreshPlexPINState(guest, server: server)
        #expect(current.asksServerPIN)
        #expect(current.token.isEmpty)
        #expect(profiles(container, D.serverOne)["Guest"]?.asksServerPIN == true)
        #expect(profiles(container, D.serverOne)["Guest"]?.token.isEmpty == true)
        let member = try #require(container.plexAccounts.load(D.accountA)?.member("910148790"))
        #expect(member.isProtected)
        #expect(member.userToken == nil)
        // It no longer joins a combined Home either.
        try keychain.save("srv1-guest", for: KeychainKeys.accessToken(serverID: D.serverOne))
        try keychain.save("910148790", for: KeychainKeys.userID(serverID: D.serverOne))
        #expect(container.secondaryCredential(serverID: D.serverOne) == nil)
    }

    @Test func failedHomeReadKeepsStoredState() async throws {
        let home = HomeAnswer()
        let container = makeContainer(Self.plexTV(home: home))
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)
        let server = try #require(container.listKnownServers().first { $0.id == D.serverOne })
        let guest = try #require(profiles(container, D.serverOne)["Guest"])
        let kids = try #require(profiles(container, D.serverOne)["Kids"])

        home.protectedIDs = nil
        #expect(await container.refreshPlexPINState(guest, server: server) == guest)
        #expect(await container.refreshPlexPINState(kids, server: server) == kids)
        #expect(profiles(container, D.serverOne)["Guest"] == guest)
        #expect(profiles(container, D.serverOne)["Kids"]?.asksServerPIN == true)
    }

    /// The Plex pad has four digits and submits by itself; the PIN state is read before it opens.
    @Test func enteringAPINUserOpensAFourDigitPad() async throws {
        let container = makeContainer(Self.plexTV())
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)
        let server = try #require(container.listKnownServers().first { $0.id == D.serverOne })
        let kids = try #require(profiles(container, D.serverOne)["Kids"])

        let entering = Task { await container.preparePlexProfile(kids, server: server) }
        for _ in 0..<200 where container.parentalGate.activeRequest == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(container.parentalGate.serverPINLength == 4)
        container.parentalGate.resolve(false)
        #expect(await entering.value == nil)
        #expect(container.parentalGate.serverPINLength == nil)
    }

    /// A second account that only has a share keeps the record owned, and the record keeps its place.
    @Test func secondAccountKeepsOwnershipAndOrder() async throws {
        let container = makeContainer(Self.plexTV())
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: [])
        let order = container.listKnownServers().map(\.id)
        let shared = [D.resource(id: D.serverOne, name: "One", owned: false, sourceTitle: "sodaliteplexa", token: "srv1-b")]
        try await container.importPlexAccount(token: D.token(D.accountB), servers: shared, homeUsers: [])

        let one = try #require(container.listKnownServers().first { $0.id == D.serverOne })
        #expect(one.owned == true)
        #expect(one.sharedBy == nil)
        #expect(container.listKnownServers().map(\.id) == order)
    }

    /// No access found at entry takes this device's session slot on that server with the profile.
    @Test func noAccessClearsTheSessionSlot() async throws {
        let keychain = InMemoryKeychain()
        let container = makeContainer(Self.plexTV(), keychain: keychain)
        try await container.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: homeOfA)
        let two = try #require(container.listKnownServers().first { $0.id == D.serverTwo })
        try keychain.save("stale", for: KeychainKeys.accessToken(serverID: D.serverTwo))
        try keychain.save("910148789", for: KeychainKeys.userID(serverID: D.serverTwo))

        #expect(await container.unlockPlexProfile("910148789", server: two, pin: "4321") == .noAccess)
        #expect(try keychain.loadString(for: KeychainKeys.userID(serverID: D.serverTwo)) == nil)
        #expect(try keychain.loadString(for: KeychainKeys.accessToken(serverID: D.serverTwo)) == nil)
    }

    /// An account `home/users` does not list is named from plex.tv's `user`, else a localized name.
    @Test func accountMissingFromHomeIsNamedByPlexTV() async throws {
        let named = makeContainer(Self.plexTV(accountName: "sodaliteplexa"))
        try await named.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: [])
        #expect(named.plexAccounts.load(D.accountA)?.name == "sodaliteplexa")
        #expect(profiles(named, D.serverOne)["sodaliteplexa"] != nil)

        let unnamed = makeContainer(Self.plexTV(accountName: nil))
        try await unnamed.importPlexAccount(token: D.token(D.accountA), servers: bothServers, homeUsers: [])
        let name = try #require(unnamed.plexAccounts.load(D.accountA)?.name)
        #expect(name == String(localized: "plex.account.fallbackName"))
        #expect(name != "plex.account.fallbackName")
    }
}

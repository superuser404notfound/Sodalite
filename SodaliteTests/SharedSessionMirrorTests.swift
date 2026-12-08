import Foundation
import Testing
@testable import Sodalite

/// The Top Shelf mirror names the backend next to the old `isEmby` flag. The extension is a
/// separate process that updates with the app, but a stale slot from the last build can still be
/// sitting in the keychain when it first runs, and it must keep rendering.
struct SharedSessionMirrorTests {
    // Captured from the encoder of the build before `backend` existed (isEmby true).
    private static let oldSession = #"{"accessToken":"tok1","isEmby":true,"serverURL":"http:\/\/emby.lan:8096","userID":"u1"}"#
    private static let oldParticipants = #"{"activeUserID":"u1","secondaries":[{"accessToken":"tok2","isEmby":true,"serverID":"s2","serverURL":"http:\/\/b.lan:8096","userID":"u2"}]}"#

    @Test func oldMirrorWithoutBackendReadsAsJellyfin() throws {
        let session = try #require(SharedSession.decode(Data(Self.oldSession.utf8)))
        #expect(session.backend == .jellyfin)
        #expect(session.isEmby == true)
        #expect(session.userID == "u1")

        let participants = try JSONDecoder().decode(ShelfParticipants.self, from: Data(Self.oldParticipants.utf8))
        let sessions = ShelfSessions(active: session, participants: participants)
        let secondary = try #require(sessions.secondaries.first)
        #expect(secondary.backend == .jellyfin)
        #expect(secondary.isEmby == true)
    }

    /// A newer app writing a backend an older reader does not know. The unknown string must not
    /// blank the shelf. (The reverse, an old extension reading a new slot, is plain Codable
    /// ignoring the extra key.)
    @Test func unknownBackendStillDecodesAsJellyfin() throws {
        let json = #"{"accessToken":"t","backend":"kodi","serverURL":"http://x.lan:1","userID":"u"}"#
        let session = try #require(SharedSession.decode(Data(json.utf8)))
        #expect(session.backend == .jellyfin)

        let member = #"{"activeUserID":"u","secondaries":[{"accessToken":"t","backend":"kodi","serverID":"s","serverURL":"http://y.lan:1","userID":"u2"}]}"#
        let participants = try JSONDecoder().decode(ShelfParticipants.self, from: Data(member.utf8))
        let sessions = ShelfSessions(active: session, participants: participants)
        #expect(sessions.secondaries.first?.backend == .jellyfin)
    }

    @Test func jellyfinAndEmbySlotsCarryNoBackendKey() throws {
        let url = URL(string: "http://emby.lan:8096")!
        let emby = try #require(SharedSessionMirror.encodedPayload(
            serverURL: url, userID: "u1", accessToken: "t", isEmby: true, backend: .jellyfin))
        let embyJSON = try #require(JSONSerialization.jsonObject(with: emby) as? [String: Any])
        #expect(embyJSON["backend"] == nil)
        #expect(embyJSON["isEmby"] as? Bool == true)

        let jelly = try #require(SharedSessionMirror.encodedPayload(
            serverURL: url, userID: "u1", accessToken: "t", isEmby: false, backend: .jellyfin))
        let jellyJSON = try #require(JSONSerialization.jsonObject(with: jelly) as? [String: Any])
        #expect(jellyJSON["backend"] == nil)
        #expect(jellyJSON["isEmby"] == nil)

        // And the extension's reader takes what the writer wrote.
        #expect(SharedSession.decode(emby)?.isEmby == true)
        #expect(SharedSession.decode(jelly)?.isEmby == false)
        #expect(SharedSession.decode(jelly)?.backend == .jellyfin)
    }

    /// Every backend is Jellyfin today, so the field is pinned at the payload level.
    @Test func aNamedBackendRoundTripsThroughSlotAndMember() throws {
        let slot = try JSONEncoder().encode(SharedSessionMirror.Payload(
            serverURL: "http://s.lan:1", userID: "u", accessToken: "t", backend: "silo"))
        #expect(SharedSession.decode(slot)?.backend == .silo)

        let member = ShelfParticipants.Member(serverID: "s", serverURL: "http://b.lan:1", userID: "u",
                                              accessToken: "t", isEmby: nil, backend: "silo")
        let data = try JSONEncoder().encode(ShelfParticipants(activeUserID: "u", secondaries: [member]))
        let participants = try JSONDecoder().decode(ShelfParticipants.self, from: data)
        let active = try #require(SharedSession.decode(slot))
        let sessions = ShelfSessions(active: active, participants: participants)
        #expect(sessions.secondaries.first?.backend == .silo)
    }

    /// A Plex session's slot carries the proved address and the server's own token, and nothing the
    /// account holds besides: no plex.tv token, no Home user's plex.tv token, no device key. A
    /// Jellyfin slot written by the same path stays byte for byte what it was.
    @MainActor
    @Test func plexMirrorCarriesOnlyServerToken() throws {
        let container = DependencyContainer(
            keychainService: InMemoryKeychain(), httpClient: PlexTVStub { _ in .init(status: 404) },
            defaults: UserDefaults(suiteName: "plex-mirror-\(UUID().uuidString)")!)
        let plex = JellyfinServer(id: PlexTestData.serverOne, name: "One",
                                  url: URL(string: "https://plex.example.com:32400")!, backend: .plex)
        let jellyfin = JellyfinServer(id: "mirror-jf", name: "Jelly", url: URL(string: "http://jf.lan:8096")!)
        try container.addServer(plex)
        try container.addServer(jellyfin)
        let accountToken = PlexTestData.token(PlexTestData.accountA)
        try container.plexAccounts.save(PlexAccountRecord(
            accountID: PlexTestData.accountA, name: "sodaliteplexa", token: accountToken,
            members: [.init(id: PlexTestData.accountA, uuid: "a-uuid", name: "sodaliteplexa", isProtected: false,
                            userToken: "home-user-plextv-token"),
                      .init(id: "910148789", uuid: "kids-uuid", name: "Kids", isProtected: true,
                            userToken: "kids-plextv-token")]))
        try container.keychainService.save(Data("device-key-bytes".utf8), for: KeychainKeys.plexDeviceKey)
        try container.rememberUser(RememberedUser(
            id: PlexTestData.accountA, serverID: plex.id, name: "sodaliteplexa", imageTag: nil, token: "srv-token",
            accountID: PlexAccountRecord.profileAccountID(PlexTestData.accountA)))
        try container.keychainService.save("srv-token", for: KeychainKeys.accessToken(serverID: plex.id))
        try container.keychainService.save(PlexTestData.accountA, for: KeychainKeys.userID(serverID: plex.id))
        try container.keychainService.save("jf-token", for: KeychainKeys.accessToken(serverID: jellyfin.id))
        try container.keychainService.save("jf-user", for: KeychainKeys.userID(serverID: jellyfin.id))

        let proved = URL(string: "https://10-20-20-219.c5b5b46d.plex.direct:32400")!
        let data = try #require(container.sessionMirrorPayload(server: plex, resolvedURL: proved))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["serverURL", "userID", "accessToken", "backend", "deviceID"])
        #expect(json["backend"] as? String == "plex")
        #expect(json["serverURL"] as? String == proved.absoluteString)
        #expect(json["accessToken"] as? String == "srv-token")
        #expect(json["deviceID"] as? String == JellyfinClient.getOrCreateDeviceID())
        let raw = String(decoding: data, as: UTF8.self)
        for secret in [accountToken.token, "home-user-plextv-token", "kids-plextv-token", "device-key-bytes",
                       Data("device-key-bytes".utf8).base64EncodedString()] {
            #expect(!raw.contains(secret))
        }

        let session = try #require(SharedSession.decode(data))
        #expect(session.backend == .plex)
        #expect(session.accessToken == "srv-token")
        #expect(session.baseURL == proved)

        let jellyfinSlot = try #require(container.sessionMirrorPayload(server: jellyfin, resolvedURL: jellyfin.url))
        let sorted = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: jellyfinSlot),
                                                options: [.sortedKeys])
        #expect(String(decoding: sorted, as: UTF8.self)
                == #"{"accessToken":"jf-token","serverURL":"http:\/\/jf.lan:8096","userID":"jf-user"}"#)
    }

    /// A Plex member of a combined shelf decodes with its backend and install id.
    @Test func plexMemberRoundTrips() throws {
        let member = ShelfParticipants.Member(serverID: "s", serverURL: "https://p.plex.direct:32400", userID: "u",
                                              accessToken: "srv", backend: "plex", deviceID: "device-1")
        let data = try JSONEncoder().encode(ShelfParticipants(activeUserID: "u", secondaries: [member]))
        let participants = try JSONDecoder().decode(ShelfParticipants.self, from: data)
        let active = SharedSession(baseURL: URL(string: "http://jf.lan:8096")!, userID: "u", accessToken: "t")
        let secondary = try #require(ShelfSessions(active: active, participants: participants).secondaries.first)
        #expect(secondary.backend == .plex)
        #expect(secondary.deviceID == "device-1")
        #expect(ShelfAPIs.make(for: secondary) is PlexShelfAPI)
    }
}

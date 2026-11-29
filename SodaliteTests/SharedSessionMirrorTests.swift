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
        let json = #"{"accessToken":"t","backend":"plex","serverURL":"http://x.lan:1","userID":"u"}"#
        let session = try #require(SharedSession.decode(Data(json.utf8)))
        #expect(session.backend == .jellyfin)

        let member = #"{"activeUserID":"u","secondaries":[{"accessToken":"t","backend":"plex","serverID":"s","serverURL":"http://y.lan:1","userID":"u2"}]}"#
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
}

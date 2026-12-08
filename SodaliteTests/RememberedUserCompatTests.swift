import Foundation
import Testing
@testable import Sodalite

/// A remembered profile is written to the keychain and into the iCloud server record, and older
/// builds read both. The fields Silo added must leave a Jellyfin profile byte for byte as 1.1.1
/// wrote it.
@Suite("Remembered profile compatibility")
@MainActor
struct RememberedUserCompatTests {
    /// One remembered profile exactly as build 1.1.1 encoded it (sorted keys, the record's form).
    /// Taken from the 1.1.1 server record in `ServerRecordCompatTests.payloadFromBuild111`.
    static let profileFromBuild111 =
        #"{"addedAt":785000000,"id":"u1","imageTag":"av1","name":"Vincent","serverID":"srv-a1","token":"tok-u1"}"#

    private static func sortedEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    @Test func jellyfinRememberedUserBytesUnchanged() throws {
        let user = RememberedUser(
            id: "u1", serverID: "srv-a1", name: "Vincent", imageTag: "av1", token: "tok-u1",
            addedAt: Date(timeIntervalSinceReferenceDate: 785_000_000))
        let bytes = String(decoding: try Self.sortedEncoder().encode(user), as: UTF8.self)
        #expect(bytes == Self.profileFromBuild111)
        // The keychain form (no sorting) names the same keys and nothing else.
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(user)) as? [String: Any]
        #expect(Set(plain.map { Array($0.keys) } ?? []) == ["addedAt", "id", "imageTag", "name", "serverID", "token"])
    }

    @Test func profileFromBuild111Decodes() throws {
        let user = try JSONDecoder().decode(RememberedUser.self, from: Data(Self.profileFromBuild111.utf8))
        #expect(user.id == "u1")
        #expect(user.profileToken == nil)
        #expect(user.accountID == nil)
        #expect(!user.isAccountProfile)
        #expect(user.avatar == .user(id: "u1", tag: "av1"))
    }

    /// An account profile round-trips its extra fields, and a 1.1.1 reader (which knows only the
    /// old six) still reads it.
    @Test func accountProfileRoundTrips() throws {
        let user = RememberedUser(
            id: "p1", serverID: "silo-1", name: "Kids", imageTag: "/avatars/presets/fox.png", token: "access",
            addedAt: Date(timeIntervalSinceReferenceDate: 785_000_000),
            profileToken: "pt", accountID: "2", pinLocked: true)
        let data = try JSONEncoder().encode(user)
        #expect(try JSONDecoder().decode(RememberedUser.self, from: data) == user)
        #expect(user.avatar == .url(URL(string: "/avatars/presets/fox.png")!, expires: nil))
        #expect(user.withToken("access-2").profileToken == "pt")
        #expect(user.renamed("Kinder", imageTag: nil).accountID == "2")

        let old = try JSONDecoder().decode(OldRememberedUser.self, from: data)
        #expect(old.token == "access")
    }
}

extension RememberedUserCompatTests {
    /// A Plex Home user's profile: the prefixed account id keeps it apart from a Silo account's,
    /// and a 1.1.1 reader still reads it.
    @Test func plexProfileRoundTrips() throws {
        let user = RememberedUser(
            id: "910148789", serverID: "c5b5b46d3741cb6dfd0e5aafcbbd95003b2fac6b", name: "Kids",
            imageTag: "https://plex.tv/users/ca3f1c7f9bacea4a/avatar", token: "",
            addedAt: Date(timeIntervalSinceReferenceDate: 785_000_000),
            accountID: "plex:910126640", pinLocked: true)
        let data = try JSONEncoder().encode(user)
        #expect(try JSONDecoder().decode(RememberedUser.self, from: data) == user)
        #expect(user.isAccountProfile)
        #expect(user.asksServerPIN)
        #expect(PlexAccountRecord.bareAccountID(of: user.accountID) == "910126640")
        #expect(PlexAccountRecord.bareAccountID(of: "2") == nil)
        #expect(try JSONDecoder().decode(OldRememberedUser.self, from: data).name == "Kids")
    }
}

/// The remembered profile as 1.1.1 declared it.
private struct OldRememberedUser: Decodable {
    let id: String
    let serverID: String
    let name: String
    let imageTag: String?
    let token: String
    let addedAt: Date
}

import Foundation
import Testing
@testable import Sodalite

/// A server record lives in the keychain list and travels to every other device through iCloud,
/// where builds older and newer than this one read it. These pin that both directions still work.
@Suite("Server record compatibility", .serialized)
@MainActor
struct ServerRecordCompatTests {
    @Test func serverRecordWithoutBackendReadsAsJellyfin() throws {
        let json = #"{"id":"a","name":"Home","internalURL":"http:\/\/10.0.0.2:8096","url":"http:\/\/10.0.0.2:8096","kind":"emby"}"#
        let server = try JSONDecoder().decode(JellyfinServer.self, from: Data(json.utf8))
        #expect(server.backend == .jellyfin)
        #expect(server.kind == .emby)
    }

    @Test func jellyfinRecordEncodesWithoutBackendKey() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let server = JellyfinServer(
                id: "a", name: "Home", internalURL: URL(string: "http://10.0.0.2:8096"), externalURL: nil, kind: kind)
            let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(server)) as? [String: Any])
            #expect(Set(json.keys) == ["id", "name", "internalURL", "url", "kind"])
        }
    }

    @Test func anotherBackendIsStoredAndReadBack() throws {
        let server = JellyfinServer(
            id: "a", name: "Home", internalURL: nil, externalURL: URL(string: "https://silo.example.org"), backend: .silo)
        let data = try JSONEncoder().encode(server)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["backend"] as? String == "silo")
        let back = try JSONDecoder().decode(JellyfinServer.self, from: data)
        #expect(back.backend == .silo)
        #expect(back == server)
    }

    /// The Plex fields (`plexConnections`, `owned`, `sourceTitle`) are left out while nil, so a
    /// Jellyfin, Emby or Silo record writes the same keys and values the builds before Plex wrote.
    /// Compared as parsed JSON, not as bytes: the encoder's key order is not part of the format.
    @Test func jellyfinAndSiloRecordKeysAndValuesUnchanged() throws {
        let jellyfin = JellyfinServer(
            id: "a", name: "Home", internalURL: URL(string: "http://10.0.0.2:8096"),
            externalURL: URL(string: "https://jf.example.org"), version: "10.11.2", kind: .emby)
        let silo = JellyfinServer(
            id: "b", name: "Silo", internalURL: nil, externalURL: URL(string: "https://silo.example.org"),
            version: "f87aae6a", backend: .silo)
        let expected = [
            #"{"id":"a","name":"Home","internalURL":"http:\/\/10.0.0.2:8096","externalURL":"https:\/\/jf.example.org","url":"http:\/\/10.0.0.2:8096","version":"10.11.2","kind":"emby"}"#,
            #"{"id":"b","name":"Silo","externalURL":"https:\/\/silo.example.org","url":"https:\/\/silo.example.org","version":"f87aae6a","kind":"jellyfin","backend":"silo"}"#,
        ]
        for (server, json) in zip([jellyfin, silo], expected) {
            let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(server)) as? NSDictionary
            let old = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary
            #expect(written == old)
            let back = try JSONDecoder().decode(JellyfinServer.self, from: Data(json.utf8))
            #expect(back == server)
            #expect(back.plexConnections == nil && back.owned == nil && back.sourceTitle == nil)
        }
    }

    @Test func unknownServerKindDecodesAsJellyfin() throws {
        #expect(try JSONDecoder().decode(ServerKind.self, from: Data(#""plex""#.utf8)) == .jellyfin)
        #expect(try JSONDecoder().decode(ServerKind.self, from: Data(#""emby""#.utf8)) == .emby)
        let json = #"{"id":"a","name":"Home","url":"http:\/\/10.0.0.2:8096","kind":"plex"}"#
        #expect(try JSONDecoder().decode(JellyfinServer.self, from: Data(json.utf8)).kind == .jellyfin)
    }

    /// The keychain holds every server in one array, so one record a newer build wrote must not
    /// take the others down with it.
    @Test func unknownBackendDecodesAsJellyfinWithoutLosingTheList() throws {
        #expect(try JSONDecoder().decode(BackendKind.self, from: Data(#""kodi""#.utf8)) == .jellyfin)
        let list = #"""
        [{"id":"a","name":"Home","url":"http:\/\/10.0.0.2:8096","kind":"jellyfin"},
         {"id":"b","name":"Cabin","url":"https:\/\/cabin.example.org","kind":"weird","backend":"kodi"}]
        """#
        let servers = try JSONDecoder().decode([JellyfinServer].self, from: Data(list.utf8))
        #expect(servers.map(\.id) == ["a", "b"])
        #expect(servers[1].backend == .jellyfin)
        #expect(servers[1].kind == .jellyfin)
    }

    @Test func syncPayloadFromOldBuildDecodes() throws {
        let payload = try JSONDecoder().decode(ServerSyncPayload.self, from: Data(Self.payloadFromBuild111.utf8))
        #expect(payload.server.id == "srv-a1")
        #expect(payload.server.kind == .emby)
        #expect(payload.server.backend == .jellyfin)
        #expect(payload.server.internalURL == URL(string: "http://10.0.0.2:8096"))
        #expect(payload.server.externalURL == URL(string: "https://jf.example.org"))
        #expect(payload.server.version == "10.11.2")
        #expect(payload.rememberedUsers.map(\.id) == ["u1"])
        #expect(payload.rememberedUsers.first?.imageTag == "av1")
        #expect(payload.jellyfinPasswords == ["u1": "pw1"])
        #expect(payload.seerrSessions.first?.seerrServer.id == "seerr-1")
        #expect(payload.homeRows?.librarySorts == ["library-lib1": "title:ascending"])
        #expect(payload.defaultUserID == "u1")
        #expect(payload.isDefaultServer == true)
        #expect(payload.addedAt == Date(timeIntervalSinceReferenceDate: 780_000_000))
        #expect(payload.urlsUpdatedAt == Date(timeIntervalSinceReferenceDate: 781_000_000))
        // And back out unchanged: this build adds nothing to a Jellyfin record.
        let again = try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? NSDictionary
        let old = try JSONSerialization.jsonObject(with: Data(Self.payloadFromBuild111.utf8)) as? NSDictionary
        #expect(again == old)
    }

    @Test func syncPayloadFromThisBuildDecodesWithOldTypes() throws {
        let server = JellyfinServer(
            id: "srv-a1", name: "Home", internalURL: URL(string: "http://10.0.0.2:8096"),
            externalURL: URL(string: "https://jf.example.org"), version: "10.11.2", kind: .emby)
        let current = try JSONDecoder().decode(ServerSyncPayload.self, from: Data(Self.payloadFromBuild111.utf8))
        var payload = current
        payload.server = server
        let old = try JSONDecoder().decode(OldServerSyncPayload.self, from: JSONEncoder().encode(payload))
        #expect(old.server.id == "srv-a1")
        #expect(old.server.kind == .emby)
        #expect(old.server.internalURL == server.internalURL)
        #expect(old.server.externalURL == server.externalURL)
        #expect(old.rememberedUsers.map(\.id) == ["u1"])
        #expect(old.rememberedUsers.first?.token == "tok-u1")
        #expect(old.seerrSessions.first?.seerrServer.internalURL == URL(string: "http://10.0.0.3:5055"))
        #expect(old.homeRows?.librarySorts == ["library-lib1": "title:ascending"])
        #expect(old.urlsUpdatedAt == payload.urlsUpdatedAt)
    }

    private func device() throws -> DependencyContainer {
        let device = DependencyContainer(
            keychainService: InMemoryKeychain(),
            defaults: UserDefaults(suiteName: "server-compat-\(UUID().uuidString)")!
        )
        try device.addServer(JellyfinServer(
            id: "srv-a1", name: "Home", internalURL: URL(string: "http://10.0.0.2:8096"),
            externalURL: URL(string: "https://jf.example.org"), kind: .emby, backend: .silo))
        return device
    }

    /// The 1.1.1 record with its kind removed (a build from before Emby support) and a moved
    /// external address, so the test can tell which branch of the apply ran.
    private func recordFromBeforeEmby() throws -> ServerSyncPayload {
        var record = try #require(try JSONSerialization.jsonObject(with: Data(Self.payloadFromBuild111.utf8)) as? [String: Any])
        var server = try #require(record["server"] as? [String: Any])
        server.removeValue(forKey: "kind")
        server["externalURL"] = "https://moved.example.org"
        record["server"] = server
        let payload = try JSONDecoder().decode(ServerSyncPayload.self, from: JSONSerialization.data(withJSONObject: record))
        #expect(payload.server.kind == .jellyfin)
        #expect(payload.server.backend == .jellyfin)
        return payload
    }

    /// The rule from Emby support, now for the backend too: what a device detected stays, whatever
    /// an iCloud record from an older build says. This device never edited its URLs, so the
    /// record's URLs win and only kind and backend are kept.
    @Test func aCloudRecordNeverOverridesADetectedKindOrBackend() throws {
        let device = try device()
        device.applyServerPayload(try recordFromBeforeEmby())

        let stored = try #require(device.listKnownServers().first { $0.id == "srv-a1" })
        #expect(stored.externalURL == URL(string: "https://moved.example.org"))
        #expect(stored.kind == .emby)
        #expect(stored.backend == .silo)
    }

    /// The other branch: a URL edit here is newer than the record, so the local URLs stay, and the
    /// kind and backend still do.
    @Test func aCloudRecordKeepsKindAndBackendWhenLocalURLsWin() throws {
        let device = try device()
        try device.updateServerURLs(
            serverID: "srv-a1", internalURL: URL(string: "http://10.0.0.2:8096"),
            externalURL: URL(string: "https://edited.example.org"))
        device.applyServerPayload(try recordFromBeforeEmby())

        let stored = try #require(device.listKnownServers().first { $0.id == "srv-a1" })
        #expect(stored.externalURL == URL(string: "https://edited.example.org"))
        #expect(stored.kind == .emby)
        #expect(stored.backend == .silo)
    }

    @Test func homeRowCollectionTypesReadAsBefore() throws {
        let stored = #"""
        [{"type":"libraryLatest","isEnabled":true,"sortOrder":0,"libraryID":"l1","libraryName":"Movies","collectionType":"movies"},
         {"type":"libraryLatest","isEnabled":true,"sortOrder":1,"libraryID":"l2","libraryName":"Shows","collectionType":"tvshows"},
         {"type":"libraryLatest","isEnabled":false,"sortOrder":2,"libraryID":"l3","libraryName":"Sets","collectionType":"boxsets"},
         {"type":"libraryLatest","isEnabled":true,"sortOrder":3,"libraryID":"l4","libraryName":"Odd","collectionType":"somethingnew"}]
        """#
        let rows = try JSONDecoder().decode([HomeRowConfig].self, from: Data(stored.utf8))
        #expect(rows.map(\.libraryType) == [.movies, .tvshows, .boxsets, .unknown])
        #expect(rows.map(\.collectionType) == ["movies", "tvshows", "boxsets", "somethingnew"])
        #expect(rows.map(\.systemImage) == [
            HomeRowType.libraryLatest.systemImage, "tv", HomeRowType.collections.systemImage, HomeRowType.libraryLatest.systemImage,
        ])
        let again = try JSONSerialization.jsonObject(with: JSONEncoder().encode(rows)) as? NSArray
        #expect(again == (try JSONSerialization.jsonObject(with: Data(stored.utf8)) as? NSArray))
    }

    // MARK: - Fixtures

    /// `ServerSyncPayload` as 1.1.1 writes it (captured with the encoder at 4bc00e52, keys sorted
    /// for reading; the decoder does not care about the order).
    static let payloadFromBuild111 = #"{"addedAt":780000000,"defaultUserID":"u1","forgottenUsers":{"u9":784000000},"homeRows":{"collectionGrouping":"byCollection","configsJSON":"W3sidHlwZSI6ImxhdGVzdE1vdmllcyIsImlzRW5hYmxlZCI6dHJ1ZSwic29ydE9yZGVyIjowfV0=","librarySorts":{"library-lib1":"title:ascending"},"mergeCWNextUp":true,"rewatchNextUp":false},"isDefaultServer":true,"jellyfinPassword":"pw1","jellyfinPasswords":{"u1":"pw1"},"passwordUserID":"u1","rememberedUsers":[{"addedAt":785000000,"id":"u1","imageTag":"av1","name":"Vincent","serverID":"srv-a1","token":"tok-u1"}],"schemaVersion":1,"seerrSessions":[{"cookie":"connect.sid=abc","jellyfinServerID":"srv-a1","jellyfinUserID":"u1","seerrServer":{"id":"seerr-1","internalURL":"http:\/\/10.0.0.3:5055","url":"http:\/\/10.0.0.3:5055"}}],"server":{"externalURL":"https:\/\/jf.example.org","id":"srv-a1","internalURL":"http:\/\/10.0.0.2:8096","kind":"emby","name":"Home","url":"http:\/\/10.0.0.2:8096","version":"10.11.2"},"updatedAt":786000000,"urlsUpdatedAt":781000000}"#
}

/// The shapes 1.1.1 decodes a server record with (as of 4bc00e52), so a record this build writes
/// is checked against what an older device actually reads.
private struct OldServerSyncPayload: Decodable {
    var schemaVersion: Int
    var updatedAt: Date
    var server: OldJellyfinServer
    var rememberedUsers: [OldRememberedUser]
    var jellyfinPassword: String?
    var passwordUserID: String?
    var jellyfinPasswords: [String: String]?
    var seerrSessions: [OldRememberedSeerrSession]
    var homeRows: OldHomeRowsSyncState?
    var defaultUserID: String?
    var forgottenUsers: [String: Date]?
    var isDefaultServer: Bool?
    var addedAt: Date?
    var urlsUpdatedAt: Date?
}

private enum OldServerKind: String, Decodable {
    case jellyfin
    case emby
}

private struct OldJellyfinServer: Decodable {
    let id: String
    let name: String
    let internalURL: URL?
    let externalURL: URL?
    let version: String?
    let kind: OldServerKind

    enum CodingKeys: String, CodingKey {
        case id, name, url, internalURL, externalURL, version, kind
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        version = try container.decodeIfPresent(String.self, forKey: .version)
        kind = (try? container.decodeIfPresent(OldServerKind.self, forKey: .kind)) ?? .jellyfin
        let internalURL = try container.decodeIfPresent(URL.self, forKey: .internalURL)
        let externalURL = try container.decodeIfPresent(URL.self, forKey: .externalURL)
        if internalURL != nil || externalURL != nil {
            self.internalURL = internalURL
            self.externalURL = externalURL
        } else {
            let legacy = try container.decode(URL.self, forKey: .url)
            self.internalURL = ServerURLClassifier.isInternal(legacy) ? legacy : nil
            self.externalURL = ServerURLClassifier.isInternal(legacy) ? nil : legacy
        }
    }
}

private struct OldRememberedUser: Decodable {
    let id: String
    let serverID: String
    let name: String
    let imageTag: String?
    let token: String
    let addedAt: Date
}

private struct OldRememberedSeerrSession: Decodable {
    let jellyfinUserID: String
    let jellyfinServerID: String
    let seerrServer: OldSeerrServer
    let cookie: String
}

private struct OldSeerrServer: Decodable {
    let id: String
    let internalURL: URL?
    let externalURL: URL?

    enum CodingKeys: String, CodingKey { case id, url, internalURL, externalURL }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        let internalURL = try container.decodeIfPresent(URL.self, forKey: .internalURL)
        let externalURL = try container.decodeIfPresent(URL.self, forKey: .externalURL)
        if internalURL != nil || externalURL != nil {
            self.internalURL = internalURL
            self.externalURL = externalURL
        } else {
            let legacy = try container.decode(URL.self, forKey: .url)
            self.internalURL = ServerURLClassifier.isInternal(legacy) ? legacy : nil
            self.externalURL = ServerURLClassifier.isInternal(legacy) ? nil : legacy
        }
    }
}

private struct OldHomeRowsSyncState: Decodable {
    var configsJSON: Data?
    var mergeCWNextUp: Bool
    var rewatchNextUp: Bool
    var collectionGrouping: String?
    var librarySorts: [String: String]?
}

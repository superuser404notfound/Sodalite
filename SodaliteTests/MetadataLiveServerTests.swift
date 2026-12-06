import Foundation
import Testing
@testable import Sodalite

/// The metadata editor against real servers. Off unless a server is named, with the same variables
/// as the other live suites (`TEST_RUNNER_SODALITE_JELLYFIN_*`, `_EMBY_*`, `_SILO_*`). The account
/// needs the server's metadata right: a Jellyfin or Emby administrator, a Silo account with the
/// admin role or `metadata_curation`.
///
/// It writes to the first movie of the server: it changes the tagline, reads it back, checks that
/// nothing else moved, and puts the item back as it was, locks included. Identify only searches;
/// applying a match or a refresh would replace the item's metadata for good.
@Suite("Metadata live servers", .serialized)
@MainActor
struct MetadataLiveServerTests {
    /// What a write is allowed to change on a Jellyfin or Emby item besides the edited field.
    private static let volatileKeys: Set<String> = ["Taglines", "LockedFields", "DateLastSaved", "Etag", "UserData", "DateLastRefreshed"]

    @Test(.enabled(if: JellyfinContractLiveConfig.current != nil))
    func jellyfinWriteKeepsEveryOtherField() async throws {
        let config = try #require(JellyfinContractLiveConfig.current)
        try await roundTrip(url: config.url, user: config.user, password: config.password, kind: .jellyfin)
    }

    @Test(.enabled(if: EmbyLiveConfig.current != nil))
    func embyWriteKeepsEveryOtherField() async throws {
        let config = try #require(EmbyLiveConfig.current)
        try await roundTrip(url: config.url, user: config.user, password: config.password, kind: .emby)
    }

    private func roundTrip(url: URL, user: String, password: String, kind: ServerKind) async throws {
        let client = JellyfinClient()
        client.baseURL = url
        client.serverKind = kind
        let auth = try await JellyfinAuthService(client: client).login(username: user, password: password)
        client.accessToken = auth.accessToken
        let userID = auth.user.id
        #expect(auth.user.canEditMetadata, "the account needs admin rights")

        var query = MediaQuery(fields: .minimal)
        query.kinds = [.movie]
        query.sort = [.title]
        query.page = .first(1)
        let movie = try #require(try await JellyfinLibraryService(client: client).getItems(userID: userID, query: query).items.first)
        let rawBefore = try await raw(client, userID: userID, itemID: movie.id)

        let service = JellyfinMetadataService(client: client)
        let before = try await service.editableMetadata(userID: userID, itemID: movie.id)
        #expect(before.kind == .movie)
        var edited = before.draft
        edited.tagline = before.draft.tagline + " (Sodalite live test)"

        do {
            try await service.saveMetadata(userID: userID, itemID: movie.id, from: before.draft, to: edited)
            let after = try await service.editableMetadata(userID: userID, itemID: movie.id)
            #expect(after.draft.tagline == edited.normalized.tagline)
            var expected = after.draft
            expected.tagline = before.draft.tagline
            #expect(expected == before.draft, "a field other than the tagline moved")

            let rawAfter = try await raw(client, userID: userID, itemID: movie.id)
            let moved = Set(rawBefore.keys).union(rawAfter.keys).subtracting(Self.volatileKeys)
                .filter { rawBefore[$0] != rawAfter[$0] }
            #expect(moved.isEmpty, "the write changed \(moved.sorted())")
            #expect(rawAfter["LockedFields"].map(Self.strings)?.contains("Overview") == true)

            let matches = try await service.identifyCandidates(itemID: movie.id, kind: .movie, name: before.draft.title,
                                                               year: before.draft.year)
            print("[MetadataLive] \(kind): \(matches.count) Identify candidates for \(before.draft.title)")
        } catch {
            Issue.record(error)
        }
        // The item as read at the start, locks included.
        try await client.request(endpoint: JellyfinMetadataEndpoint.update(itemID: movie.id, payload: .object(rawBefore)))
        let restored = try await raw(client, userID: userID, itemID: movie.id)
        #expect(restored["Taglines"] == rawBefore["Taglines"])
        #expect(restored["LockedFields"] == rawBefore["LockedFields"])
    }

    @Test(.enabled(if: SiloLiveConfig.current != nil))
    func siloPatchKeepsEveryOtherField() async throws {
        let config = try #require(SiloLiveConfig.current)
        let client = SiloClient()
        client.baseURL = config.url
        let signedIn = try await SiloAuthService(client: client, serverID: "live")
            .login(username: config.user, password: config.password)
        #expect(signedIn.user.canEditMetadata, "the account needs metadata_curation on its primary profile")
        let catalog = SiloCatalog(client: client)
        let libraries = try await SiloLibraryService(catalog: catalog).getLibraries(userID: signedIn.user.id)
        let movies = try #require(libraries.first { $0.type == .movies })
        let query = MediaQuery(parent: movies.id, kinds: [.movie], sort: [.title], direction: .ascending,
                               page: .first(1), fields: .row)
        let movie = try #require(try await SiloLibraryService(catalog: catalog).getItems(userID: signedIn.user.id, query: query).items.first)
        let dtoBefore = try await client.send(SiloQueryEncoding.itemRequest(id: movie.id), as: SiloCatalogItemDTO.self)

        let service = SiloMetadataService(client: client)
        let before = try await service.editableMetadata(userID: signedIn.user.id, itemID: movie.id)
        var edited = before.draft
        edited.tagline = before.draft.tagline + " (Sodalite live test)"
        do {
            try await service.saveMetadata(userID: signedIn.user.id, itemID: movie.id, from: before.draft, to: edited)
            let after = try await service.editableMetadata(userID: signedIn.user.id, itemID: movie.id)
            #expect(after.draft.tagline == edited.normalized.tagline)
            var expected = after.draft
            expected.tagline = before.draft.tagline
            #expect(expected == before.draft, "a field other than the tagline moved")
            let dtoAfter = try await client.send(SiloQueryEncoding.itemRequest(id: movie.id), as: SiloCatalogItemDTO.self)
            #expect(dtoAfter.lockedFields?.contains(SiloMetadataMapping.Lock.overview.rawValue) == true)

            let matches = try await service.identifyCandidates(itemID: movie.id, kind: .movie, name: before.draft.title, year: nil)
            print("[MetadataLive] silo: \(matches.count) Identify candidates for \(before.draft.title)")
        } catch {
            Issue.record(error)
        }
        try await client.send(SiloMetadataRequests.update(id: movie.id, body: [
            "tagline": .string(before.draft.tagline),
            "locked_fields": .array((dtoBefore.lockedFields ?? []).map { .number(Double($0)) }),
        ]))
        let restored = try await client.send(SiloQueryEncoding.itemRequest(id: movie.id), as: SiloCatalogItemDTO.self)
        #expect((restored.tagline ?? "") == before.draft.tagline)
        #expect((restored.lockedFields ?? []) == (dtoBefore.lockedFields ?? []))
        try await SiloAuthService(client: client, serverID: "live").revokeCurrentSession()
    }

    private func raw(_ client: JellyfinClient, userID: String, itemID: String) async throws -> [String: JSONValue] {
        let value = try await client.request(endpoint: JellyfinMetadataEndpoint.item(userID: userID, itemID: itemID),
                                             responseType: JSONValue.self)
        return try #require(value.objectValue)
    }

    private static func strings(_ value: JSONValue) -> [String] {
        guard case .array(let values) = value else { return [] }
        return values.compactMap(\.stringValue)
    }
}

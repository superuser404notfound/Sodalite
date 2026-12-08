import Foundation
import Testing
@testable import Sodalite

/// The metadata editor on a Plex server: every write names its item (`/library/metadata/{id}`,
/// never the section form that edits every item of a type), each changed field is locked, genres
/// go as a diff, and only the server owner's own profile gets the editor.
@Suite("Plex metadata", .serialized)
@MainActor
struct PlexMetadataTests {
    private typealias D = PlexTestData

    private nonisolated static func fixture(_ name: String) -> PlexTVStub.Answer {
        PlexTVStub.Answer(body: (try? ServerProbeBackendTests.fixture(name)) ?? Data())
    }

    private nonisolated static let answers: @Sendable (PlexTVStub.Sent) -> PlexTVStub.Answer = { sent in
        switch (sent.method, sent.path) {
        case ("GET", "/library/metadata/2"): return fixture("plex-metadata-movie-after-edit")
        case ("GET", "/library/metadata/2/matches"): return fixture("plex-metadata-matches-get")
        case ("GET", "/library/metadata/3/matches"): return fixture("plex-metadata-matches-show")
        default: return PlexTVStub.Answer()
        }
    }

    private func backend() -> (PlexBackend, PlexTVStub) {
        let stub = PlexTVStub(Self.answers)
        let client = PlexClient(httpClient: stub, deviceID: "device-1")
        client.baseURL = URL(string: "http://10.0.0.5:32400")
        client.accessToken = "server-token"
        return (PlexBackend(client: client, serverID: D.serverOne), stub)
    }

    private func editor(_ backend: PlexBackend) throws -> MetadataBackend {
        try #require(backend.metadata)
    }

    private func pairs(_ sent: PlexTVStub.Sent) -> [String] {
        sent.query.map { "\($0.name)=\($0.value ?? "")" }
    }

    @Test func saveNamesTheItemAndOnlyChangedFields() async throws {
        let (backend, stub) = backend()
        let editor = try editor(backend)
        let original = try await editor.editableMetadata(userID: D.accountA, itemID: "2").draft
        var edited = original
        edited.title = "New Title"
        edited.tagline = "New tagline"
        try await editor.saveMetadata(userID: D.accountA, itemID: "2", from: original, to: edited)

        let writes = stub.sent.filter { $0.method != "GET" }
        #expect(writes.map(\.route) == ["PUT /library/metadata/2"])
        let write = try #require(writes.first)
        #expect(pairs(write) == ["title.value=New Title", "title.locked=1", "tagline.value=New tagline", "tagline.locked=1"])
        #expect(write.token == "server-token")
        #expect(!stub.sent.contains { $0.path.contains("/library/sections/") })
    }

    @Test func nothingChangedSendsNothing() async throws {
        let (backend, stub) = backend()
        let editor = try editor(backend)
        let original = try await editor.editableMetadata(userID: D.accountA, itemID: "2").draft
        var edited = original
        edited.title = " \(original.title) "
        try await editor.saveMetadata(userID: D.accountA, itemID: "2", from: original, to: edited)
        #expect(stub.sent.allSatisfy { $0.method == "GET" })
    }

    @Test func genresAreADiff() async throws {
        let (backend, stub) = backend()
        let editor = try editor(backend)
        var original = MetadataDraft()
        original.genres = ["A", "B"]
        var edited = original
        edited.genres = ["B", "C"]
        try await editor.saveMetadata(userID: D.accountA, itemID: "2", from: original, to: edited)

        let write = try #require(stub.sent.first { $0.method == "PUT" })
        #expect(write.path == "/library/metadata/2")
        #expect(pairs(write) == ["genre[0].tag.tag=C", "genre[].tag.tag-=A", "genre.locked=1"])
    }

    /// Measured on movie 1 (PMS 1.43.6): `year.value=` answers 500 and the year stays, so the form
    /// asks for a year and a cleared one is never sent.
    @Test func plexRefusesAnEmptyYear() async throws {
        let (backend, stub) = backend()
        let editor = try editor(backend)
        #expect(editor.canClearYear == false)
        var original = MetadataDraft()
        original.year = 1999
        original.overview = "Old"
        var edited = original
        edited.year = nil
        edited.overview = "New"
        try await editor.saveMetadata(userID: D.accountA, itemID: "2", from: original, to: edited)
        let write = try #require(stub.sent.first { $0.method == "PUT" })
        #expect(pairs(write) == ["summary.value=New", "summary.locked=1"])
    }

    @Test func everyFieldGoesUnderPlexsName() async throws {
        let (backend, stub) = backend()
        let editor = try editor(backend)
        let original = MetadataDraft()
        var edited = original
        edited.title = "T"
        edited.originalTitle = "O"
        edited.sortTitle = "S"
        edited.year = 2001
        edited.releaseDate = MetadataDay(iso: "2001-02-03")
        edited.overview = "Sum"
        edited.tagline = "Tag"
        edited.contentRating = "PG"
        try await editor.saveMetadata(userID: D.accountA, itemID: "2", from: original, to: edited)
        let write = try #require(stub.sent.first { $0.method == "PUT" })
        #expect(pairs(write) == [
            "title.value=T", "title.locked=1", "originalTitle.value=O", "originalTitle.locked=1",
            "titleSort.value=S", "titleSort.locked=1", "year.value=2001", "year.locked=1",
            "originallyAvailableAt.value=2001-02-03", "originallyAvailableAt.locked=1",
            "summary.value=Sum", "summary.locked=1", "tagline.value=Tag", "tagline.locked=1",
            "contentRating.value=PG", "contentRating.locked=1",
        ])
    }

    @Test func aWriteDropsTheDetailRead() async throws {
        let (backend, stub) = backend()
        let editor = try editor(backend)
        _ = try await backend.items.getLocalTrailers(userID: D.accountA, itemID: "2")
        _ = try await backend.items.getLocalTrailers(userID: D.accountA, itemID: "2")
        #expect(stub.sent.filter { $0.route == "GET /library/metadata/2" }.count == 1)
        var edited = MetadataDraft()
        edited.title = "New"
        try await editor.saveMetadata(userID: D.accountA, itemID: "2", from: MetadataDraft(), to: edited)
        _ = try await backend.items.getLocalTrailers(userID: D.accountA, itemID: "2")
        #expect(stub.sent.filter { $0.route == "GET /library/metadata/2" }.count == 2)
    }

    @Test func fieldListLeavesOutStudiosAndProviderIDs() async throws {
        let (backend, _) = backend()
        let editor = try editor(backend)
        let editable = try await editor.editableMetadata(userID: D.accountA, itemID: "2")
        #expect(editable.kind == .movie)
        for field in [MetadataField.studios, .tmdbID, .imdbID, .tvdbID] {
            #expect(!editable.fields.contains(field))
        }
        #expect(editable.fields == [.title, .originalTitle, .sortTitle, .year, .releaseDate, .overview,
                                    .tagline, .genres, .contentRating])
        let draft = editable.draft
        #expect(draft.title == "Edited Title")
        #expect(draft.originalTitle == "Original Edited")
        #expect(draft.sortTitle == "Sort Edited")
        #expect(draft.year == 1999)
        #expect(draft.releaseDate?.isoString == "1999-05-04")
        #expect(draft.overview == "Edited summary")
        #expect(draft.tagline == "Edited tagline")
        #expect(draft.genres == ["Drama", "Comedy"])
        #expect(draft.contentRating == "PG-13")
        #expect(draft.studios.isEmpty)
        #expect(editor.canEdit(.movie) && editor.canEdit(.series) && editor.canEdit(.episode))
        #expect(!editor.canEdit(.season) && !editor.canEdit(.video))
        #expect(editor.canIdentify(.movie) && editor.canIdentify(.series) && !editor.canIdentify(.episode))
        #expect(editor.offersImageReplacement == false)
    }

    @Test func identifyReadsManualMatches() async throws {
        let (backend, stub) = backend()
        let editor = try editor(backend)
        let movies = try await editor.identifyCandidates(itemID: "2", kind: .movie, name: "The Matrix", year: 1999)
        let movieAsk = try #require(stub.sent.first { $0.path == "/library/metadata/2/matches" })
        #expect(movieAsk.method == "GET")
        #expect(pairs(movieAsk) == ["manual=1", "title=The Matrix", "year=1999", "agent=tv.plex.agents.movie"])
        #expect(movies.count == 20)
        let first = try #require(movies.first)
        #expect(first.id == "plex://movie/5d776827880197001ec90904")
        #expect(first.name == "The Matrix")
        #expect(first.year == 1999)
        #expect(first.overview?.hasPrefix("A computer hacker") == true)
        #expect(first.imageURL?.scheme == "https")
        #expect(first.imageURL?.host() == "images.plex.tv")

        let shows = try await editor.identifyCandidates(itemID: "3", kind: .series, name: "The Test", year: nil)
        let showAsk = try #require(stub.sent.first { $0.path == "/library/metadata/3/matches" })
        #expect(pairs(showAsk) == ["manual=1", "title=The Test", "agent=tv.plex.agents.series"])
        #expect(shows.first?.id == "plex://show/5df46a38237002001dce338d")
        // A result without a picture keeps its row.
        #expect(shows.count == 20)
        #expect(shows[4].name == "Test Drive (2019)")
        #expect(shows[4].imageURL == nil)
        #expect(!stub.sent.contains { $0.method == "PUT" })
    }

    @Test func applyMatchKeepsTheRatingKey() async throws {
        let (backend, stub) = backend()
        let editor = try editor(backend)
        let match = try #require(try await editor.identifyCandidates(itemID: "2", kind: .movie, name: "The Matrix", year: 1999).first)
        let id = try await editor.applyMatch(match, itemID: "2", replacesImages: false)
        #expect(id == "2")
        let apply = try #require(stub.sent.first { $0.method == "PUT" })
        #expect(apply.path == "/library/metadata/2/match")
        #expect(pairs(apply) == ["guid=plex://movie/5d776827880197001ec90904", "name=The Matrix", "year=1999"])
    }

    @Test func refreshModes() async throws {
        let (backend, stub) = backend()
        let editor = try editor(backend)
        try await editor.refreshMetadata(itemID: "2", mode: .missing)
        try await editor.refreshMetadata(itemID: "2", mode: .replaceAll)
        let sent = stub.sent
        #expect(sent.map(\.route) == ["PUT /library/metadata/2/refresh", "PUT /library/metadata/2/refresh"])
        #expect(pairs(sent[0]).isEmpty)
        #expect(pairs(sent[1]) == ["force=1"])
    }

    @Test func aWriteWithoutAnItemIDSendsNothing() async throws {
        let (backend, stub) = backend()
        let editor = try editor(backend)
        var edited = MetadataDraft()
        edited.title = "New"
        await #expect(throws: (any Error).self) {
            try await editor.saveMetadata(userID: D.accountA, itemID: "", from: MetadataDraft(), to: edited)
        }
        await #expect(throws: (any Error).self) {
            try await editor.refreshMetadata(itemID: "1/../../sections/1/all", mode: .missing)
        }
        #expect(stub.sent.isEmpty)
    }

    // MARK: - Who gets the editor

    @Test func onlyTheOwnersOwnProfileMayEdit() async throws {
        let container = DependencyContainer(keychainService: InMemoryKeychain(), httpClient: RecordingHTTPClient())
        let url = URL(string: "https://plex.example.com:32400")!
        try container.addServer(JellyfinServer(id: D.serverOne, name: "One", internalURL: url, externalURL: nil,
                                               backend: .plex, owned: true))
        try container.addServer(JellyfinServer(id: D.serverTwo, name: "Two", internalURL: url, externalURL: nil,
                                               backend: .plex, owned: false, sourceTitle: "someone"))
        let accountA = PlexAccountRecord.profileAccountID(D.accountA)
        let accountB = PlexAccountRecord.profileAccountID(D.accountB)
        let kidsID = "910148789"
        try container.rememberUser(RememberedUser(id: D.accountA, serverID: D.serverOne, name: "A", imageTag: nil,
                                                  token: "one-a", accountID: accountA))
        try container.rememberUser(RememberedUser(id: kidsID, serverID: D.serverOne, name: "Kids", imageTag: nil,
                                                  token: "one-kids", accountID: accountA))
        try container.rememberUser(RememberedUser(id: D.accountA, serverID: D.serverTwo, name: "A", imageTag: nil,
                                                  token: "two-a", accountID: accountA))
        try container.rememberUser(RememberedUser(id: D.accountB, serverID: D.serverTwo, name: "B", imageTag: nil,
                                                  token: "two-b", accountID: accountB))

        func profile(_ id: String, on serverID: String) -> UserProfile? {
            let client = PlexClient(httpClient: PlexTVStub { _ in .init() }, deviceID: "device-1")
            container.wirePlexHooks(client, serverID: serverID)
            return client.rememberedProfile?(id)
        }

        let owner = try #require(profile(D.accountA, on: D.serverOne))
        #expect(owner.canEditMetadata)
        #expect(owner.canManageLiveTv)
        #expect(owner.permissions?.isAdministrator == true)

        let kids = try #require(profile(kidsID, on: D.serverOne))
        #expect(!kids.canEditMetadata)
        #expect(kids.permissions == nil)
        let friend = try #require(profile(D.accountB, on: D.serverTwo))
        #expect(!friend.canEditMetadata)
        #expect(friend.permissions == nil)
        let ownerElsewhere = try #require(profile(D.accountA, on: D.serverTwo))
        #expect(!ownerElsewhere.canEditMetadata)
        #expect(ownerElsewhere.permissions == nil)
    }
}

/// The editor against the local test server, with the owner's and the friend's tokens (variables
/// as in `PlexLiveServerTests`). Movie 1 only, and every value and lock is put back, also when a
/// check fails. A match is never applied here: Plex cannot undo one (measured).
@Suite("Plex metadata live", .serialized,
       .enabled(if: PlexAccountLiveConfig.current != nil && PlexLiveServer.url != nil))
@MainActor
struct PlexMetadataLiveTests {
    private static let serverID = "c5b5b46d3741cb6dfd0e5aafcbbd95003b2fac6b"
    private static let ownerAccountID = "910126640"
    private static let movie = "1"
    private static let compared = ["title", "titleSort", "originalTitle", "year", "originallyAvailableAt",
                                   "summary", "tagline", "contentRating", "Genre", "Field", "guid"]

    private let config = PlexAccountLiveConfig.current!

    private func backend(token: String) throws -> PlexBackend {
        let client = PlexClient(deviceID: "sodalite-live-" + UUID().uuidString)
        client.baseURL = try #require(PlexLiveServer.url)
        client.accessToken = token
        return PlexBackend(client: client, serverID: Self.serverID)
    }

    @discardableResult
    private func raw(_ method: String, _ path: String, _ query: [URLQueryItem] = []) async throws -> [String: Any] {
        let base = try #require(PlexLiveServer.url)
        var parts = try #require(URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false))
        parts.percentEncodedQueryItems = HTTPClient.percentEncoded(query.isEmpty ? nil : query)
        var request = URLRequest(url: try #require(parts.url))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(config.ownerToken, forHTTPHeaderField: "X-Plex-Token")
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        guard method == "GET" else { return [:] }
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let list = (object?["MediaContainer"] as? [String: Any])?["Metadata"] as? [[String: Any]]
        return try #require(list?.first)
    }

    /// The compared keys of movie 1, as text so two reads compare.
    private func snapshot() async throws -> [String: String] {
        let item = try await raw("GET", "/library/metadata/\(Self.movie)")
        return Dictionary(uniqueKeysWithValues: Self.compared.map { key in
            (key, item[key].map { value in
                (try? JSONSerialization.data(withJSONObject: ["v": value], options: .sortedKeys))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? "\(value)"
            } ?? "absent")
        })
    }

    private func lockedFields() async throws -> Set<String> {
        let item = try await raw("GET", "/library/metadata/\(Self.movie)")
        let fields = item["Field"] as? [[String: Any]] ?? []
        return Set(fields.filter { ($0["locked"] as? Bool) == true }.compactMap { $0["name"] as? String })
    }

    @Test func liveEditRoundTrip() async throws {
        let before = try await snapshot()
        let editor = try #require(try backend(token: config.ownerToken).metadata)
        let original = try await editor.editableMetadata(userID: Self.ownerAccountID, itemID: Self.movie).draft
        let beforeItem = try await raw("GET", "/library/metadata/\(Self.movie)")
        var edited = original
        edited.title = "Sodalite Live Edit"
        edited.tagline = "Sodalite live tagline"

        var failure: Error?
        do {
            try await editor.saveMetadata(userID: Self.ownerAccountID, itemID: Self.movie, from: original, to: edited)
            let read = try await editor.editableMetadata(userID: Self.ownerAccountID, itemID: Self.movie).draft
            #expect(read.title == "Sodalite Live Edit")
            #expect(read.tagline == "Sodalite live tagline")
            let locks = try await lockedFields()
            #expect(locks.isSuperset(of: ["title", "tagline"]))
        } catch {
            failure = error
        }

        // Put back: the old values, and the two locks this test set taken off again.
        try await raw("PUT", "/library/metadata/\(Self.movie)", [
            URLQueryItem(name: "title.value", value: beforeItem["title"] as? String ?? ""),
            URLQueryItem(name: "title.locked", value: "0"),
            URLQueryItem(name: "tagline.value", value: beforeItem["tagline"] as? String ?? ""),
            URLQueryItem(name: "tagline.locked", value: "0"),
        ])
        #expect(try await snapshot() == before)
        if let failure { throw failure }
    }

    @Test func liveFriendCannotEdit() async throws {
        let friendToken = try #require(config.friendToken)
        let account = PlexAccountClient(deviceID: "sodalite-live-" + UUID().uuidString, keyStore: PlexTestKeyStore())
        let shared = try #require(try await account.servers(token: friendToken).first { $0.clientIdentifier == Self.serverID })
        let sharedToken = try #require(shared.accessToken)
        let friend = try #require(try backend(token: sharedToken).metadata)
        let before = try await snapshot()
        let owner = try #require(try backend(token: config.ownerToken).metadata)
        let original = try await owner.editableMetadata(userID: Self.ownerAccountID, itemID: Self.movie).draft
        var edited = original
        edited.title = "Sodalite Friend Edit"

        await #expect(throws: (any Error).self) {
            try await friend.saveMetadata(userID: "friend", itemID: Self.movie, from: original, to: edited)
        }
        let after = try await snapshot()
        if after != before {
            try await raw("PUT", "/library/metadata/\(Self.movie)", [
                URLQueryItem(name: "title.value", value: original.title),
                URLQueryItem(name: "title.locked", value: "0"),
            ])
        }
        #expect(after == before)
    }
}

import Foundation
import Testing
@testable import Sodalite

/// The metadata editor's rules: what counts as a change, what a write sends on each server, and
/// what the form refuses before anything goes out.
@Suite("Metadata editing")
@MainActor
struct MetadataEditingTests {
    // MARK: - Draft

    @Test func spacesBlanksAndDoublesAreNoChange() {
        var original = MetadataDraft()
        original.title = "Heat"
        original.genres = ["Crime", "Drama"]
        var edited = original
        edited.title = "  Heat "
        edited.genres = ["Crime", " ", "drama", "Drama"]
        #expect(edited.changedFields(from: original) == [.genres])
        edited.genres = ["Crime", "Drama", ""]
        #expect(edited.changedFields(from: original).isEmpty)
    }

    @Test func dayReadsTheHeadOfATimestampAndRefusesImpossibleDays() {
        #expect(MetadataDay(iso: "1995-12-15")?.isoString == "1995-12-15")
        #expect(MetadataDay(iso: "2010-07-16T00:00:00.0000000Z")?.isoString == "2010-07-16")
        #expect(MetadataDay(iso: "2024-02-29") != nil)
        #expect(MetadataDay(iso: "2023-02-29") == nil)
        #expect(MetadataDay(iso: "1995-13-01") == nil)
        #expect(MetadataDay(iso: "15.12.1995") == nil)
        #expect(MetadataDay(iso: "") == nil)
    }

    // MARK: - Form

    @Test func formRefusesAnEmptyTitleABadYearAndABadDate() {
        let fields = MetadataField.allCases
        var texts = MetadataEditorModel.texts(from: MetadataDraft())
        texts[.title] = " "
        #expect(MetadataEditorModel.draft(from: texts, over: MetadataDraft(), fields: fields) == .failure(.title))
        texts[.title] = "Heat"
        texts[.year] = "95"
        #expect(MetadataEditorModel.draft(from: texts, over: MetadataDraft(), fields: fields) == .failure(.year))
        texts[.year] = "1995"
        texts[.releaseDate] = "1995-12-15T00:00"
        #expect(MetadataEditorModel.draft(from: texts, over: MetadataDraft(), fields: fields) == .failure(.date))
        texts[.releaseDate] = "1995-12-15"
        texts[.genres] = "Crime, Drama,,crime"
        guard case .success(let draft) = MetadataEditorModel.draft(from: texts, over: MetadataDraft(), fields: fields) else {
            Issue.record("valid form refused")
            return
        }
        #expect(draft.year == 1995)
        #expect(draft.releaseDate?.isoString == "1995-12-15")
        #expect(draft.genres == ["Crime", "Drama"])
    }

    /// A field the server does not list for this kind keeps its value, whatever its text says.
    @Test func formLeavesUnlistedFieldsAlone() {
        var original = MetadataDraft()
        original.title = "Pilot"
        original.genres = ["Drama"]
        var texts = MetadataEditorModel.texts(from: original)
        texts[.genres] = ""
        let draft = try? MetadataEditorModel.draft(from: texts, over: original, fields: [.title, .overview]).get()
        #expect(draft?.genres == ["Drama"])
    }

    /// A name with a comma in it survives a form nobody touched; only typed text is split.
    @Test func untouchedListKeepsNamesWithCommas() {
        var original = MetadataDraft()
        original.title = "Heat"
        original.studios = ["Foo Films, Inc.", "Regency"]
        var texts = MetadataEditorModel.texts(from: original)
        let untouched = try? MetadataEditorModel.draft(from: texts, over: original, fields: MetadataField.allCases).get()
        #expect(untouched?.studios == original.studios)
        #expect(untouched?.changedFields(from: original).isEmpty == true)
        texts[.studios] = "Foo Films, Regency"
        let typed = try? MetadataEditorModel.draft(from: texts, over: original, fields: MetadataField.allCases).get()
        #expect(typed?.studios == ["Foo Films", "Regency"])
    }

    /// On a server that cannot remove a year the form says so instead of saving nothing.
    @Test func emptiedYearIsRefusedWhereTheServerCannotClearIt() {
        var original = MetadataDraft()
        original.title = "Heat"
        original.year = 1995
        var texts = MetadataEditorModel.texts(from: original)
        texts[.year] = ""
        #expect(MetadataEditorModel.draft(from: texts, over: original, fields: MetadataField.allCases,
                                          canClearYear: false) == .failure(.yearRequired))
        #expect((try? MetadataEditorModel.draft(from: texts, over: original, fields: MetadataField.allCases,
                                                canClearYear: true).get())?.year == nil)
    }

    @Test func siloEditsOnlyWhatItCurates() {
        let silo = SiloMetadataService(client: SiloClient())
        #expect(silo.canEdit(.movie) && silo.canEdit(.series) && silo.canEdit(.episode))
        #expect(!silo.canEdit(.video))
        #expect(!silo.canClearYear)
        #expect(JellyfinMetadataService(client: JellyfinClient()).canEdit(.video))
    }

    // MARK: - Jellyfin and Emby

    private static func jellyfinItem() throws -> [String: JSONValue] {
        let json = """
        {"Name":"Heat","OriginalTitle":"Heat","ForcedSortName":null,"ProductionYear":1995,
         "PremiereDate":"1995-12-15T00:00:00.0000000Z","Overview":"A crew.","Taglines":["A Los Angeles crime saga"],
         "Genres":["Crime"],"Studios":[{"Name":"Forward Pass","Id":"s1"},{"Name":"Regency","Id":"s2"}],
         "OfficialRating":"R","ProviderIds":{"Tmdb":"949","imdb":"tt0113277"},"LockedFields":["Cast"],
         "LockData":false,"Type":"Movie","People":[{"Name":"Al Pacino","Id":"p1"}],"RunTimeTicks":102000000000}
        """
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        return try #require(value.objectValue)
    }

    @Test func jellyfinDraftReadsEveryField() throws {
        let draft = JellyfinMetadataMapping.draft(from: try Self.jellyfinItem())
        #expect(draft.title == "Heat")
        #expect(draft.sortTitle == "")
        #expect(draft.year == 1995)
        #expect(draft.releaseDate?.isoString == "1995-12-15")
        #expect(draft.tagline == "A Los Angeles crime saga")
        #expect(draft.studios == ["Forward Pass", "Regency"])
        #expect(draft.tmdbID == "949")
        #expect(draft.imdbID == "tt0113277")
        #expect(draft.tvdbID == "")
    }

    @Test func jellyfinWriteWithoutChangesIsTheItemAsRead() throws {
        let item = try Self.jellyfinItem()
        let draft = JellyfinMetadataMapping.draft(from: item)
        #expect(JellyfinMetadataMapping.applying(draft, over: draft, to: item) == item)
    }

    /// The write replaces only what changed, keeps every field it does not model (cast, runtime),
    /// keeps a studio's id, keeps a provider key in the case the server wrote it, and locks the edit.
    @Test func jellyfinWriteChangesOnlyTheEditedFields() throws {
        let item = try Self.jellyfinItem()
        let original = JellyfinMetadataMapping.draft(from: item)
        var edited = original
        edited.title = "Heat (1995)"
        edited.studios = ["regency", "Warner Bros."]
        edited.imdbID = "tt0113278"
        edited.releaseDate = nil
        let written = JellyfinMetadataMapping.applying(edited, over: original, to: item)

        #expect(written["Name"] == .string("Heat (1995)"))
        #expect(written["PremiereDate"] == .null)
        #expect(written["Studios"] == .array([
            .object(["Name": .string("regency"), "Id": .string("s2")]),
            .object(["Name": .string("Warner Bros.")]),
        ]))
        #expect(written["ProviderIds"] == .object(["Tmdb": .string("949"), "imdb": .string("tt0113278")]))
        #expect(written["LockedFields"] == .array([.string("Cast"), .string("Name"), .string("Studios")]))
        for key in ["People", "RunTimeTicks", "Overview", "Genres", "OfficialRating", "LockData", "Type"] {
            #expect(written[key] == item[key], "\(key)")
        }
    }

    @Test func jellyfinClearedProviderIDIsRemoved() throws {
        let item = try Self.jellyfinItem()
        let original = JellyfinMetadataMapping.draft(from: item)
        var edited = original
        edited.tmdbID = ""
        let written = JellyfinMetadataMapping.applying(edited, over: original, to: item)
        #expect(written["ProviderIds"] == .object(["imdb": .string("tt0113277")]))
        // An id has no lock of its own.
        #expect(written["LockedFields"] == item["LockedFields"])
    }

    @Test func jellyfinSearchAndApplyBodies() throws {
        #expect(JellyfinMetadataMapping.searchPayload(itemID: "i1", name: "Heat", year: 1995) == .object([
            "SearchInfo": .object(["Name": .string("Heat"), "Year": .number(1995), "ProviderIds": .object([:])]),
            "ItemId": .string("i1"),
            "IncludeDisabledProviders": .bool(true),
        ]))
        let results = try JSONDecoder().decode([JSONValue].self, from: Data("""
        [{"Name":"Heat","ProductionYear":1995,"ProviderIds":{"Tmdb":"949"},"SearchProviderName":"TheMovieDb",
          "ImageUrl":"https://image.tmdb.org/t/p/original/a.jpg","Overview":""},
         {"Name":"Heat","PremiereDate":"1986-03-14T00:00:00Z","ProviderIds":{"Imdb":"tt0091183"},"ImageUrl":"file:///etc/passwd"},
         {"Name":"No ids","ProviderIds":{}}]
        """.utf8))
        let matches = JellyfinMetadataMapping.matches(from: results)
        #expect(matches.count == 2)
        #expect(matches[0].year == 1995)
        #expect(matches[0].overview == nil)
        #expect(matches[0].imageURL?.host() == "image.tmdb.org")
        #expect(matches[1].year == 1986)
        #expect(matches[1].imageURL == nil)
        #expect(Set(matches.map(\.id)).count == 2)
        #expect(JellyfinMetadataMapping.applyPayload(matches[0]) == .object([
            "Name": .string("Heat"),
            "ProviderIds": .object(["Tmdb": .string("949")]),
            "ProductionYear": .number(1995),
            "SearchProviderName": .string("TheMovieDb"),
        ]))
    }

    @Test func jellyfinRoutes() {
        #expect(JellyfinMetadataEndpoint.item(userID: "u", itemID: "i").path == "/Users/u/Items/i")
        #expect(JellyfinMetadataEndpoint.item(userID: "u", itemID: "i").queryItems == nil)
        #expect(JellyfinMetadataEndpoint.update(itemID: "i", payload: .null).path == "/Items/i")
        #expect(JellyfinMetadataEndpoint.remoteSearch(type: "Series", payload: .null).path == "/Items/RemoteSearch/Series")
        #expect(JellyfinMetadataEndpoint.applyMatch(itemID: "i", replaceAllImages: false, payload: .null).queryItems
                == [URLQueryItem(name: "ReplaceAllImages", value: "false")])
        let refresh = JellyfinMetadataEndpoint.refresh(itemID: "i", replaceAllMetadata: true)
        #expect(refresh.path == "/Items/i/Refresh")
        #expect(refresh.queryItems?.contains(URLQueryItem(name: "ReplaceAllMetadata", value: "true")) == true)
        #expect(refresh.queryItems?.contains(URLQueryItem(name: "ReplaceAllImages", value: "false")) == true)
    }

    // MARK: - Silo

    @Test func siloPatchSendsOnlyChangesAndAddsTheirLocks() {
        var original = MetadataDraft()
        original.title = "Heat"
        original.year = 1995
        original.genres = ["Crime"]
        var edited = original
        edited.title = "Heat (Director's Cut)"
        edited.genres = ["Crime", "Thriller"]
        edited.releaseDate = MetadataDay(iso: "1995-12-15")
        let body = SiloMetadataMapping.patch(edited, over: original, kind: .movie, currentLocks: [2, 6])
        #expect(body == [
            "title": .string("Heat (Director's Cut)"),
            "genres": .array([.string("Crime"), .string("Thriller")]),
            "release_date": .string("1995-12-15"),
            "locked_fields": .array([.number(2), .number(6), .number(0), .number(13)]),
        ])
    }

    @Test func siloPatchUsesTheKindsDateAndDropsWhatAnEpisodeDoesNotStore() {
        var original = MetadataDraft()
        original.releaseDate = MetadataDay(iso: "2022-02-18")
        var edited = original
        edited.releaseDate = nil
        edited.genres = ["Drama"]
        edited.contentRating = "TV-MA"
        #expect(SiloMetadataMapping.patch(edited, over: original, kind: .episode, currentLocks: []) == [
            "air_date": .null,
            "locked_fields": .array([.number(13)]),
        ])
        #expect(SiloMetadataMapping.patch(edited, over: original, kind: .series, currentLocks: [13, 2, 9])["first_air_date"] == .null)
        // Every lock was already there, so the list does not go out.
        #expect(SiloMetadataMapping.patch(edited, over: original, kind: .series, currentLocks: [13, 2, 9])["locked_fields"] == nil)
    }

    /// Silo reads a null year as "keep" and stores 0 as an edit, so a cleared year sends nothing.
    @Test func siloClearedYearHasNoWrite() {
        var original = MetadataDraft()
        original.year = 1995
        var edited = original
        edited.year = nil
        #expect(SiloMetadataMapping.patch(edited, over: original, kind: .movie, currentLocks: []).isEmpty)
    }

    @Test func siloMatchesNeedATitleAndAnID() {
        let candidates = [
            SiloMatchCandidateDTO(title: "Heat", year: 1995, overview: "", imageUrl: "https://img/a.jpg",
                                  providerIds: ["tmdb": "949", "imdb": "tt0113277"], sources: ["tmdb"]),
            SiloMatchCandidateDTO(title: "Heat", year: 0, overview: nil, imageUrl: "not a url",
                                  providerIds: ["tmdb": ""], sources: nil),
            SiloMatchCandidateDTO(title: nil, year: 1986, overview: nil, imageUrl: nil, providerIds: ["tmdb": "1"], sources: nil),
        ]
        let matches = SiloMetadataMapping.matches(from: candidates)
        #expect(matches.count == 1)
        #expect(matches[0].providerIDs == ["tmdb": "949", "imdb": "tt0113277"])
        #expect(matches[0].overview == nil)
        #expect(matches[0].source == "tmdb")
    }

    @Test func siloEditRightNeedsThePrimaryProfileOfACuratingAccount() throws {
        func profile(primary: Bool, role: String, permissions: [String]) throws -> Bool {
            let account = try JSONDecoder().decode(SiloAccountDTO.self, from: Data(
                #"{"id":"a","role":"\#(role)","permissions":\#(permissions)}"#.utf8))
            let dto = try JSONDecoder().decode(SiloProfileDTO.self, from: Data(
                #"{"id":"p","name":"P","isPrimary":\#(primary)}"#.utf8))
            return dto.toProfile(serverID: "s", account: account).canEditMetadata
        }
        #expect(try profile(primary: true, role: "admin", permissions: []))
        #expect(try profile(primary: true, role: "user", permissions: ["metadata_curation"]))
        #expect(try !profile(primary: false, role: "admin", permissions: []))
        #expect(try !profile(primary: true, role: "user", permissions: ["marker_edit"]))
    }

    // MARK: - Identify

    @Test func identifyOpensWithANameOnlySearch() async {
        let backend = IdentifySearchRecorder()
        let model = MetadataEditorModel(itemID: "1", kind: .movie, displayTitle: "The Jungle Book_t01",
                                        backend: backend, userID: "u")
        await model.load()
        #expect(model.searchYear.isEmpty)

        await model.openIdentify()
        #expect(model.page == .identify)
        #expect(backend.searches.count == 1)
        #expect(backend.searches.first?.name == "The Jungle Book")
        #expect(backend.searches.first?.year == nil)
        #expect(model.matches?.count == 1)

        model.page = .fields
        await model.openIdentify()
        #expect(backend.searches.count == 1, "a second visit keeps the results it has")
    }
}

/// Answers one match per search and records what was asked.
@MainActor
private final class IdentifySearchRecorder: MetadataBackend {
    private(set) var searches: [(name: String, year: Int?)] = []

    func editableMetadata(userID: String, itemID: String) async throws -> EditableMetadata {
        var draft = MetadataDraft()
        draft.title = "The Jungle Book"
        draft.year = 1994
        return EditableMetadata(itemID: itemID, kind: .movie, draft: draft, fields: [.title, .year])
    }

    func saveMetadata(userID: String, itemID: String, from original: MetadataDraft, to edited: MetadataDraft) async throws {}
    func canEdit(_ kind: MediaKind) -> Bool { true }
    var canClearYear: Bool { true }
    var offersImageReplacement: Bool { true }
    func canIdentify(_ kind: MediaKind) -> Bool { true }

    func identifyCandidates(itemID: String, kind: MediaKind, name: String, year: Int?) async throws -> [MetadataMatch] {
        searches.append((name, year))
        return [MetadataMatch(id: "m", name: name, year: 1967, overview: nil, imageURL: nil, source: nil, providerIDs: [:])]
    }

    func applyMatch(_ match: MetadataMatch, itemID: String, replacesImages: Bool) async throws -> String { itemID }
    func refreshMetadata(itemID: String, mode: MetadataRefreshMode) async throws {}
}

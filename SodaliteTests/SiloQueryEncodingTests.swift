import Foundation
import Testing
@testable import Sodalite

/// What Silo receives for each catalog query a screen builds. Silo answers a parameter it does
/// not declare with 422, so `noUndeclaredParameters` checks every request against the names in
/// `Fixtures/Silo/openapi-params.json` (written by `Scripts/silo-openapi-params.py` from Silo's
/// contract).
@Suite("Silo query encoding")
@MainActor
struct SiloQueryEncodingTests {
    private static func body(_ query: MediaQuery) throws -> NSDictionary {
        let encoded = SiloQueryEncoding.encode(query)
        let data = try SiloClient.encoder.encode(encoded.body)
        return try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    private static func expectBody(_ query: MediaQuery, _ expected: [String: Any],
                                   sourceLocation: SourceLocation = #_sourceLocation) throws {
        let actual = try body(query)
        #expect(actual == expected as NSDictionary, "\(actual)", sourceLocation: sourceLocation)
    }

    @Test func libraryGridFirstAndNextPage() throws {
        var grid = MediaQuery(parent: "1", kinds: [.movie], sort: [.title], direction: .ascending,
                              page: .cursor(nil, limit: 100), fields: .row)
        try Self.expectBody(grid, ["library_id": "1", "type": "movie", "sort": "title", "order": "asc", "limit": 100])
        #expect(SiloQueryEncoding.encode(grid).imageSize == "medium")
        #expect(SiloQueryEncoding.catalogQueryRequest(SiloQueryEncoding.encode(grid)).query == [
            URLQueryItem(name: "image_size", value: "medium"),
            URLQueryItem(name: "backdrop_width", value: "1920"),
        ])
        #expect(SiloQueryEncoding.encode(grid).dropped.isEmpty)

        grid.page = .cursor("c2", limit: 100)
        try Self.expectBody(grid, ["library_id": "1", "type": "movie", "sort": "title", "order": "asc",
                                   "limit": 100, "cursor": "c2"])
    }

    @Test func genreTileIsARule() throws {
        let tile = MediaQuery(parent: "1", kinds: [.movie], sort: [.title], direction: .ascending,
                              page: .cursor(nil, limit: 50), genres: ["Drama"], fields: .row)
        try Self.expectBody(tile, [
            "library_id": "1", "type": "movie", "sort": "title", "order": "asc", "limit": 50,
            "groups": [["match": "any", "rules": [["field": "genre", "op": "is", "value": "Drama"]]]],
        ])
    }

    @Test func studioTileIsARule() throws {
        let tile = MediaQuery(kinds: [.series], sort: [.dateAdded], direction: .descending,
                              page: .cursor(nil, limit: 50), studioNames: ["Gamma TV", "Beta Studios"], fields: .row)
        try Self.expectBody(tile, [
            "type": "series", "sort": "added_at", "order": "desc", "limit": 50,
            "groups": [["match": "any", "rules": [
                ["field": "studio", "op": "is", "value": "Gamma TV"],
                ["field": "studio", "op": "is", "value": "Beta Studios"],
            ]]],
        ])
    }

    @Test func favoritesAreARuleOverMoviesAndShows() throws {
        let favorites = MediaQuery(kinds: [.movie, .series], sort: [.title], direction: .ascending,
                                   page: .cursor(nil, limit: 50), favoriteOnly: true, fields: .row)
        try Self.expectBody(favorites, [
            "type": "video", "sort": "title", "order": "asc", "limit": 50,
            "groups": [["match": "all", "rules": [["field": "favorited", "op": "is", "value": true]]]],
        ])
    }

    @Test func searchSendsQ() throws {
        let search = MediaQuery(kinds: [.movie, .series], sort: [.title], direction: .ascending,
                                page: .first(30), search: "test", fields: .row)
        try Self.expectBody(search, ["q": "test", "type": "video", "sort": "title", "order": "asc", "limit": 30])
    }

    @Test func personCreditsUseThePersonSource() throws {
        let credits = MediaQuery(kinds: [.movie], sort: [.premiereDate], direction: .descending,
                                 page: .first(24), personIDs: ["7"], isMissing: nil, fields: .row)
        try Self.expectBody(credits, ["source": "person", "person_id": "7", "type": "movie",
                                      "sort": "release_date", "order": "desc", "limit": 24])
    }

    @Test func watchStatesAreRules() throws {
        let unwatched = MediaQuery(parent: "2", kinds: [.series], page: .cursor(nil, limit: 50),
                                   states: [.unplayed], fields: .row)
        try Self.expectBody(unwatched, [
            "library_id": "2", "type": "series", "limit": 50,
            "groups": [["match": "all", "rules": [["field": "watched", "op": "is", "value": false]]]],
        ])
    }

    @Test func whatSiloCannotExpressIsDroppedAndNamed() throws {
        var query = MediaQuery(parent: "1", kinds: [.movie], sort: [.premiereDate, .title], direction: .ascending,
                               page: .cursor(nil, limit: 500), fields: .detail)
        query.tags = ["noir"]
        query.hasTrailer = true
        query.recursive = false
        let encoded = SiloQueryEncoding.encode(query)
        #expect(encoded.dropped == ["hasTrailer", "recursive", "sort tie-break", "tags"])
        #expect(encoded.imageSize == "large")
        #expect(SiloQueryEncoding.catalogQueryRequest(encoded).query == [URLQueryItem(name: "image_size", value: "large")])
        // Silo's ceiling for a page is 100.
        try Self.expectBody(query, ["library_id": "1", "type": "movie", "sort": "release_date", "order": "asc", "limit": 100])
    }

    @Test func searchOverEpisodesTooPicksItsScope() throws {
        let search = MediaQuery(kinds: [.movie, .series, .episode], page: .first(30), search: "heat", fields: .row)
        #expect(SiloQueryEncoding.encode(search, videoWithEpisodes: true).body.type == "video_with_episodes")
        #expect(SiloQueryEncoding.encode(search, videoWithEpisodes: true).dropped.isEmpty)
        // Without the scope Silo cannot search episodes next to titles, so the titles are searched.
        let fallback = SiloQueryEncoding.encode(search, videoWithEpisodes: false)
        #expect(fallback.body.type == "video")
        #expect(fallback.dropped == ["episodes"])
        #expect(SiloQueryEncoding.needsSearchCapabilities(search))
        // Outside a search the mix stays unscoped; the service keeps only the asked kinds.
        var browse = search
        browse.search = nil
        #expect(SiloQueryEncoding.encode(browse, videoWithEpisodes: true).body.type == nil)
        #expect(!SiloQueryEncoding.needsSearchCapabilities(browse))
    }

    @Test func boxSetIDsCarryTheirLibrary() {
        let id = SiloBoxSetID(id: "01J9Z8", libraryID: "12")
        #expect(SiloBoxSetID(id.encoded) == id)
        #expect(SiloBoxSetID("movie-tmdb-603") == nil)
        #expect(SiloBoxSetID("1") == nil)
        let request = SiloQueryEncoding.boxSetRequest(id)
        #expect(request.path == "catalog/box-sets/01J9Z8")
        #expect(request.query.contains(URLQueryItem(name: "library_id", value: "12")))
    }

    @Test func aKindSiloDoesNotHaveAnswersNothing() {
        #expect(SiloQueryEncoding.encode(MediaQuery(kinds: [.boxSet], fields: .row)).unanswerable)
        #expect(SiloQueryEncoding.encode(MediaQuery(kinds: [.musicAlbum], fields: .row)).unanswerable)
        #expect(!SiloQueryEncoding.encode(MediaQuery(kinds: [.movie, .series, .boxSet], fields: .row)).unanswerable)
        #expect(!SiloQueryEncoding.encode(MediaQuery(fields: .row)).unanswerable)
    }

    // MARK: Against the contract

    nonisolated struct DeclaredOperation: Decodable {
        let method: String
        let path: String
        let query: [String]
        let body: [String]
        let requiredQuery: [String]
        let requiredBody: [String]
    }

    private static func declared() throws -> [String: DeclaredOperation] {
        try JSONDecoder().decode([String: DeclaredOperation].self, from: SiloItemMappingTests.data("openapi-params"))
    }

    /// Every request the Silo catalog services build, with the operation it calls.
    private static func everyRequest() -> [(operation: String, request: SiloRequest)] {
        var full = MediaQuery(parent: "1", kinds: [.movie, .series], sort: [.dateAdded], direction: .descending,
                              page: .cursor("c", limit: 40), search: "heat", genres: ["Drama"],
                              studioNames: ["A"], favoriteOnly: true, states: [.played, .resumable],
                              personIDs: ["7"], premieredBefore: .now, premieredAfter: .distantPast, fields: .detail)
        full.genreIDs = ["Crime"]
        full.studioIDs = ["B"]
        full.officialRatings = ["R"]
        full.years = [1995]
        full.isHD = true
        full.is4K = true
        full.audioLanguages = ["en"]
        full.subtitleLanguages = ["de"]
        return [
            ("listUserLibraries", SiloQueryEncoding.librariesRequest()),
            ("queryCatalogItems", SiloQueryEncoding.catalogQueryRequest(SiloQueryEncoding.encode(full))),
            ("queryCatalogItems", SiloQueryEncoding.catalogQueryRequest(SiloQueryEncoding.encode(MediaQuery(fields: .row)))),
            ("getCatalogItem", SiloQueryEncoding.itemRequest(id: "movie:heat-1995")),
            ("listSeriesSeasons", SiloQueryEncoding.seasonsRequest(seriesID: "series-tvdb-1")),
            ("listCatalogItemEpisodes", SiloQueryEncoding.episodesRequest(seasonID: "season-tvdb-1-1")),
            ("listSimilar", SiloQueryEncoding.similarRequest(itemID: "movie:heat-1995", limit: 80)),
            ("getCatalogItemBoxSet", SiloQueryEncoding.boxSetOfItemRequest(itemID: "movie:heat-1995")),
            ("getCatalogBoxSet", SiloQueryEncoding.boxSetRequest(SiloBoxSetID(id: "3", libraryID: "12"))),
            ("getCatalogSearchCapabilities", SiloQueryEncoding.searchCapabilitiesRequest()),
            ("listPeople", SiloQueryEncoding.peopleRequest(name: "Pacino", limit: 500)),
            ("getCatalogFilters", SiloQueryEncoding.filtersRequest(MediaQuery(parent: "1", kinds: [.movie], fields: .minimal))),
            ("listHomeSections", SiloHomeEncoding.sectionsRequest()),
            ("listCatalogItems", SiloHomeEncoding.latestRequest(parentID: "1", kinds: [.movie], limit: 500)!),
            ("listCatalogItems", SiloHomeEncoding.latestRequest(parentID: nil, kinds: nil, limit: 16)!),
            ("listCatalogItems", SiloHomeEncoding.latestRequest(parentID: "2", kinds: nil, limit: 24, libraryType: .tvshows)!),
            ("getCalendar", SiloHomeEncoding.calendarRequest(now: .now, timeZone: .current)),
            ("addFavorite", SiloUserStateEncoding.favoriteRequest(itemID: "movie:heat-1995", isFavorite: true)),
            ("deleteFavorite", SiloUserStateEncoding.favoriteRequest(itemID: "movie:heat-1995", isFavorite: false)),
            ("markWatched", SiloUserStateEncoding.watchedRequest(itemID: "movie:heat-1995", isPlayed: true)),
            ("unmarkWatched", SiloUserStateEncoding.watchedRequest(itemID: "movie:heat-1995", isPlayed: false)),
            ("setRating", SiloUserStateEncoding.ratingRequest(itemID: "movie:heat-1995", rating: 7.4)),
            ("deleteRating", SiloUserStateEncoding.ratingRequest(itemID: "movie:heat-1995", rating: nil)),
            ("clearResumePosition", SiloUserStateEncoding.clearPositionRequest(itemID: "episode-1")),
            ("dismissHomeItem", SiloUserStateEncoding.dropRequest(seriesID: "series:severance", dropped: true)),
            ("undismissHomeItem", SiloUserStateEncoding.dropRequest(seriesID: "series:severance", dropped: false)),
            ("getWatchState", SiloPlaybackEncoding.watchRequest(itemID: "movie:heat-1995")),
            ("getPlaybackCapabilities", SiloPlaybackEncoding.capabilitiesRequest()),
            ("startPlayback", SiloPlaybackEncoding.startRequest(Self.startBody, profile: Self.profile)),
            ("updatePlaybackProgress", SiloPlaybackEncoding.progressRequest(
                sessionID: "s1", SiloProgressBody(installationId: "i", sequence: 1, position: 2, isPaused: false),
                profile: Self.profile)),
            ("stopPlayback", SiloPlaybackEncoding.stopRequest(
                sessionID: "s1", SiloStopBody(installationId: "i", stopId: "x", sequence: 2, position: 3, isPaused: true),
                profile: Self.profile)),
            ("stopPlayback", SiloPlaybackEncoding.stopRequest(
                sessionID: "s1", SiloStopBody(installationId: "i", stopId: "x", sequence: nil, position: nil, isPaused: nil),
                profile: Self.profile)),
            ("getWatchTrickplay", SiloPlaybackEncoding.trickplayRequest(itemID: "movie:heat-1995", fileID: "1")),
            ("getItemMarkers", SiloPlaybackEncoding.markersRequest(itemID: "episode-1")),
            ("listStoredSubtitles", SiloSubtitleEncoding.storedListRequest(fileID: "1")),
            ("searchSubtitles", SiloSubtitleEncoding.searchRequest(
                SiloSubtitleSearchBody(mediaFileId: "1", languages: ["en"]))),
            ("downloadSubtitle", SiloSubtitleEncoding.downloadRequest(
                SiloSubtitleDownloadBody(mediaFileId: "1", provider: "p", subtitleId: "s", language: "en",
                                         releaseName: "r", score: 1, hearingImpaired: false))),
            ("getViewerSubtitleMetadata", SiloSubtitleEncoding.metadataRequest(storedID: "7")),
            ("deleteStoredSubtitle", SiloSubtitleEncoding.deleteRequest(storedID: "7", etag: "\"1\"")),
            ("getThemeSongsCapability", SiloThemeEncoding.capabilityRequest()),
            ("createThemeSongPlayback", SiloThemeEncoding.playbackRequest(itemID: "movie:heat-1995", themeID: "t1")),
            ("getDownloadCapability", SiloDownloadEncoding.capabilityRequest(profile: Self.profile)),
            ("createDownloads", SiloDownloadEncoding.createRequest(Self.downloadBody, profile: Self.profile)),
            ("createDownloads", SiloDownloadEncoding.createRequest(
                SiloDownloadCreateBody(item: MediaItem(id: "m", name: "m", kind: .movie), quality: "original",
                                       versionID: nil, capabilities: .aetherEngine()), profile: Self.profile)),
            ("listDownloads", SiloDownloadEncoding.listRequest(cursor: nil, profile: Self.profile)),
            ("listDownloads", SiloDownloadEncoding.listRequest(cursor: "c", profile: Self.profile)),
            ("reportDownloadStatus", SiloDownloadEncoding.statusRequest(
                id: "d1", SiloDownloadStatusBody(status: "completed", updatedAt: .now, revision: 1), profile: Self.profile)),
            ("deleteDownload", SiloDownloadEncoding.deleteRequest(id: "d1", profile: Self.profile)),
            ("getDownloadManifest", SiloDownloadEncoding.manifestRequest(id: "d1", profile: Self.profile)),
            ("prepareDownloadAgain", SiloDownloadEncoding.prepareRequest(id: "d1", profile: Self.profile)),
            ("getDownloadSubtitle", SiloDownloadEncoding.assetRequest(path: "downloads/d1/subtitles/external:0", profile: Self.profile)),
            ("getDownloadArtwork", SiloDownloadEncoding.assetRequest(path: "downloads/d1/artwork/poster", profile: Self.profile)),
            ("syncProgress", SiloDownloadEncoding.syncProgressRequest(
                SiloProgressSyncBody(items: [SiloProgressSyncItem(mediaItemId: "m", positionMs: 1, durationMs: 2, updatedAt: .now)]),
                profile: Self.profile)),
            ("updateAdminItemMetadata", SiloMetadataRequests.update(id: "movie-tmdb-949", body: SiloMetadataMapping.patch(
                Self.editedDraft, over: MetadataDraft(), kind: .movie, currentLocks: [6]))),
            ("searchAdminItemMatches", SiloMetadataRequests.search(id: "movie-tmdb-949", title: "Heat", year: 1995)),
            ("searchAdminItemMatches", SiloMetadataRequests.search(id: "movie-tmdb-949", title: "Heat", year: nil)),
            ("applyAdminItemMatch", SiloMetadataRequests.apply(id: "local-1", providerIDs: ["tmdb": "949"])),
            ("refreshAdminItemMetadata", SiloMetadataRequests.refresh(id: "movie-tmdb-949", mode: .missing)),
            ("refreshAdminItemMetadata", SiloMetadataRequests.refresh(id: "movie-tmdb-949", mode: .replaceAll)),
        ]
    }

    /// Every field changed, so the update above sends every member the editor can write.
    private static let editedDraft: MetadataDraft = {
        var draft = MetadataDraft()
        draft.title = "Heat"
        draft.originalTitle = "Heat"
        draft.sortTitle = "Heat"
        draft.year = 1995
        draft.releaseDate = MetadataDay(iso: "1995-12-15")
        draft.overview = "A crew."
        draft.tagline = "A Los Angeles crime saga"
        draft.genres = ["Crime"]
        draft.studios = ["Forward Pass"]
        draft.contentRating = "R"
        draft.tmdbID = "949"
        draft.imdbID = "tt0113277"
        draft.tvdbID = "1"
        return draft
    }()

    private static let profile = SiloProfileBinding(id: "p1", token: nil)

    /// An episode with a picked version, the widest create body the backend sends.
    private static var downloadBody: SiloDownloadCreateBody {
        SiloDownloadCreateBody(item: MediaItem(id: "ep", name: "e", kind: .episode, seriesId: "sr"), quality: "5mbps",
                               versionID: "7", capabilities: .aetherEngine())
    }

    /// Every optional field set, so the check covers the widest body the service sends.
    private static var startBody: SiloStartBody {
        SiloStartBody(
            installationID: "i", fileID: "1", profileID: "p1", attemptID: "a",
            options: RouteOpenOptions(startPosition: .seconds(3), audioTrack: 1, subtitleTrack: nil, quality: .mbps10),
            subtitleTrackID: "file:1:subtitle:0", capabilities: .aetherEngine())
    }

    @Test func noUndeclaredParameters() throws {
        let contract = try Self.declared()
        for (operation, request) in Self.everyRequest() {
            let declared = try #require(contract[operation], "\(operation) is not in openapi-params.json")
            #expect(request.method.rawValue == declared.method, "\(operation)")
            #expect(Self.matches(request.path, template: declared.path), "\(operation): \(request.path)")
            let sent = Set(request.query.map(\.name))
            #expect(sent.isSubset(of: declared.query), "\(operation) sends \(sent.subtracting(declared.query))")
            if let body = request.body {
                let data = try SiloClient.encoder.encode(AnyEncodableBody(body))
                let keys = Set(try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]).keys)
                #expect(keys.isSubset(of: declared.body), "\(operation) sends \(keys.subtracting(declared.body))")
            }
            #expect(request.scope == .profile, "\(operation)")
        }
    }

    /// The other half of the contract: what an operation needs is always sent.
    @Test func requiredParametersSent() throws {
        let contract = try Self.declared()
        for (operation, request) in Self.everyRequest() {
            let declared = try #require(contract[operation])
            let sent = Set(request.query.map(\.name))
            #expect(Set(declared.requiredQuery).isSubset(of: sent), "\(operation) misses \(Set(declared.requiredQuery).subtracting(sent))")
            if !declared.requiredBody.isEmpty {
                let body = try #require(request.body, "\(operation) sends no body")
                let data = try SiloClient.encoder.encode(AnyEncodableBody(body))
                let keys = Set(try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]).keys)
                #expect(Set(declared.requiredBody).isSubset(of: keys), "\(operation)")
            }
        }
        // Every operation the services call is in the generated list. The download file goes out
        // through the background session, not the client; `SiloDownloadTests` checks its path and headers.
        #expect(Set(Self.everyRequest().map(\.operation)).union(["downloadFile"]) == Set(contract.keys))
        #expect(contract["downloadFile"]?.query.isEmpty == true)
    }

    @Test func limitsStayInsideTheirRanges() {
        #expect(SiloQueryEncoding.similarRequest(itemID: "x", limit: 80).query.contains(URLQueryItem(name: "limit", value: "50")))
        #expect(SiloQueryEncoding.peopleRequest(name: "x", limit: 500).query.contains(URLQueryItem(name: "limit", value: "100")))
        #expect(SiloQueryEncoding.itemRequest(id: "x").query == [URLQueryItem(name: "image_size", value: "large")])
        #expect(SiloQueryEncoding.seasonsRequest(seriesID: "x").query == [URLQueryItem(name: "image_size", value: "medium")])
    }

    private static func matches(_ path: String, template: String) -> Bool {
        let sent = path.split(separator: "/", omittingEmptySubsequences: false)
        let wanted = template.split(separator: "/", omittingEmptySubsequences: false)
        guard sent.count == wanted.count else { return false }
        return zip(sent, wanted).allSatisfy { $1.hasPrefix("{") || $0 == $1 }
    }

    private struct AnyEncodableBody: Encodable {
        let wrapped: any Encodable
        init(_ wrapped: any Encodable) { self.wrapped = wrapped }
        func encode(to encoder: Encoder) throws { try wrapped.encode(to: encoder) }
    }
}

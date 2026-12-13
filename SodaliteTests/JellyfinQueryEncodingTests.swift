import Foundation
import Testing
@testable import Sodalite

/// Sorts, state filters and library types are app enums now; `JellyfinQueryEncoding` turns them
/// into Jellyfin's strings. The expected values below were recorded from the build before the
/// change (string-typed `ItemQuery`), so every request URL has to stay byte for byte the same.
@MainActor
struct JellyfinQueryEncodingTests {
    private static let rowFields = "ImageTags,BackdropImageTags,ParentBackdropImageTags,SeriesPrimaryImageTag,Width,Height,DateCreated,SortName,ProviderIds,PrimaryImageAspectRatio"
    private static let detailFields = "Overview,Genres,People,Studios,MediaStreams,MediaSources,CommunityRating,CriticRating,OfficialRating,ImageTags,BackdropImageTags,ParentBackdropImageTags,SeriesPrimaryImageTag,ProviderIds,Chapters,LocalTrailerCount,SpecialFeatureCount,RemoteTrailers,Trickplay,PrimaryImageAspectRatio"
    private static let heroFields = rowFields + ",Overview,Genres,OfficialRating,ProductionYear"
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static func wire(_ query: MediaQuery, dropping: Set<String> = []) -> [String] {
        (JellyfinEndpoint.items(userID: "u", query: ItemQuery(query)).queryItems ?? [])
            .filter { !dropping.contains($0.name) }
            .map { "\($0.name)=\($0.value ?? "<nil>")" }
    }

    final class Recorder: LibraryBackend, @unchecked Sendable {
        var queries: [MediaQuery] = []
        func getItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
            queries.append(query)
            return .init(items: [], total: 0)
        }
        func getLibraries(userID: String) async throws -> [MediaLibrary] { [] }
        func getLatestMedia(userID: String, parentID: String?, kinds: [MediaKind]?, limit: Int) async throws -> [MediaItem] { [] }
        func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> Page<MediaItem> { .init(items: [], total: 0) }
        func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> Page<MediaItem> { .init(items: [], total: 0) }
        func getGenres(userID: String) async throws -> [NamedItem] { [] }
    }

    // MARK: - Encoder

    @Test func sortTitleEncodesAsSortName() {
        #expect(JellyfinQueryEncoding.sortBy([.title]) == "SortName")
    }

    @Test func episodeOrderEncodesAsThreeKeys() {
        #expect(LibrarySortKey.episodeOrder.itemSort == [.seriesTitle, .parentIndex, .index])
        #expect(JellyfinQueryEncoding.sortBy(LibrarySortKey.episodeOrder.itemSort) == "SeriesSortName,ParentIndexNumber,IndexNumber")
    }

    @Test func combinedSortsJoinInOrder() {
        #expect(JellyfinQueryEncoding.sortBy([.premiereDate, .productionYear, .title]) == "PremiereDate,ProductionYear,SortName")
        #expect(JellyfinQueryEncoding.sortBy([.premiereDate, .title]) == "PremiereDate,SortName")
        #expect(JellyfinQueryEncoding.sortBy([.parentIndex, .index]) == "ParentIndexNumber,IndexNumber")
    }

    @Test func everySortKeyHasTodaysField() {
        let expected: [ItemSortKey: String] = [
            .title: "SortName", .seriesTitle: "SeriesSortName", .random: "Random",
            .premiereDate: "PremiereDate", .productionYear: "ProductionYear", .dateAdded: "DateCreated",
            .datePlayed: "DatePlayed", .communityRating: "CommunityRating", .runtime: "Runtime",
            .playCount: "PlayCount", .lastContentAdded: "DateLastContentAdded",
            .parentIndex: "ParentIndexNumber", .index: "IndexNumber"
        ]
        for (key, field) in expected {
            #expect(JellyfinQueryEncoding.sortBy([key]) == field)
        }
    }

    @Test func datePlayedDescending() {
        var query = MediaQuery(fields: .minimal)
        query.sort = [.datePlayed]
        query.direction = .descending
        #expect(Self.wire(query) == ["SortBy=DatePlayed", "SortOrder=Descending", "Fields=", "Recursive=true", "CollapseBoxSetItems=false"])
        #expect(JellyfinQueryEncoding.sortOrder(.ascending) == "Ascending")
    }

    @Test func randomHasNoOrder() {
        var query = MediaQuery(fields: .minimal)
        query.sort = [.random]
        #expect(JellyfinQueryEncoding.sortOrder(nil) == nil)
        #expect(Self.wire(query) == ["SortBy=Random", "Fields=", "Recursive=true", "CollapseBoxSetItems=false"])
    }

    @Test func noSortSendsNoSortParameters() {
        #expect(Self.wire(MediaQuery(fields: .minimal)) == ["Fields=", "Recursive=true", "CollapseBoxSetItems=false"])
    }

    @Test func stateFiltersKeepTodaysOrder() {
        #expect(JellyfinQueryEncoding.filters([]) == nil)
        #expect(JellyfinQueryEncoding.filters([.played]) == "IsPlayed")
        #expect(JellyfinQueryEncoding.filters([.unplayed]) == "IsUnplayed")
        #expect(JellyfinQueryEncoding.filters([.favorite]) == "IsFavorite")
        #expect(JellyfinQueryEncoding.filters([.resumable]) == "IsResumable")
        #expect(JellyfinQueryEncoding.filters([.resumable, .favorite, .unplayed]) == "IsUnplayed,IsFavorite,IsResumable")
        #expect(JellyfinQueryEncoding.filters([.resumable, .favorite, .played]) == "IsPlayed,IsFavorite,IsResumable")
    }

    @Test func filterValuesKeepTheirWireStrings() {
        #expect(JellyfinQueryEncoding.videoTypes([.iso, .bluRay, .dvd, .hd, .uhd]) == "Dvd,BluRay,Iso")
        #expect(JellyfinQueryEncoding.videoTypes([.sd, .threeD]) == nil)
        #expect(JellyfinQueryEncoding.seriesStatus([.unreleased, .ended, .continuing]) == "Continuing,Ended,Unreleased")
        #expect(JellyfinQueryEncoding.seriesStatus([]) == nil)
    }

    /// Captured from `LibrarySort.applied` before the change; non-title keys carry SortName as the tiebreaker.
    @Test func everyLibrarySortKeyEncodesAsBefore() {
        let expected: [LibrarySortKey: String] = [
            .title: "SortName",
            .releaseDate: "PremiereDate,SortName",
            .dateAdded: "DateCreated,SortName",
            .rating: "CommunityRating,SortName",
            .runtime: "Runtime,SortName",
            .lastEpisodeAdded: "DateLastContentAdded,SortName",
            .episodeOrder: "SeriesSortName,ParentIndexNumber,IndexNumber,SortName"
        ]
        #expect(Set(expected.keys) == Set(LibrarySortKey.allCases))
        for key in LibrarySortKey.allCases {
            for descending in [false, true] {
                let query = LibrarySort(key: key, descending: descending).applied(to: MediaQuery(fields: .minimal))
                #expect(Self.wire(query) == [
                    "SortBy=\(expected[key] ?? "?")", "SortOrder=\(descending ? "Descending" : "Ascending")",
                    "Fields=", "Recursive=true", "CollapseBoxSetItems=false"
                ], "\(key)")
            }
        }
    }

    @Test func collectionTypesRoundTrip() {
        let expected: [String: LibraryType] = [
            "movies": .movies, "tvshows": .tvshows, "music": .music, "books": .books,
            "homevideos": .homevideos, "boxsets": .boxsets, "playlists": .playlists, "mixed": .mixed
        ]
        for (raw, type) in expected {
            #expect(LibraryType(jellyfinCollectionType: raw) == type)
            #expect(type.jellyfinCollectionType == raw)
        }
        #expect(LibraryType(jellyfinCollectionType: "livetv") == nil)
        #expect(LibraryType.unknown.jellyfinCollectionType == nil)
        let library = MediaLibrary(id: "l", name: "L", collectionType: "folders")
        #expect(library.type == .unknown)
    }

    // MARK: - Persisted values

    /// Stored sorts hold the app's own key names, never Jellyfin's, so a value written before the
    /// change reads back as the same choice.
    @Test func storedLibrarySortsStillLoad() {
        #expect(LibrarySort(storedValue: "rating:desc") == LibrarySort(key: .rating, descending: true))
        #expect(LibrarySort(storedValue: "episodeOrder:asc") == LibrarySort(key: .episodeOrder, descending: false))
        #expect(LibrarySort(storedValue: "lastEpisodeAdded") == LibrarySort(key: .lastEpisodeAdded, descending: true))
        #expect(LibrarySort(key: .releaseDate, descending: false).storageValue == "releaseDate:asc")
    }

    /// `HomeRowConfig` keeps the server's raw collection type in storage.
    @Test func homeRowConfigKeepsTheRawCollectionType() throws {
        let stored = #"{"type":"libraryLatest","isEnabled":true,"sortOrder":3,"libraryID":"l1","libraryName":"Kids","collectionType":"tvshows"}"#
        let config = try JSONDecoder().decode(HomeRowConfig.self, from: Data(stored.utf8))
        #expect(config.collectionType == "tvshows")
        #expect(config.libraryType == .tvshows)
        let reencoded = try #require(String(data: JSONEncoder().encode(config), encoding: .utf8))
        #expect(reencoded.contains(#""collectionType":"tvshows""#))
    }

    // MARK: - Request shapes, recorded from the old build

    @Test func heroQueriesAsBefore() {
        #expect(Self.wire(HomeViewModel.heroQuery(.off)) == ["IncludeItemTypes=Movie,Series", "Limit=16", "Fields=\(Self.heroFields)", "Recursive=true", "CollapseBoxSetItems=false"])
        #expect(Self.wire(HomeViewModel.heroQuery(.recentlyAdded)) == ["IncludeItemTypes=Movie,Series", "SortBy=DateCreated", "SortOrder=Descending", "Limit=16", "Filters=IsUnplayed", "Fields=\(Self.heroFields)", "Recursive=true", "CollapseBoxSetItems=false"])
        #expect(Self.wire(HomeViewModel.heroQuery(.discover)) == ["IncludeItemTypes=Movie,Series", "SortBy=Random", "Limit=16", "Filters=IsUnplayed", "Fields=\(Self.heroFields)", "Recursive=true", "CollapseBoxSetItems=false"])
        #expect(Self.wire(HomeViewModel.heroQuery(.favorites)) == ["IncludeItemTypes=Movie,Series", "SortBy=Random", "Limit=16", "IsFavorite=true", "Fields=\(Self.heroFields)", "Recursive=true", "CollapseBoxSetItems=false"])
    }

    @Test func providerScanAsBefore() {
        let fields = "Fields=\(Self.rowFields),ProviderIds"
        #expect(Self.wire(ProviderMatchMerging.libraryScanQuery()) == ["IncludeItemTypes=Movie,Series", "SortBy=SortName", "SortOrder=Ascending", "Limit=10000", fields, "Recursive=true", "CollapseBoxSetItems=false"])
        #expect(Self.wire(ProviderMatchMerging.libraryScanQuery(watchFilter: .played)) == ["IncludeItemTypes=Movie,Series", "SortBy=SortName", "SortOrder=Ascending", "Limit=10000", "Filters=IsPlayed", fields, "Recursive=true", "CollapseBoxSetItems=false"])
        #expect(Self.wire(ProviderMatchMerging.libraryScanQuery(watchFilter: .unplayed)) == ["IncludeItemTypes=Movie,Series", "SortBy=SortName", "SortOrder=Ascending", "Limit=10000", "Filters=IsUnplayed", fields, "Recursive=true", "CollapseBoxSetItems=false"])
    }

    @Test func upcomingQueriesAsBefore() {
        #expect(Self.wire(HomeUpcoming.recentlyPlayedQuery()) == ["IncludeItemTypes=Episode", "SortBy=DatePlayed", "SortOrder=Descending", "Limit=200", "Filters=IsPlayed", "Fields=", "Recursive=true", "CollapseBoxSetItems=false"])
        #expect(Self.wire(HomeUpcoming.scheduleQuery(now: Self.now, limit: 1000)) == ["IncludeItemTypes=Episode", "SortBy=PremiereDate,SortName", "SortOrder=Ascending", "Limit=1000", "MinPremiereDate=2027-01-14T08:00:00Z", "Fields=", "Recursive=true", "CollapseBoxSetItems=false"])
    }

    @Test func releaseRowQueriesAsBefore() {
        #expect(Self.wire(HomeReleaseRowQuery.movies(now: Self.now, limit: 20)) == ["IncludeItemTypes=Movie", "SortBy=PremiereDate,ProductionYear,SortName", "SortOrder=Descending", "Limit=20", "MaxPremiereDate=2027-01-15T08:00:00Z", "Fields=\(Self.rowFields)", "Recursive=true", "CollapseBoxSetItems=false"])
        #expect(Self.wire(HomeReleaseRowQuery.episodes(now: Self.now, limit: 64)) == ["IncludeItemTypes=Episode", "SortBy=PremiereDate", "SortOrder=Descending", "Limit=64", "IsMissing=false", "MaxPremiereDate=2027-01-15T08:00:00Z", "Fields=\(Self.rowFields)", "Recursive=true", "CollapseBoxSetItems=false"])
    }

    @Test func showAllGridsAsBefore() throws {
        func grid(_ type: HomeRowType, collectionType: String? = "movies") throws -> [String] {
            let row = HomeRowData(type: type, items: [], libraryID: "lib", collectionType: collectionType, hasMore: true)
            let grid = try #require(HomeShowAll.grid(for: row, now: Self.now))
            return Self.wire(grid.defaultSort.applied(to: grid.query))
        }
        #expect(try grid(.latestMovies) == ["IncludeItemTypes=Movie", "SortBy=DateCreated,SortName", "SortOrder=Descending", "Limit=50", "Fields=\(Self.rowFields)", "Recursive=true", "CollapseBoxSetItems=false"])
        #expect(try grid(.latestShows) == ["IncludeItemTypes=Series", "SortBy=DateLastContentAdded,SortName", "SortOrder=Descending", "Limit=50", "Fields=\(Self.rowFields),DateLastMediaAdded", "Recursive=true", "CollapseBoxSetItems=false"])
        #expect(try grid(.favoriteEpisodes) == ["IncludeItemTypes=Episode", "SortBy=SeriesSortName,ParentIndexNumber,IndexNumber,SortName", "SortOrder=Ascending", "Limit=50", "IsFavorite=true", "Fields=\(Self.rowFields)", "Recursive=true", "CollapseBoxSetItems=false"])
        let tail = ["Fields=\(Self.rowFields)", "Recursive=true", "CollapseBoxSetItems=false"]
        #expect(try grid(.favorites) == ["IncludeItemTypes=Movie,Series,BoxSet", "SortBy=SortName", "SortOrder=Ascending", "Limit=50", "IsFavorite=true"] + tail)
        #expect(try grid(.favoriteMovies) == ["IncludeItemTypes=Movie", "SortBy=SortName", "SortOrder=Ascending", "Limit=50", "IsFavorite=true"] + tail)
        #expect(try grid(.favoriteShows) == ["IncludeItemTypes=Series", "SortBy=SortName", "SortOrder=Ascending", "Limit=50", "IsFavorite=true"] + tail)
        #expect(try grid(.recentlyReleasedMovies) == ["IncludeItemTypes=Movie", "SortBy=PremiereDate,SortName", "SortOrder=Descending", "Limit=50", "MaxPremiereDate=2027-01-15T08:00:00Z"] + tail)
        #expect(try grid(.recentlyReleasedShows) == ["IncludeItemTypes=Episode", "SortBy=PremiereDate,SortName", "SortOrder=Descending", "Limit=50", "IsMissing=false", "MaxPremiereDate=2027-01-15T08:00:00Z"] + tail)
        #expect(try grid(.collections) == ["IncludeItemTypes=BoxSet", "SortBy=SortName", "SortOrder=Ascending", "Limit=50"] + tail)
        #expect(try grid(.playlists) == ["IncludeItemTypes=Playlist", "SortBy=SortName", "SortOrder=Ascending", "Limit=50"] + tail)
        #expect(try grid(.recentlyAdded) == ["IncludeItemTypes=Movie,Series", "SortBy=DateCreated,SortName", "SortOrder=Descending", "Limit=50"] + tail)
        #expect(try grid(.topRatedMovies) == ["IncludeItemTypes=Movie", "SortBy=CommunityRating,SortName", "SortOrder=Descending", "Limit=50"] + tail)
        #expect(try grid(.topRatedShows) == ["IncludeItemTypes=Series", "SortBy=CommunityRating,SortName", "SortOrder=Descending", "Limit=50"] + tail)
        #expect(try grid(.libraryLatest) == ["ParentId=lib", "IncludeItemTypes=Movie", "SortBy=DateCreated,SortName", "SortOrder=Descending", "Limit=50", "Fields=\(Self.rowFields)", "Recursive=true", "CollapseBoxSetItems=false"])
        #expect(try grid(.libraryLatest, collectionType: "tvshows") == ["ParentId=lib", "IncludeItemTypes=Series", "SortBy=DateLastContentAdded,SortName", "SortOrder=Descending", "Limit=50", "Fields=\(Self.rowFields),DateLastMediaAdded", "Recursive=true", "CollapseBoxSetItems=false"])
        #expect(try grid(.libraryLatest, collectionType: "homevideos") == ["ParentId=lib", "IncludeItemTypes=Video", "SortBy=DateCreated,SortName", "SortOrder=Descending", "Limit=50", "Fields=\(Self.rowFields)", "Recursive=true", "CollapseBoxSetItems=false"])
        #expect(try grid(.libraryLatest, collectionType: "mixed") == ["ParentId=lib", "IncludeItemTypes=Movie,Series", "SortBy=DateCreated,SortName", "SortOrder=Descending", "Limit=50", "Fields=\(Self.rowFields)", "Recursive=true", "CollapseBoxSetItems=false"])
    }

    @Test func myMediaGridsAsBefore() {
        func grid(_ collectionType: String) -> [String] {
            let library = MediaLibrary(id: "lib", name: "L", collectionType: collectionType, serverID: "s")
            return Self.wire(MyMediaLibraries.gridQuery(for: library, grouping: .system))
        }
        let fields = "Fields=\(Self.rowFields)"
        #expect(grid("movies") == ["ParentId=lib", "IncludeItemTypes=Movie", "SortBy=SortName", "SortOrder=Ascending", "Limit=200", fields, "Recursive=true"])
        #expect(grid("tvshows") == ["ParentId=lib", "IncludeItemTypes=Series", "SortBy=SortName", "SortOrder=Ascending", "Limit=200", fields, "Recursive=true"])
        #expect(grid("homevideos") == ["ParentId=lib", "IncludeItemTypes=Folder,Video", "SortBy=SortName", "SortOrder=Ascending", "Limit=200", fields, "Recursive=false", "CollapseBoxSetItems=false"])
        #expect(grid("mixed") == ["ParentId=lib", "IncludeItemTypes=Movie,Series", "SortBy=SortName", "SortOrder=Ascending", "Limit=200", fields, "Recursive=true"])
        #expect(grid("boxsets") == ["IncludeItemTypes=BoxSet", "SortBy=SortName", "SortOrder=Ascending", "Limit=200", fields, "Recursive=true", "CollapseBoxSetItems=false"])
        #expect(grid("playlists") == ["IncludeItemTypes=Playlist", "SortBy=SortName", "SortOrder=Ascending", "Limit=200", fields, "Recursive=true", "CollapseBoxSetItems=false"])
    }

    /// A collection's members are asked flat. Recursive, Jellyfin 12 lists a linked show's seasons
    /// and episodes as members of their own (Sodalite#266).
    @Test func collectionMembersAreNotRecursive() {
        var query = CollectionMembers.query(collectionID: "set")
        query.page = .offset(start: 50, limit: CollectionMembers.pageSize)
        #expect(Self.wire(query) == [
            "ParentId=set", "SortBy=PremiereDate,ProductionYear,SortName", "SortOrder=Ascending",
            "Limit=50", "StartIndex=50", "Fields=\(Self.detailFields)", "Recursive=false", "CollapseBoxSetItems=false",
        ])
    }

    /// Play on a collection that holds a show follows the show down to its episodes (Sodalite#266).
    @Test func collectionPlaybackFollowsShows() {
        #expect(Self.wire(CollectionMembers.playbackQuery(collectionID: "set")) == [
            "ParentId=set", "IncludeItemTypes=Movie,Episode", "SortBy=PremiereDate,ProductionYear,SortName",
            "SortOrder=Ascending", "Limit=50", "IsMissing=false", "Fields=\(Self.detailFields)", "Recursive=true",
            "CollapseBoxSetItems=false",
        ])
    }

    /// Every Home row that goes through `/Items`, driven through `HomeViewModel.loadRow`. The two
    /// date bounds depend on the clock and are pinned by the release and upcoming tests above.
    @Test func homeRowsAsBefore() async throws {
        let recorder = Recorder()
        let vm = HomeViewModel(
            libraryService: recorder,
            imageService: ArtworkService(baseURLProvider: { URL(string: "http://a.lan") }),
            userID: "u-shape", serverID: "srv-shape-\(UUID().uuidString)"
        )
        let source = HomeSource(serverID: "srv-c", serverName: "C", userID: "u-c", libraryService: recorder, isActive: false)
        func row(_ type: HomeRowType, collectionType: String? = nil) async -> [[String]] {
            recorder.queries = []
            let config = HomeRowConfig(
                type: type, isEnabled: true, sortOrder: 0,
                libraryID: collectionType == nil ? nil : "lib", libraryName: nil, collectionType: collectionType
            )
            _ = try? await vm.loadRow(config: config, source: source)
            return recorder.queries.map { Self.wire($0, dropping: ["MaxPremiereDate", "MinPremiereDate"]) }
        }
        let fields = "Fields=\(Self.rowFields)"
        let tail = [fields, "Recursive=true", "CollapseBoxSetItems=false"]

        // The two Upcoming fetches run concurrently, so their order is not fixed.
        #expect(Set(await row(.upcoming)) == [
            ["IncludeItemTypes=Episode", "SortBy=PremiereDate,SortName", "SortOrder=Ascending", "Limit=1000", "Fields=", "Recursive=true", "CollapseBoxSetItems=false"],
            ["IncludeItemTypes=Episode", "SortBy=DatePlayed", "SortOrder=Descending", "Limit=200", "Filters=IsPlayed", "Fields=", "Recursive=true", "CollapseBoxSetItems=false"]
        ])
        #expect(await row(.favorites) == [["IncludeItemTypes=Movie,Series,BoxSet", "SortBy=SortName", "SortOrder=Ascending", "Limit=30", "IsFavorite=true"] + tail])
        #expect(await row(.favoriteMovies) == [["IncludeItemTypes=Movie", "SortBy=SortName", "SortOrder=Ascending", "Limit=30", "IsFavorite=true"] + tail])
        #expect(await row(.favoriteShows) == [["IncludeItemTypes=Series", "SortBy=SortName", "SortOrder=Ascending", "Limit=30", "IsFavorite=true"] + tail])
        #expect(await row(.favoriteEpisodes) == [["IncludeItemTypes=Episode", "SortBy=SeriesSortName,ParentIndexNumber,IndexNumber", "SortOrder=Ascending", "Limit=30", "IsFavorite=true"] + tail])
        #expect(await row(.recentlyReleasedMovies) == [["IncludeItemTypes=Movie", "SortBy=PremiereDate,ProductionYear,SortName", "SortOrder=Descending", "Limit=20"] + tail])
        #expect(await row(.recentlyReleasedShows) == [["IncludeItemTypes=Episode", "SortBy=PremiereDate", "SortOrder=Descending", "Limit=64", "IsMissing=false"] + tail])
        #expect(await row(.collections) == [["IncludeItemTypes=BoxSet", "SortBy=SortName", "SortOrder=Ascending", "Limit=30"] + tail])
        #expect(await row(.playlists) == [["IncludeItemTypes=Playlist", "SortBy=SortName", "SortOrder=Ascending", "Limit=60"] + tail])
        #expect(await row(.recentlyAdded) == [["IncludeItemTypes=Movie,Series", "SortBy=DateCreated", "SortOrder=Descending", "Limit=20"] + tail])
        #expect(await row(.topRatedMovies) == [["IncludeItemTypes=Movie", "SortBy=CommunityRating", "SortOrder=Descending", "Limit=20"] + tail])
        #expect(await row(.topRatedShows) == [["IncludeItemTypes=Series", "SortBy=CommunityRating", "SortOrder=Descending", "Limit=20"] + tail])
        #expect(await row(.allMovies) == [["IncludeItemTypes=Movie", "SortBy=SortName", "SortOrder=Ascending", "Limit=30"] + tail])
        #expect(await row(.allSeries) == [["IncludeItemTypes=Series", "SortBy=SortName", "SortOrder=Ascending", "Limit=30"] + tail])
        #expect(await row(.libraryLatest, collectionType: "boxsets") == [["ParentId=lib", "Limit=30"] + tail])
    }

    @Test func watchStatsQueriesAsBefore() async {
        let recorder = Recorder()
        let vm = WatchStatsViewModel(
            libraryService: recorder,
            imageService: ArtworkService(baseURLProvider: { nil }),
            userID: "u"
        )
        await vm.loadStats()
        let lines = recorder.queries.map { Self.wire($0).joined(separator: "&") }.sorted()
        #expect(lines == [
            "IncludeItemTypes=Episode&Limit=0&Fields=&Recursive=true&CollapseBoxSetItems=false",
            "IncludeItemTypes=Episode&Limit=0&Filters=IsPlayed&Fields=&Recursive=true&CollapseBoxSetItems=false",
            "IncludeItemTypes=Movie&Limit=0&Fields=&Recursive=true&CollapseBoxSetItems=false",
            "IncludeItemTypes=Movie&Limit=0&Filters=IsPlayed&Fields=&Recursive=true&CollapseBoxSetItems=false",
            "IncludeItemTypes=Movie,Episode&SortBy=DatePlayed&SortOrder=Descending&Limit=12&Filters=IsPlayed&Fields=\(Self.rowFields)&Recursive=true&CollapseBoxSetItems=false",
            "IncludeItemTypes=Movie,Episode&SortBy=DatePlayed&SortOrder=Descending&Limit=500&StartIndex=0&Filters=IsPlayed&Fields=Genres&Recursive=true&CollapseBoxSetItems=false",
            "IncludeItemTypes=Movie,Episode&SortBy=PlayCount&SortOrder=Descending&Limit=12&Filters=IsPlayed&Fields=\(Self.rowFields)&Recursive=true&CollapseBoxSetItems=false"
        ])
    }

    @Test func personLibraryQueriesAsBefore() async {
        let spy = PersonLibraryTests.ItemsSpy()
        _ = await PersonLibrary.load(itemService: spy, userID: "u", personID: "p1")
        let lines = spy.queries.map { Self.wire($0).joined(separator: "&") }.sorted()
        #expect(lines == [
            "IncludeItemTypes=Episode&SortBy=SeriesSortName,ParentIndexNumber,IndexNumber&SortOrder=Ascending&Limit=60&PersonIds=p1&IsMissing=false&Fields=\(Self.rowFields)&Recursive=true&CollapseBoxSetItems=false",
            "IncludeItemTypes=Movie&SortBy=PremiereDate&SortOrder=Descending&Limit=60&PersonIds=p1&Fields=\(Self.rowFields)&Recursive=true&CollapseBoxSetItems=false",
            "IncludeItemTypes=Series&SortBy=PremiereDate&SortOrder=Descending&Limit=60&PersonIds=p1&Fields=\(Self.rowFields)&Recursive=true&CollapseBoxSetItems=false"
        ])
    }

    @Test func shuffleQueriesAsBefore() async {
        var base = MediaQuery(parent: "lib", kinds: [.movie], fields: .row)
        base.states = [.unplayed, .favorite]
        let recorder = Recorder()
        _ = await VideoShuffleQueue.build(parentID: nil, baseQuery: base, itemTypes: [.movie], service: recorder, userID: "u")
        _ = await VideoShuffleQueue.buildFromSeries(seriesQuery: base, service: recorder, userID: "u")
        #expect(recorder.queries.map { Self.wire($0) } == [
            ["ParentId=lib", "IncludeItemTypes=Movie", "SortBy=Random", "Limit=200", "Filters=IsFavorite", "Fields=\(Self.detailFields)", "Recursive=true", "CollapseBoxSetItems=false"],
            ["ParentId=lib", "IncludeItemTypes=Series", "SortBy=Random", "Limit=20", "Filters=IsFavorite", "Fields=", "Recursive=true", "CollapseBoxSetItems=false"]
        ])
    }

    /// Captured from the old build like the others (`filterMenu` in captured-queries.txt).
    @Test func filterMenuQueryAsBefore() throws {
        var grid = MediaQuery(parent: "lib", kinds: [.series], fields: .row)
        grid.states = [.played]
        var selection = LibraryFilterSelection()
        selection.states = [.continueWatching, .favorites]
        selection.seriesStatus = [.unreleased, .continuing]
        selection.videoTypes = [.iso, .bluRay, .dvd, .hd]
        let narrowed = try #require(selection.applied(to: grid, facets: nil))
        #expect(Self.wire(narrowed) == ["ParentId=lib", "IncludeItemTypes=Series", "Filters=IsPlayed,IsFavorite,IsResumable", "IsHd=true", "VideoTypes=Dvd,BluRay,Iso", "SeriesStatus=Continuing,Unreleased", "Fields=\(Self.rowFields)", "Recursive=true", "CollapseBoxSetItems=false"])
    }
}

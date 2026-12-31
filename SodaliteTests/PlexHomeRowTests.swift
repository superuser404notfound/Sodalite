import Foundation
import Testing
@testable import Sodalite

/// Home's rows, search, detail and the grids through the Plex services, against the recorded
/// answers of the local test server. The stub answers by route and writes down what it was asked.
@Suite("Plex Home rows and services")
@MainActor
struct PlexHomeRowTests {
    private nonisolated static func fixture(_ name: String) -> PlexTVStub.Answer {
        PlexTVStub.Answer(body: (try? ServerProbeBackendTests.fixture(name)) ?? Data())
    }

    /// The hubs fixture plus one row the server composes that Sodalite has no row of its own for.
    private nonisolated static func hubsWithARowOfItsOwn() -> PlexTVStub.Answer {
        let data = (try? ServerProbeBackendTests.fixture("plex-hubs")) ?? Data()
        var object = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        var container = object["MediaContainer"] as? [String: Any] ?? [:]
        var hubs = container["Hub"] as? [[String: Any]] ?? []
        hubs.append([
            "key": "/hubs/sections/1/recentlyreleased?count=12", "title": "Recently Released Movies",
            "type": "movie", "hubIdentifier": "movie.recentlyreleased.1", "size": 1, "more": true,
            "Metadata": [["ratingKey": "2", "type": "movie", "title": "Test Movie Two"]],
        ])
        container["Hub"] = hubs
        object["MediaContainer"] = container
        return PlexTVStub.Answer(body: PlexTestData.json(object))
    }

    private nonisolated static let routes: [String: @Sendable () -> PlexTVStub.Answer] = [
        "GET /library/sections": { fixture("plex-library-sections") },
        "GET /hubs/continueWatching": { fixture("plex-continue-watching") },
        "GET /library/onDeck": { fixture("plex-on-deck") },
        "GET /library/metadata/3": { fixture("plex-show-detail") },
        "GET /library/metadata/1": { fixture("plex-movie-detail") },
        "GET /library/metadata/3/children": { fixture("plex-show-seasons") },
        "GET /hubs": { hubsWithARowOfItsOwn() },
        "GET /hubs/sections/1/recentlyreleased": { fixture("plex-recently-added") },
        "GET /hubs/search": { fixture("plex-search") },
        "GET /library/sections/1/firstCharacter": { fixture("plex-first-character") },
        "GET /library/sections/1/recentlyAdded": { fixture("plex-recently-added") },
        "GET /hubs/home/recentlyAdded": { fixture("plex-section-shows-all") },
        "GET /library/sections/1/all": { fixture("plex-section-movies-all") },
    ]

    private func backend() -> (PlexBackend, PlexTVStub) {
        let stub = PlexTVStub { sent in
            Self.routes[sent.route]?() ?? PlexTVStub.Answer(status: 404)
        }
        let client = PlexClient(httpClient: stub, deviceID: "device-1")
        client.baseURL = URL(string: "http://10.0.0.5:32400")
        client.accessToken = "server-token"
        return (PlexBackend(client: client, serverID: PlexTestData.serverOne), stub)
    }

    private static func section(_ key: String) -> String {
        PlexSectionID.libraryID(key, serverID: PlexTestData.serverOne)
    }

    private static func value(_ name: String, in sent: PlexTVStub.Sent) -> String? {
        sent.query.first { $0.name == name }?.value
    }

    @Test func continueWatchingKeepsOnlyStarted() async throws {
        let (backend, stub) = backend()
        let page = try await backend.library.getResumeItems(userID: "u", mediaType: "Video", limit: 16)
        // Plex's row also holds the next episode of a show nobody started; that one is Next Up's.
        #expect(page.items.map(\.id) == ["1"])
        #expect(page.items.first?.userState?.position == .milliseconds(65000))
        #expect(stub.sent.map(\.route) == ["GET /hubs/continueWatching"])
    }

    @Test func resumeHonoursTheMediaType() async throws {
        let (backend, _) = backend()
        #expect(try await backend.library.getResumeItems(userID: "u", mediaType: "Audio", limit: 16).items.isEmpty)
        #expect(try await backend.library.getResumeItems(userID: "u", mediaType: "", limit: 16).items.map(\.id) == ["1"])
    }

    /// Every PMS numbers its sections from 1. Two servers' first libraries are two libraries, and
    /// Home keeps a Latest row for each.
    @Test func twoServersSectionOneAreTwoLibraries() async throws {
        func libraries(_ serverID: String) async throws -> [MediaLibrary] {
            let stub = PlexTVStub { _ in Self.fixture("plex-library-sections") }
            let client = PlexClient(httpClient: stub, deviceID: "device-1")
            client.baseURL = URL(string: "http://10.0.0.5:32400")
            client.accessToken = "t"
            return try await PlexBackend(client: client, serverID: serverID).library.getLibraries(userID: "u")
        }
        let owner = try await libraries(PlexTestData.serverOne)
        let friend = try await libraries(PlexTestData.serverTwo)
        let ownerMovies = try #require(owner.first { $0.type == .movies })
        let friendMovies = try #require(friend.first { $0.type == .movies })
        #expect(ownerMovies.id != friendMovies.id)

        let rows = HomeRowConfig.reconciled(stored: [], libraries: owner + friend, isFreshInstall: true)
        let latest = rows.filter { $0.type == .libraryLatest && $0.libraryType == .movies }.compactMap(\.libraryID)
        #expect(Set(latest) == [ownerMovies.id, friendMovies.id])
    }

    @Test func anotherServersLibraryHoldsNothingHere() async throws {
        let (backend, stub) = backend()
        let foreign = PlexSectionID.libraryID("1", serverID: PlexTestData.serverTwo)
        let page = try await backend.library.getItems(userID: "u", query: MediaQuery(
            parent: foreign, kinds: [.movie], page: .first(10), fields: .row))
        #expect(page.items.isEmpty)
        #expect(try await backend.library.getLatestMedia(userID: "u", parentID: foreign, kinds: nil, limit: 5).isEmpty)
        #expect(stub.sent.isEmpty)
    }

    /// A show's children route takes no `type`; what the kinds leave out is taken off the count.
    @Test func narrowedChildrenCountWhatIsLeft() async throws {
        let (backend, _) = backend()
        var query = MediaQuery(parent: "3", kinds: [.episode], fields: .row)
        query.recursive = false
        let page = try await backend.library.getItems(userID: "u", query: query)
        #expect(page.items.isEmpty)
        #expect(page.total == 0)
    }

    @Test func onDeckFeedsNextUp() async throws {
        let (backend, _) = backend()
        let page = try await backend.library.getNextUp(userID: "u", seriesID: nil, limit: 16, rewatching: false)
        // On Deck mixes in the movie in progress; Next Up is episodes only.
        #expect(page.items.map(\.id) == ["6"])
        #expect(page.items.map(\.kind) == [.episode])

        let show = try await backend.library.getNextUp(userID: "u", seriesID: "3", limit: 1, rewatching: false)
        #expect(show.items.map(\.id) == ["6"])
    }

    @Test func showNextUpAsksForTheOnDeckEpisode() async throws {
        let (backend, stub) = backend()
        _ = try await backend.library.getNextUp(userID: "u", seriesID: "3", limit: 1, rewatching: false)
        let sent = try #require(stub.sent.last)
        #expect(sent.route == "GET /library/metadata/3")
        #expect(Self.value("includeOnDeck", in: sent) == "1")
    }

    @Test func serverHubsExcludeRowsSodaliteHas() async throws {
        let (backend, stub) = backend()
        let sections = try await backend.library.serverSections()
        // Continue Watching, On Deck, every Recently Added row and the playlists row are Sodalite's own
        // (or not offered on Plex yet); only the server's own composition is left.
        #expect(sections == [ServerSection(id: "movie.recentlyreleased.1", title: "Recently Released Movies")])

        let items = try await backend.library.serverSectionItems(id: "movie.recentlyreleased.1", limit: 12)
        #expect(items.items.map(\.id) == ["1", "2"])
        let sent = try #require(stub.sent.last)
        #expect(sent.route == "GET /hubs/sections/1/recentlyreleased")
        #expect(Self.value("count", in: sent) == "12")
        #expect(Self.value("X-Plex-Container-Size", in: sent) == "12")
    }

    @Test func latestOfAMoviesLibraryAndAShowsLibrary() async throws {
        let (backend, stub) = backend()
        let movies = try await backend.library.getLatestMedia(userID: "u", parentID: Self.section("1"), kinds: nil, limit: 16)
        #expect(movies.map(\.id) == ["1", "2"])
        #expect(stub.sent.contains { $0.route == "GET /library/sections/1/recentlyAdded" })

        // A shows library answers its shows, not a burst of loose episodes.
        let shows = try await backend.library.getLatestMedia(userID: "u", parentID: Self.section("2"), kinds: nil, limit: 16)
        #expect(shows.map(\.kind) == [.series])
        let sent = try #require(stub.sent.last)
        #expect(sent.route == "GET /hubs/home/recentlyAdded")
        #expect(Self.value("type", in: sent) == "2")
        #expect(Self.value("sectionID", in: sent) == "2")
    }

    @Test func searchKeepsTheAskedKinds() async throws {
        let (backend, stub) = backend()
        let titles = try await backend.items.getCollectionItems(userID: "u", query: MediaQuery(
            kinds: [.movie, .series], sort: [.title], direction: .ascending, page: .first(30),
            search: "test", fields: .row))
        #expect(titles.items.map(\.id) == ["3", "2", "1"])
        #expect(stub.sent.last.map { Self.value("query", in: $0) } == "test")

        let episodes = try await backend.library.getItems(userID: "u", query: MediaQuery(
            kinds: [.episode], page: .first(30), search: "test", fields: .row))
        #expect(episodes.items.map(\.id) == ["7"])
    }

    /// Plex ranks inside each hub, so the best show stands next to the best movie, not after the last one.
    @Test func searchTakesTheHubsInTurn() async throws {
        let json = """
        {"MediaContainer": {"Hub": [
          {"type": "movie", "Metadata": [
            {"ratingKey": "1", "type": "movie", "title": "Star A"},
            {"ratingKey": "2", "type": "movie", "title": "Star B"},
            {"ratingKey": "3", "type": "movie", "title": "Star C"}]},
          {"type": "show", "Metadata": [{"ratingKey": "9", "type": "show", "title": "Star"}]}]}}
        """
        let stub = PlexTVStub { _ in PlexTVStub.Answer(body: Data(json.utf8)) }
        let client = PlexClient(httpClient: stub, deviceID: "device-1")
        client.baseURL = URL(string: "http://10.0.0.5:32400")
        client.accessToken = "server-token"
        let page = try await PlexBackend(client: client, serverID: PlexTestData.serverOne).items.getCollectionItems(
            userID: "u", query: MediaQuery(kinds: [.movie, .series], page: .first(30), search: "star", fields: .row))
        #expect(page.items.map(\.id) == ["1", "9", "2", "3"])
    }

    @Test func librariesListMusicAndLeaveOutPhotos() async throws {
        let json = """
        {"MediaContainer": {"Directory": [
          {"key": "1", "type": "movie", "title": "Movies"},
          {"key": "5", "type": "artist", "title": "Music"},
          {"key": "6", "type": "photo", "title": "Photos"}]}}
        """
        let stub = PlexTVStub { _ in PlexTVStub.Answer(body: Data(json.utf8)) }
        let client = PlexClient(httpClient: stub, deviceID: "device-1")
        client.baseURL = URL(string: "http://10.0.0.5:32400")
        client.accessToken = "t"
        let libraries = try await PlexBackend(client: client, serverID: "s").library.getLibraries(userID: "u")
        // Music is listed like Jellyfin's music view; photo libraries have no kind here.
        #expect(libraries.map(\.id) == ["section:s:1", "section:s:5"])
    }

    @Test func letterJumpCountsFromFirstCharacter() async throws {
        let (backend, stub) = backend()
        let base = MediaQuery(parent: Self.section("1"), kinds: [.movie], sort: [.title], direction: .ascending,
                              page: .first(200), fields: .row)
        let query = try #require(AlphabetIndex.countQuery(for: "U", base: base, descending: false))
        let page = try await backend.library.getItems(userID: "u", query: query)
        #expect(page.total == 2)
        #expect(page.items.isEmpty)
        #expect(stub.sent.last?.route == "GET /library/sections/1/firstCharacter")
    }

    @Test func gridPagesByOffset() async throws {
        let (backend, stub) = backend()
        let page = try await backend.library.getItems(userID: "u", query: MediaQuery(
            parent: Self.section("1"), kinds: [.movie], sort: [.title], direction: .ascending,
            page: .offset(start: 1, limit: 1), fields: .row))
        #expect(page.total == 2)
        #expect(backend.library.pagesByOffset)
        let sent = try #require(stub.sent.last)
        #expect(Self.value("X-Plex-Container-Start", in: sent) == "1")
        // The token rides in the header of a request; nothing of it is in the query.
        #expect(sent.token == "server-token")
        #expect(!sent.query.contains { $0.name == "X-Plex-Token" })
    }

    @Test func detailAsksForEverythingThePageReads() async throws {
        let (backend, stub) = backend()
        let movie = try await backend.items.getItemDetail(userID: "u", itemID: "1")
        #expect(movie.versions?.first?.tracks?.isEmpty == false)
        let sent = try #require(stub.sent.last)
        #expect(sent.route == "GET /library/metadata/1")
        for flag in ["includeMarkers", "includeChapters", "includeStreams", "includeOnDeck", "includeExtras"] {
            #expect(Self.value(flag, in: sent) == "1", "\(flag)")
        }
        // Trailers and extras come out of the same answer, not a second read.
        _ = try await backend.items.getLocalTrailers(userID: "u", itemID: "1")
        _ = try await backend.items.getSpecialFeatures(userID: "u", itemID: "1")
        #expect(stub.sent.filter { $0.route == "GET /library/metadata/1" }.count == 1)
    }

    @Test func seasonsComeFromTheShowsChildren() async throws {
        let (backend, _) = backend()
        let seasons = try await backend.items.getSeasons(seriesID: "3", userID: "u")
        #expect(seasons.items.map(\.id) == ["4", "8"])
        #expect(seasons.total == 2)
    }

    @Test func artworkGoesThroughTheBackend() throws {
        let (backend, _) = backend()
        let url = try #require(backend.artworkURL(.url(URL(string: "/library/metadata/1/thumb/1")!, expires: nil),
                                                  maxWidth: 300, maxHeight: nil))
        #expect(url.host == "10.0.0.5")
        #expect(url.path == "/photo/:/transcode")
    }
}

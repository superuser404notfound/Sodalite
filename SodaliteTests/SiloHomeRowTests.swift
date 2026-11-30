import Foundation
import Testing
@testable import Sodalite

/// Home's rows on Silo: Continue Watching and Next Up out of `home/sections`, a show's next
/// episode out of its `play_content_id`, Latest out of `catalog`, genres out of the filter menu
/// and Upcoming out of `calendar`.
@Suite("Silo Home rows", .serialized)
@MainActor
struct SiloHomeRowTests {
    typealias RecordingHTTP = SiloCatalogServiceTests.RecordingHTTP

    private nonisolated static let notFound = (404, #"{"type":"https://siloserver.org/problems/not_found","status":404}"#)

    /// The shape measured on the local Silo: an in-progress episode, a next-up episode and an
    /// in-progress movie in one Continue Watching row, then a Recently Added row.
    nonisolated static let combinedSections = #"""
    {"sections":[
      {"id":"154052796851748003","section_type":"continue_watching","title":"Continue Watching","featured":false,"items":[
        {"content_id":"154053035474091171","type":"episode","title":"Episode 1","item_source":"in_progress","position_seconds":40,"duration_seconds":90,"series_id":"local-show","series_title":"Test Show","season_number":1,"episode_number":1,"play_content_id":"154053035474091171","progress_updated_at":"2026-11-30T02:51:22.000Z"},
        {"content_id":"154053035490868387","type":"episode","title":"Episode 2","item_source":"next_up","series_id":"local-other","series_title":"Other Show","season_number":1,"episode_number":2},
        {"content_id":"local-movie","type":"movie","title":"Test Movie One","item_source":"in_progress","position_seconds":600},
        {"content_id":"local-book","type":"audiobook","title":"A Book","item_source":"in_progress","position_seconds":30}
      ]},
      {"id":"154052796851879075","section_type":"recently_added","title":"Recently Added Movies","featured":false,"items":[
        {"content_id":"local-movie-2","type":"movie","title":"Test Movie Two"}
      ]}
    ]}
    """#

    /// `next_up_mode: separate`: Continue Watching keeps the in-progress cards and Next Up is a row
    /// of its own.
    nonisolated static let separateSections = #"""
    {"sections":[
      {"id":"cw","section_type":"continue_watching","title":"Continue Watching","featured":false,"items":[
        {"content_id":"ep-1","type":"episode","title":"Episode 1","item_source":"in_progress","position_seconds":40,"series_id":"show-a"}
      ]},
      {"id":"system-next-up","section_type":"next_up","title":"Next Up","featured":false,"items":[
        {"content_id":"ep-7","type":"episode","title":"Episode 7","series_id":"show-b"},
        {"content_id":"ep-9","type":"episode","title":"Episode 9","series_id":"show-c"}
      ]}
    ]}
    """#

    private func backend(_ answer: @escaping @Sendable (String) -> (Int, String)) -> (SiloBackend, RecordingHTTP) {
        let http = RecordingHTTP(answer)
        let client = SiloClient(httpClient: http, deviceID: "device-1")
        client.baseURL = URL(string: "https://silo.example.com")!
        client.accessToken = "access"
        client.profileID = "p1"
        return (SiloBackend(client: client, serverID: "s"), http)
    }

    // MARK: Continue Watching and Next Up

    @Test func continueWatchingSplitsInProgressFromNextUp() async throws {
        let (backend, http) = backend { path in
            path == "/api/v2/home/sections" ? (200, Self.combinedSections) : Self.notFound
        }
        let resume = try await backend.library.getResumeItems(userID: "p1", mediaType: "Video", limit: 16).items
        #expect(resume.map(\.id) == ["154053035474091171", "local-movie"])
        #expect(resume.first?.userState?.position == .seconds(40))
        #expect(resume.first?.seriesId == "local-show")
        #expect(resume.first?.kind == .episode)

        let nextUp = try await backend.library.getNextUp(userID: "p1", seriesID: nil, limit: 16, rewatching: false).items
        #expect(nextUp.map(\.id) == ["154053035490868387"])
        #expect(nextUp.first?.seriesName == "Other Show")

        let sent = try #require(http.sent.first)
        #expect(sent.method == "GET")
        #expect(sent.value("image_size") == "medium")
        #expect(sent.value("item_limit") == nil)
    }

    @Test func separateNextUpRowJoinsTheNextUpCards() async throws {
        let (backend, _) = backend { path in
            path == "/api/v2/home/sections" ? (200, Self.separateSections) : Self.notFound
        }
        let resume = try await backend.library.getResumeItems(userID: "p1", mediaType: "Video", limit: 16).items
        #expect(resume.map(\.id) == ["ep-1"])
        let nextUp = try await backend.library.getNextUp(userID: "p1", seriesID: nil, limit: 1, rewatching: false).items
        #expect(nextUp.map(\.id) == ["ep-7"])
    }

    /// The combined Continue Watching row asks both at once; they share one `home/sections`.
    @Test func resumeAndNextUpShareOneSectionsRequest() async throws {
        let (backend, http) = backend { path in
            path == "/api/v2/home/sections" ? (200, Self.combinedSections) : Self.notFound
        }
        async let resume = backend.library.getResumeItems(userID: "p1", mediaType: "Video", limit: 16)
        async let nextUp = backend.library.getNextUp(userID: "p1", seriesID: nil, limit: 16, rewatching: false)
        _ = try await (resume, nextUp)
        #expect(http.sent.count == 1)

        // Once answered, the next load asks again.
        _ = try await backend.library.getResumeItems(userID: "p1", mediaType: "Video", limit: 16)
        #expect(http.sent.count == 2)
    }

    @Test func noContinueWatchingSectionIsAnEmptyRow() async throws {
        let (backend, _) = backend { _ in (200, #"{"sections":[]}"#) }
        #expect(try await backend.library.getResumeItems(userID: "p1", mediaType: "Video", limit: 16).items.isEmpty)
        #expect(try await backend.library.getNextUp(userID: "p1", seriesID: nil, limit: 16, rewatching: false).items.isEmpty)
    }

    @Test func seriesNextUpUsesPlayContentID() async throws {
        let (backend, http) = backend { path in
            switch path {
            case "/api/v2/catalog/items/local-show":
                (200, #"{"content_id":"local-show","type":"series","title":"Test Show","play_content_id":"154053035474091171"}"#)
            case "/api/v2/catalog/items/154053035474091171":
                (200, #"{"content_id":"154053035474091171","type":"episode","title":"Episode 1","series_id":"local-show","series_title":"Test Show","season_number":1,"episode_number":1,"play_content_id":"154053035474091171"}"#)
            case "/api/v2/catalog/items/done-show":
                (200, #"{"content_id":"done-show","type":"series","title":"Done"}"#)
            default: Self.notFound
            }
        }
        let next = try await backend.library.getNextUp(userID: "p1", seriesID: "local-show", limit: 1, rewatching: false)
        #expect(next.items.map(\.id) == ["154053035474091171"])
        #expect(next.items.first?.kind == .episode)
        #expect(next.items.first?.parentIndexNumber == 1)
        #expect(http.sent.map(\.path) == ["/api/v2/catalog/items/local-show", "/api/v2/catalog/items/154053035474091171"])
        #expect(!http.sent.contains { $0.path == "/api/v2/home/sections" })

        let none = try await backend.library.getNextUp(userID: "p1", seriesID: "done-show", limit: 1, rewatching: false)
        #expect(none.items.isEmpty)
    }

    // MARK: Latest, genres, Upcoming

    @Test func latestAsksTheCatalogNewestFirst() async throws {
        let (silo, http) = backend { path in
            path == "/api/v2/catalog"
                ? (200, #"{"items":[{"content_id":"m2","type":"movie","title":"Two"},{"content_id":"m1","type":"movie","title":"One"}],"page":{"has_more":false},"total":2}"#)
                : Self.notFound
        }
        let latest = try await silo.library.getLatestMedia(userID: "p1", parentID: "1", kinds: [.movie], limit: 16)
        #expect(latest.map(\.id) == ["m2", "m1"])
        let sent = try #require(http.sent.first)
        #expect(sent.method == "GET")
        #expect(sent.value("library_id") == "1")
        #expect(sent.value("type") == "movie")
        #expect(sent.value("sort") == "-added_at")
        #expect(sent.value("limit") == "16")

        // Shows and episodes together have no single scope: the browse stays unscoped and only
        // the asked kinds stay.
        let (mixed, mixedHTTP) = backend { _ in
            (200, #"{"items":[{"content_id":"s1","type":"series","title":"Show"},{"content_id":"b1","type":"audiobook","title":"Book"}]}"#)
        }
        let shows = try await mixed.library.getLatestMedia(userID: "p1", parentID: nil, kinds: [.series, .episode], limit: 64)
        #expect(shows.map(\.id) == ["s1"])
        #expect(mixedHTTP.sent.first?.value("sort") == "-latest_episode_added")
        #expect(mixedHTTP.sent.first?.value("type") == nil)
        #expect(mixedHTTP.sent.first?.value("library_id") == nil)

        // A shows library asked without kinds (Latest Shows, a library's own row) sorts by its
        // newest episode too, so a new episode of an old show comes up; Silo's library list says
        // which libraries hold shows, and is read once when nobody asked for it yet.
        let (library, libraryHTTP) = backend { path in
            switch path {
            case "/api/v2/user/libraries":
                (200, #"{"items":[{"id":"1","name":"Movies","type":"movies"},{"id":"2","name":"Shows","type":"series"}]}"#)
            case "/api/v2/catalog": (200, #"{"items":[]}"#)
            default: Self.notFound
            }
        }
        _ = try await library.library.getLatestMedia(userID: "p1", parentID: "2", kinds: nil, limit: 24)
        _ = try await library.library.getLatestMedia(userID: "p1", parentID: "1", kinds: nil, limit: 24)
        _ = try await library.library.getLatestMedia(userID: "p1", parentID: "2", kinds: nil, limit: 24)
        #expect(libraryHTTP.sent.map(\.path) == ["/api/v2/user/libraries", "/api/v2/catalog", "/api/v2/catalog", "/api/v2/catalog"])
        #expect(libraryHTTP.sent.filter { $0.path == "/api/v2/catalog" }.map { $0.value("sort") }
                == ["-latest_episode_added", "-added_at", "-latest_episode_added"])
        #expect(SiloHomeEncoding.latestRequest(parentID: nil, kinds: [.episode], limit: 16)?.query
                    .contains(URLQueryItem(name: "sort", value: "-added_at")) == true)

        // Kinds Silo does not have answer nothing without asking.
        let (music, musicHTTP) = backend { _ in Self.notFound }
        #expect(try await music.library.getLatestMedia(userID: "p1", parentID: nil, kinds: [.musicAlbum], limit: 16).isEmpty)
        #expect(musicHTTP.sent.isEmpty)
    }

    @Test func genresAreTheFilterMenusNames() async throws {
        let (backend, http) = backend { path in
            path == "/api/v2/catalog/filters" ? (200, #"{"genres":["Comedy","Drama"],"studios":["Alpha"]}"#) : Self.notFound
        }
        let genres = try await backend.library.getGenres(userID: "p1")
        #expect(genres.map(\.name) == ["Comedy", "Drama"])
        #expect(genres.map(\.id) == ["Comedy", "Drama"])
        #expect(http.sent.first?.query.isEmpty == true)
    }

    @Test func upcomingFlattensTheCalendar() async throws {
        let (backend, http) = backend { path in
            path == "/api/v2/calendar" ? (200, #"""
            {"events":[
              {"date":"2026-12-01","items":[
                {"content_id":"episode:severance-s02e01","type":"episode","title":"Severance","episode_title":"Hello, Ms. Cobel","series_id":"series:severance","season_number":2,"episode_number":1,"air_date":"2026-11-30","local_air_date":"2026-12-01","air_at":"2026-12-01T02:00:00Z","watched":false,"badges":["season_premiere"],"poster_url":"https://s3.example.test/p.jpg"}
              ]},
              {"date":"2026-12-03","items":[
                {"content_id":"movie:dune-3","type":"movie","title":"Dune Part Three","air_date":"2026-12-03","local_air_date":"2026-12-03","watched":false,"badges":["digital"]},
                {"content_id":"episode:x","type":"episode","title":"X","air_date":"2026-12-03","local_air_date":"2026-12-03","watched":true,"badges":[]}
              ]}
            ]}
            """#) : Self.notFound
        }
        let upcoming = try await backend.library.getUpcoming(userID: "p1", limit: 2)
        #expect(upcoming.map(\.id) == ["episode:severance-s02e01", "movie:dune-3"])
        let episode = try #require(upcoming.first)
        #expect(episode.kind == .episode)
        #expect(episode.name == "Hello, Ms. Cobel")
        #expect(episode.seriesName == "Severance")
        #expect(episode.seriesId == "series:severance")
        #expect(episode.parentIndexNumber == 2)
        #expect(episode.indexNumber == 1)
        // The day it is listed under is the viewer's, not the network's.
        #expect(episode.premiereDay == DateComponents(year: 2026, month: 12, day: 1))
        #expect(episode.userState?.played == false)
        #expect(upcoming[1].kind == .movie)

        let sent = try #require(http.sent.first)
        #expect(Set(sent.query.map(\.name)) == ["start", "end", "timezone"])
    }

    @Test func calendarCoversTheNextFourteenDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        calendar.timeZone = zone
        // 23:30 in New York on 30 November is already 1 December in UTC.
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 23, minute: 30)))
        let request = SiloHomeEncoding.calendarRequest(now: now, timeZone: zone)
        #expect(request.query == [
            URLQueryItem(name: "start", value: "2026-11-30"),
            URLQueryItem(name: "end", value: "2026-12-14"),
            URLQueryItem(name: "timezone", value: "America/New_York"),
        ])
    }

    // MARK: Combine

    /// A Jellyfin server and a Silo server on one Home. The Silo server refuses its sections with a
    /// 422; that costs its Continue Watching cards and nothing else.
    @Test func siloRowFailureCostsOnlyThatRow() async throws {
        HomeStubProtocol.answer = { path in
            switch path {
            case "/api/v2/home/sections":
                (422, #"{"type":"https://siloserver.org/docs/api/v2/problems/unknown_parameter","title":"Unknown parameter","status":422}"#)
            case "/api/v2/catalog":
                (200, #"{"items":[{"content_id":"silo-movie","type":"movie","title":"Silo Movie","added_at":"2026-11-28T18:19:10.925Z"}],"page":{"has_more":false},"total":1}"#)
            default:
                (404, #"{"type":"https://siloserver.org/problems/not_found","status":404}"#)
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HomeStubProtocol.self]
        config.urlCache = nil
        let client = SiloClient(httpClient: HTTPClient(session: URLSession(configuration: config)), deviceID: "device-1")
        client.baseURL = URL(string: "https://silo.example.com")!
        client.accessToken = "access"
        client.profileID = "p1"
        let silo = SiloBackend(client: client, serverID: "silo")

        let jellyfin = JellyfinRows()
        jellyfin.resume = [try jellyfinItem("jf-resume", type: "Episode", created: "2026-01-01T00:00:00Z")]
        jellyfin.latest = [try jellyfinItem("jf-movie", type: "Movie", created: "2026-01-01T00:00:00Z")]

        let suffix = UUID().uuidString
        let sources = [
            HomeSource(serverID: "jf-\(suffix)", serverName: "Jellyfin", userID: "u-jf", libraryService: jellyfin, isActive: true),
            HomeSource(serverID: "silo-\(suffix)", serverName: "Silo", userID: "p1", libraryService: silo.library, isActive: false),
        ]
        let vm = HomeViewModel(
            libraryService: jellyfin,
            imageService: ArtworkService(baseURLProvider: { URL(string: "http://jf.lan") }),
            userID: "u-jf", serverID: sources[0].serverID, sources: sources)
        vm.secondaryDeadline = .seconds(5)

        let continueWatching = HomeRowConfig(type: .continueWatching, isEnabled: true, sortOrder: 0)
        let latestMovies = HomeRowConfig(type: .latestMovies, isEnabled: true, sortOrder: 1)
        guard case .media(let cw) = await vm.fetch(.init(config: continueWatching, isTag: false, type: .continueWatching, id: continueWatching.id)),
              case .media(let latest) = await vm.fetch(.init(config: latestMovies, isTag: false, type: .latestMovies, id: latestMovies.id))
        else {
            Issue.record("expected both rows")
            return
        }
        #expect(cw.items.map(\.id) == ["jf-resume"])
        #expect(Set(latest.items.map(\.id)) == ["jf-movie", "silo-movie"])
        #expect(HomeStubProtocol.paths.contains("/api/v2/home/sections"))
    }

    private func jellyfinItem(_ id: String, type: String, created: String) throws -> MediaItem {
        try JSONDecoder().decodeJellyfinItem(from: Data(
            #"{"Id":"\#(id)","Name":"\#(id)","Type":"\#(type)","DateCreated":"\#(created)","SeriesId":"jf-series-\#(id)"}"#.utf8))
    }
}

/// The Jellyfin side of the combined Home: answers its rows, never fails.
final class JellyfinRows: LibraryBackend, @unchecked Sendable {
    var resume: [MediaItem] = []
    var latest: [MediaItem] = []
    func getLibraries(userID: String) async throws -> [MediaLibrary] { [] }
    func getItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> { .init(items: [], total: 0) }
    func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> Page<MediaItem> {
        .init(items: resume, total: resume.count)
    }
    func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> Page<MediaItem> {
        .init(items: [], total: 0)
    }
    func getLatestMedia(userID: String, parentID: String?, kinds: [MediaKind]?, limit: Int) async throws -> [MediaItem] { latest }
    func getGenres(userID: String) async throws -> [NamedItem] { [] }
}

/// Silo over a real `HTTPClient`, so a status turns into a `SiloProblem` the way it does on a
/// device. State of its own, so it never meets `SiloClientTests`' wire.
nonisolated final class HomeStubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _answer: @Sendable (String) -> (Int, String) = { _ in (404, "{}") }
    nonisolated(unsafe) private static var _paths: [String] = []

    static var answer: @Sendable (String) -> (Int, String) {
        get { lock.withLock { _answer } }
        set { lock.withLock { _answer = newValue; _paths = [] } }
    }

    static var paths: [String] { lock.withLock { _paths } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let answer = Self.lock.withLock {
            Self._paths.append(url.path)
            return Self._answer
        }
        let (status, body) = answer(url.path)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

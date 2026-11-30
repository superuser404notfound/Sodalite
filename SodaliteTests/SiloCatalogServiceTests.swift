import Foundation
import Testing
@testable import Sodalite

/// The Silo catalog services against a recorded transport: what they send, and how a screen's
/// path (a box set page, a search, the stats scan) reaches Silo.
@Suite("Silo catalog services", .serialized)
@MainActor
struct SiloCatalogServiceTests {
    nonisolated struct Sent: Sendable {
        let method: String
        let path: String
        let query: [URLQueryItem]
        let body: [String: any Sendable]?

        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
    }

    /// Answers by path; records every request.
    nonisolated final class RecordingHTTP: HTTPClientProtocol, @unchecked Sendable {
        private let lock = NSLock()
        private var _sent: [Sent] = []
        private let answer: @Sendable (String) -> (Int, String)

        init(_ answer: @escaping @Sendable (String) -> (Int, String)) {
            self.answer = answer
        }

        var sent: [Sent] { lock.withLock { _sent } }

        func requestData(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
            let body = endpoint.encodedBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let sendable = body.map { $0.mapValues { String(describing: $0) as any Sendable } }
            lock.withLock {
                _sent.append(Sent(method: endpoint.method.rawValue, path: endpoint.path,
                                  query: endpoint.queryItems ?? [], body: sendable))
            }
            let (status, text) = answer(endpoint.path)
            let response = HTTPURLResponse(url: baseURL.appendingPathComponent(endpoint.path), statusCode: status,
                                           httpVersion: nil, headerFields: nil)!
            return (Data(text.utf8), response)
        }

        func request<T: Decodable>(baseURL: URL, endpoint: APIEndpoint, headers: [String: String], responseType: T.Type) async throws -> T {
            fatalError("Silo sends through requestData")
        }

        func request(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws {
            fatalError("Silo sends through requestData")
        }
    }

    private nonisolated static func fixture(_ name: String) -> String {
        String(decoding: try! SiloItemMappingTests.data(name), as: UTF8.self)
    }

    private nonisolated static let notFound = (404, #"{"type":"https://siloserver.org/problems/not_found","status":404}"#)

    private func backend(_ answer: @escaping @Sendable (String) -> (Int, String)) -> (SiloBackend, RecordingHTTP) {
        let http = RecordingHTTP(answer)
        let client = SiloClient(httpClient: http, deviceID: "device-1")
        client.baseURL = URL(string: "https://silo.example.com")!
        client.accessToken = "access"
        client.profileID = "p1"
        return (SiloBackend(client: client, serverID: "s"), http)
    }

    // MARK: Box sets

    @Test func boxSetItemCarriesItsLibraryIntoTheMembersRequest() async throws {
        let (backend, http) = backend { path in
            switch path {
            case "/api/v2/catalog/items/movie-tmdb-348/box-set": (200, Self.fixture("silo-item-box-set"))
            case "/api/v2/catalog/box-sets/3": (200, #"{"id":"3","library_id":"12","title":"Alien Collection","movie_count":2,"played_count":1,"items":[{"content_id":"movie-tmdb-348","type":"movie","title":"Alien","genres":[],"keywords":[],"status":"matched"},{"content_id":"movie-tmdb-679","type":"movie","title":"Aliens","genres":[],"keywords":[],"status":"matched"}]}"#)
            default: Self.notFound
            }
        }
        let items = try #require(backend.items as? SiloItemService)
        let boxSet = try #require(try await items.boxSet(containing: "movie-tmdb-348"))
        #expect(boxSet.kind == .boxSet)
        #expect(boxSet.name == "Alien Collection")
        #expect(SiloBoxSetID(boxSet.id) == SiloBoxSetID(id: "3", libraryID: "12"))

        // The box set page asks for its members the way `DetailViewModel.loadCollectionItems` does.
        var query = MediaQuery(parent: boxSet.id, sort: [.premiereDate, .productionYear, .title], direction: .ascending,
                               page: .first(CollectionMembers.pageSize), fields: .detail)
        query.page = .offset(start: 0, limit: CollectionMembers.pageSize)
        let members = try await backend.items.getCollectionItems(userID: "u", query: query)
        #expect(members.items.map(\.id) == ["movie-tmdb-348", "movie-tmdb-679"])
        let membersRequest = try #require(http.sent.last)
        #expect(membersRequest.path == "/api/v2/catalog/box-sets/3")
        #expect(membersRequest.value("library_id") == "12")

        // Silo answers the box set whole, so the page after it asks nothing.
        query.page = .offset(start: 2, limit: CollectionMembers.pageSize)
        #expect(try await backend.items.getCollectionItems(userID: "u", query: query).items.isEmpty)
        #expect(http.sent.count == 2)
    }

    @Test func aMovieInNoBoxSetHasNone() async throws {
        let (backend, _) = backend { _ in (200, "{}") }
        let items = try #require(backend.items as? SiloItemService)
        #expect(try await items.boxSet(containing: "movie-tmdb-1") == nil)
    }

    // MARK: Detail page

    private nonisolated static let movieID = "local-69a27fd6f32d551dee8cf9dc9e25"

    /// The detail page asks for the item, its trailers and its extras. All three live in the one
    /// `catalog/items/{id}` answer, so the page reads it once.
    @Test func detailTrailersAndExtrasShareOneItemRead() async throws {
        let (backend, http) = backend { path in
            path == "/api/v2/catalog/items/\(Self.movieID)" ? (200, Self.fixture("silo-movie-detail")) : Self.notFound
        }
        let items = backend.items
        _ = try await items.getItemDetail(userID: "u", itemID: Self.movieID)
        _ = try await items.getLocalTrailers(userID: "u", itemID: Self.movieID)
        _ = try await items.getSpecialFeatures(userID: "u", itemID: Self.movieID)
        #expect(http.sent.filter { $0.path == "/api/v2/catalog/items/\(Self.movieID)" }.count == 1)
    }

    /// A detail read always goes out, because a played or favorite write since the last one
    /// changed what it answers.
    @Test func everyDetailReadAsksAgain() async throws {
        let (backend, http) = backend { path in
            path == "/api/v2/catalog/items/\(Self.movieID)" ? (200, Self.fixture("silo-movie-detail")) : Self.notFound
        }
        _ = try await backend.items.getItemDetail(userID: "u", itemID: Self.movieID)
        _ = try await backend.items.getItemDetail(userID: "u", itemID: Self.movieID)
        #expect(http.sent.filter { $0.path == "/api/v2/catalog/items/\(Self.movieID)" }.count == 2)
    }

    /// Extras asked on their own, with no detail read before them, still read the item.
    @Test func extrasWithoutADetailReadAskOnce() async throws {
        let (backend, http) = backend { path in
            path == "/api/v2/catalog/items/\(Self.movieID)" ? (200, Self.fixture("silo-movie-detail")) : Self.notFound
        }
        async let trailers = backend.items.getLocalTrailers(userID: "u", itemID: Self.movieID)
        async let extras = backend.items.getSpecialFeatures(userID: "u", itemID: Self.movieID)
        _ = try await (trailers, extras)
        #expect(http.sent.filter { $0.path == "/api/v2/catalog/items/\(Self.movieID)" }.count == 1)
    }

    // MARK: Search scope

    private nonisolated static func capabilities(videoWithEpisodes: Bool) -> String {
        #"{"revision":"r","state":"available","allowed":true,"video_with_episodes_scope":\#(videoWithEpisodes)}"#
    }

    private nonisolated static let emptyPage = #"{"items":[],"page":{"has_more":false},"total":0,"total_exact":true,"window_cursor":"w"}"#

    private static let searchAll = MediaQuery(kinds: [.movie, .series, .episode], sort: [.title], direction: .ascending,
                                              page: .first(30), search: "heat", fields: .row)

    @Test func searchWithEpisodesUsesTheScopeWhenSiloHasIt() async throws {
        let (backend, http) = backend { path in
            path == "/api/v2/catalog/search/capabilities" ? (200, Self.capabilities(videoWithEpisodes: true)) : (200, Self.emptyPage)
        }
        _ = try await backend.library.getItems(userID: "u", query: Self.searchAll)
        _ = try await backend.library.getItems(userID: "u", query: Self.searchAll)
        #expect(http.sent.map(\.path) == ["/api/v2/catalog/search/capabilities", "/api/v2/catalog/query", "/api/v2/catalog/query"])
        #expect(http.sent.last?.body?["type"] as? String == "video_with_episodes")
    }

    @Test func searchWithEpisodesFallsBackToVideo() async throws {
        let (backend, http) = backend { path in
            path == "/api/v2/catalog/search/capabilities" ? (200, Self.capabilities(videoWithEpisodes: false)) : (200, Self.emptyPage)
        }
        _ = try await backend.library.getItems(userID: "u", query: Self.searchAll)
        #expect(http.sent.last?.body?["type"] as? String == "video")
    }

    /// A browse over a mix Silo has no scope for keeps only the asked kinds, so an audiobook never
    /// lands in a movie and episode list.
    @Test func anUnscopedBrowseKeepsOnlyTheAskedKinds() async throws {
        let page = #"{"items":[{"content_id":"m","type":"movie","title":"M","genres":[],"keywords":[],"status":""},{"content_id":"b","type":"audiobook","title":"B","genres":[],"keywords":[],"status":""},{"content_id":"e","type":"episode","title":"E","genres":[],"keywords":[],"status":""}],"page":{"has_more":false},"total":3,"total_exact":true,"window_cursor":"w"}"#
        let (backend, http) = backend { _ in (200, page) }
        let query = MediaQuery(kinds: [.movie, .episode], page: .cursor(nil, limit: 50), states: [.played], fields: .row)
        let items = try await backend.library.getItems(userID: "u", query: query).items
        #expect(items.map(\.id) == ["m", "e"])
        #expect(http.sent.last?.body?["type"] == nil)
    }

    // MARK: Watch stats

    /// Serves the played scan by cursor and refuses offsets past the first page, like Silo.
    final class CursorStatsLibrary: LibraryBackend, @unchecked Sendable {
        var scanRequests: [PageRequest] = []
        var pagesByOffset: Bool { false }

        func getItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
            // Only the scan asks for genres.
            guard query.fields.extras.contains(.genres) else { return Page(items: [], total: 0) }
            scanRequests.append(query.page)
            let item = { (id: String) in MediaItem(id: id, name: id, kind: .movie, runtime: .seconds(60)) }
            switch query.page {
            case .cursor(nil, _): return Page(items: [item("a"), item("b")], total: nil, nextCursor: "c2")
            case .cursor("c2", _): return Page(items: [item("c")], total: nil, nextCursor: nil)
            default: throw URLError(.badURL)
            }
        }
        func getLibraries(userID: String) async throws -> [MediaLibrary] { [] }
        func getLatestMedia(userID: String, parentID: String?, kinds: [MediaKind]?, limit: Int) async throws -> [MediaItem] { [] }
        func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> Page<MediaItem> { Page(items: [], total: 0) }
        func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> Page<MediaItem> { Page(items: [], total: 0) }
        func getGenres(userID: String) async throws -> [NamedItem] { [] }
    }

    @Test func watchStatsScanPagesByCursorWithoutOffsets() async throws {
        let library = CursorStatsLibrary()
        let model = WatchStatsViewModel(libraryService: library,
                                        imageService: ArtworkService(backend: { _ in nil }), userID: "u")
        await model.loadStats()
        let stats = try #require(model.stats)
        #expect(stats.scannedItemCount == 3)
        #expect(stats.estimatedSeconds == 180)
        #expect(library.scanRequests == [.cursor(nil, limit: 500), .cursor("c2", limit: 500)])
    }

    @Test func siloLibraryPagesByCursor() {
        let (backend, _) = backend { _ in (200, "{}") }
        #expect(!backend.library.pagesByOffset)
        #expect(JellyfinBackend(client: JellyfinClient(httpClient: HTTPClient())).library.pagesByOffset)
        let source = HomeSource(serverID: "s", serverName: "", userID: "u", libraryService: backend.library, isActive: true)
        #expect(!source.pagesByOffset)
    }
}

/// The Silo PIN pad draws at most twelve dots; digits past them are counted next to the row, so a
/// key press always changes what the pad shows.
@Suite("Silo PIN pad dots")
struct SiloPINDotsTests {
    @Test func noCountWhileEveryDigitHasADot() {
        #expect(PINEntryView.digitsBeyondDots(typed: 0, isServerPIN: true) == nil)
        #expect(PINEntryView.digitsBeyondDots(typed: PINEntryView.serverPINDotCap, isServerPIN: true) == nil)
    }

    @Test func digitsPastTheLastDotAreCounted() {
        #expect(PINEntryView.digitsBeyondDots(typed: 13, isServerPIN: true) == 1)
        #expect(PINEntryView.digitsBeyondDots(typed: 72, isServerPIN: true) == 60)
    }

    @Test func sodalitesOwnPINNeverCounts() {
        #expect(PINEntryView.digitsBeyondDots(typed: 4, isServerPIN: false) == nil)
    }
}

import Testing
import Foundation
@testable import Sodalite

/// A collection lists its members flat, and Play and Shuffle play a show in it as its episodes
/// (Sodalite#266).
@MainActor
struct CollectionPlayQueueTests {
    struct NotUsed: Error {}
    struct Down: Error {}

    private static func start(_ page: PageRequest) -> Int {
        if case .offset(let start, _) = page { return start ?? 0 }
        return 0
    }

    final class MockItemService: ItemsBackend, @unchecked Sendable {
        var members: [MediaItem] = []
        var leaves: [MediaItem] = []
        var leavesFail = false
        /// Member pages from this start on fail.
        var membersFailFrom: Int?
        var queries: [MediaQuery] = []

        func getCollectionItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
            queries.append(query)
            let start = CollectionPlayQueueTests.start(query.page)
            let limit = query.page.limit ?? 50
            if query.recursive {
                if leavesFail { throw Down() }
                return Page(items: Array(leaves.dropFirst(start).prefix(limit)), total: leaves.count)
            }
            if let fail = membersFailFrom, start >= fail { throw Down() }
            return Page(items: Array(members.dropFirst(start).prefix(limit)), total: members.count)
        }
        func getPlaylistItems(playlistID: String, userID: String, startIndex: Int, limit: Int) async throws -> Page<MediaItem> { throw NotUsed() }
        func getItemDetail(userID: String, itemID: String) async throws -> MediaItem { throw NotUsed() }
        func getLocalTrailers(userID: String, itemID: String) async throws -> [MediaItem] { [] }
        func getSpecialFeatures(userID: String, itemID: String) async throws -> [MediaItem] { [] }
        func getSeasons(seriesID: String, userID: String) async throws -> Page<MediaItem> { throw NotUsed() }
        func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> Page<MediaItem> { throw NotUsed() }
        func getSimilarItems(itemID: String, userID: String, limit: Int) async throws -> Page<MediaItem> { throw NotUsed() }
        func setFavorite(userID: String, itemID: String, isFavorite: Bool) async throws {}
        func setPlayed(userID: String, itemID: String, isPlayed: Bool) async throws {}
        func setRating(userID: String, itemID: String, rating: Double?) async throws {}
        func clearPlaybackPosition(userID: String, itemID: String) async throws {}
        func findByTmdbID(userID: String, tmdbID: Int, searchTerm: String?) async throws -> MediaItem? { nil }
        func findByProviderIDs(
            userID: String, tmdbID: Int?, tvdbID: Int?, imdbID: String?, kinds: [MediaKind], searchTerm: String?
        ) async throws -> MediaItem? { nil }
        func searchPersons(userID: String, name: String, limit: Int) async throws -> [MediaItem] { [] }
        func deleteItem(itemID: String) async throws {}
    }

    private func item(_ id: String, _ type: String) throws -> MediaItem {
        try JSONDecoder().decodeJellyfinItem(from: Data(#"{"Id":"\#(id)","Name":"\#(id)","Type":"\#(type)"}"#.utf8))
    }

    private func episode(_ id: String, series: String, season: Int?, number: Int?) throws -> MediaItem {
        var fields = #""Id":"\#(id)","Name":"\#(id)","Type":"Episode","SeriesId":"\#(series)""#
        if let season { fields += #","ParentIndexNumber":\#(season)"# }
        if let number { fields += #","IndexNumber":\#(number)"# }
        return try JSONDecoder().decodeJellyfinItem(from: Data("{\(fields)}".utf8))
    }

    private func makeViewModel(_ service: MockItemService) throws -> DetailViewModel {
        DetailViewModel(
            item: try item("set", "BoxSet"),
            itemService: service,
            imageService: ArtworkService(baseURLProvider: { nil }),
            userID: "u1"
        )
    }

    @Test("a show is listed once and plays as its episodes")
    func showPlaysAsEpisodes() async throws {
        let service = MockItemService()
        service.members = [try item("film", "Movie"), try item("show", "Series")]
        service.leaves = [try item("film", "Movie"), try item("e1", "Episode"), try item("e2", "Episode")]
        let vm = try makeViewModel(service)

        await vm.loadCollectionItems()

        #expect(vm.collectionItems.map(\.id) == ["film", "show"])
        #expect(vm.collectionPlayQueue.map(\.id) == ["film", "e1", "e2"])
        #expect(service.queries.map(\.recursive) == [false, true])
        #expect(service.queries.last?.kinds == [.movie, .episode])
    }

    @Test("a collection of films sends no second request")
    func filmsPlayTheirMembers() async throws {
        let service = MockItemService()
        service.members = [try item("a", "Movie"), try item("b", "Movie")]
        let vm = try makeViewModel(service)

        await vm.loadCollectionItems()

        #expect(vm.collectionPlayQueue.map(\.id) == ["a", "b"])
        #expect(service.queries.count == 1)
    }

    @Test("a failed expansion still plays the films")
    func failedExpansionKeepsFilms() async throws {
        let service = MockItemService()
        service.members = [try item("film", "Movie"), try item("show", "Series")]
        service.leavesFail = true
        let vm = try makeViewModel(service)

        await vm.loadCollectionItems()

        #expect(vm.collectionItems.map(\.id) == ["film", "show"])
        #expect(vm.collectionPlayQueue.map(\.id) == ["film"])
    }

    @Test("the expanded queue pages to its end")
    func expansionPages() async throws {
        let service = MockItemService()
        service.members = [try item("show", "Series")]
        service.leaves = try (0..<120).map { try item("e\($0)", "Episode") }
        let vm = try makeViewModel(service)

        await vm.loadCollectionItems()

        #expect(vm.collectionPlayQueue.count == 120)
        #expect(service.queries.filter(\.recursive).map { Self.start($0.page) } == [0, 50, 100])
    }

    @Test("a season in a collection plays as its episodes too")
    func seasonExpands() async throws {
        let service = MockItemService()
        service.members = [try item("film", "Movie"), try item("s2", "Season")]
        service.leaves = [try item("film", "Movie"), try item("e1", "Episode")]
        let vm = try makeViewModel(service)

        await vm.loadCollectionItems()

        #expect(vm.collectionPlayQueue.map(\.id) == ["film", "e1"])
    }

    @Test("a member page that fails keeps the pages before it playable")
    func partialMembersStayPlayable() async throws {
        let service = MockItemService()
        service.members = try (0..<120).map { try item("m\($0)", "Movie") }
        service.membersFailFrom = 50
        let vm = try makeViewModel(service)

        await vm.loadCollectionItems()

        #expect(vm.collectionItems.count == 50)
        #expect(vm.collectionPlayQueue.count == 50)
    }

    @Test("a show's episodes take its places in season and episode order, films and specials stay")
    func showOrder() throws {
        let queue = [
            try episode("undated-s1e3", series: "a", season: 1, number: 3),
            try item("film", "Movie"),
            try episode("s1e1", series: "a", season: 1, number: 1),
            try episode("special", series: "a", season: 0, number: 1),
            try episode("s1e2", series: "a", season: 1, number: 2),
            try episode("b-s2e1", series: "b", season: 2, number: 1),
            try episode("b-s1e1", series: "b", season: 1, number: 1),
        ]
        #expect(CollectionPlaybackQueue.inShowOrder(queue).map(\.id) == [
            "s1e1", "film", "s1e2", "special", "undated-s1e3", "b-s1e1", "b-s2e1",
        ])
    }

    private func dated(_ id: String, _ type: String, _ year: Int, series: String? = nil, number: Int? = nil) throws -> MediaItem {
        var fields = #""Id":"\#(id)","Name":"\#(id)","Type":"\#(type)","PremiereDate":"\#(year)-06-01T00:00:00.0000000Z""#
        if let series { fields += #","SeriesId":"\#(series)","ParentIndexNumber":1"# }
        if let number { fields += #","IndexNumber":\#(number)"# }
        return try JSONDecoder().decodeJellyfinItem(from: Data("{\(fields)}".utf8))
    }

    @Test("a list in its own order plays in that order, a show whole at its place")
    func curatedOrderPlaysAsListed() async throws {
        let service = MockItemService()
        service.members = [
            try dated("new", "Movie", 2020), try dated("show", "Series", 2005), try dated("old", "Movie", 1999),
        ]
        service.leaves = [
            try dated("old", "Movie", 1999), try dated("e1", "Episode", 2005, series: "show", number: 1),
            try dated("stray", "Episode", 2006, series: "other", number: 1),
            try dated("new", "Movie", 2020), try dated("e2", "Episode", 2021, series: "show", number: 2),
        ]
        let vm = try makeViewModel(service)

        await vm.loadCollectionItems()

        #expect(vm.collectionItems.map(\.id) == ["new", "show", "old"])
        #expect(vm.collectionPlayQueue.map(\.id) == ["new", "e1", "e2", "old", "stray"])
        #expect(service.queries.first?.sort == [])
    }

    @Test("a list in release order keeps the episodes between the films by air date")
    func releaseOrderInterleaves() async throws {
        let service = MockItemService()
        service.members = [try dated("show", "Series", 2005), try dated("film", "Movie", 2010)]
        service.leaves = [
            try dated("e1", "Episode", 2005, series: "show", number: 1), try dated("film", "Movie", 2010),
            try dated("e2", "Episode", 2011, series: "show", number: 2),
        ]
        let vm = try makeViewModel(service)

        await vm.loadCollectionItems()

        #expect(vm.collectionPlayQueue.map(\.id) == ["e1", "film", "e2"])
    }

    @Test("a year-only film does not turn a release order into a custom one")
    func yearOnlyMember() throws {
        let yearOnly = try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"y","Name":"y","Type":"Movie","ProductionYear":2010}"#.utf8))
        let first = try dated("a", "Movie", 2010), second = try dated("b", "Movie", 2012)
        #expect(CollectionPlaybackQueue.readsByRelease([first, yearOnly, second]))
        #expect(CollectionPlaybackQueue.readsByRelease([yearOnly, second]))
        #expect(!CollectionPlaybackQueue.readsByRelease([second, yearOnly, first]))
    }

    @Test("a list without dates plays as listed")
    func undatedFollowsThePage() throws {
        let members = [try item("film", "Movie"), try item("show", "Series")]
        let expanded = [try episode("e1", series: "show", season: 1, number: 1), try item("film", "Movie")]
        #expect(CollectionPlaybackQueue.arranged(expanded, like: members).map(\.id) == ["film", "e1"])
    }

    @Test("the films of a nested collection play at its place")
    func nestedCollection() throws {
        let members = [try dated("set2", "BoxSet", 2020), try dated("show", "Series", 2005), try dated("film", "Movie", 1999)]
        let expanded = [
            try dated("film", "Movie", 1999), try dated("inner", "Movie", 2001),
            try dated("e1", "Episode", 2005, series: "show", number: 1),
        ]
        #expect(CollectionPlaybackQueue.arranged(expanded, like: members).map(\.id) == ["inner", "e1", "film"])
    }
}

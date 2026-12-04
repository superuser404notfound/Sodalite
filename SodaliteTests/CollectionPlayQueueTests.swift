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
        var queries: [MediaQuery] = []

        func getCollectionItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
            queries.append(query)
            let start = CollectionPlayQueueTests.start(query.page)
            let limit = query.page.limit ?? 50
            if query.recursive {
                if leavesFail { throw Down() }
                return Page(items: Array(leaves.dropFirst(start).prefix(limit)), total: leaves.count)
            }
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
}

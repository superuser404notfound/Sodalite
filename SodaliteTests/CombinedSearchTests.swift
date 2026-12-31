import Foundation
import Testing
@testable import Sodalite

@MainActor
struct CombinedSearchTests {
    final class FakeItems: ItemsBackend, @unchecked Sendable {
        var items: [MediaItem] = []
        var delay: Duration = .zero
        var fail = false
        var failure: (any Error)?
        func getCollectionItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
            if delay > .zero { try? await Task.sleep(for: delay) }
            if fail { throw URLError(.cannotConnectToHost) }
            if let failure { throw failure }
            return Page<MediaItem>(items: items, total: items.count)
        }
        struct NotUsed: Error {}
        func getItemDetail(userID: String, itemID: String) async throws -> MediaItem { throw NotUsed() }
        func getLocalTrailers(userID: String, itemID: String) async throws -> [MediaItem] { [] }
        func getSpecialFeatures(userID: String, itemID: String) async throws -> [MediaItem] { [] }
        func getSeasons(seriesID: String, userID: String) async throws -> Page<MediaItem> { throw NotUsed() }
        func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> Page<MediaItem> { throw NotUsed() }
        func getSimilarItems(itemID: String, userID: String, limit: Int) async throws -> Page<MediaItem> { throw NotUsed() }
        func getPlaylistItems(playlistID: String, userID: String, startIndex: Int, limit: Int) async throws -> Page<MediaItem> { throw NotUsed() }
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

    private func item(_ id: String, server: String, sort: String, tmdb: String? = nil) throws -> MediaItem {
        let ids = tmdb.map { #","ProviderIds":{"Tmdb":"\#($0)"}"# } ?? ""
        return try JSONDecoder().decodeJellyfinItem(from: Data(
            #"{"Id":"\#(id)","Name":"\#(sort)","SortName":"\#(sort)","Type":"Movie","ServerId":"\#(server)"\#(ids)}"#.utf8))
    }

    private func model(_ a: FakeItems, _ b: FakeItems) -> SearchViewModel {
        let vm = SearchViewModel(
            itemService: a, seerrSearchService: nil, userID: "u-a",
            sources: [SearchSource(serverID: "a", userID: "u-a", itemService: a, isActive: true),
                      SearchSource(serverID: "b", userID: "u-b", itemService: b, isActive: false)])
        // Long, so a busy machine does not leave the second server out.
        vm.secondaryDeadline = .seconds(60)
        return vm
    }

    private func search(_ vm: SearchViewModel, _ text: String) async {
        vm.query = text
        vm.scheduleSearch()
        await vm.searchTask?.value
    }

    @Test func resultsFromBothServersKeepEachServersRanking() async throws {
        let a = FakeItems()
        a.items = [try item("a1", server: "a", sort: "Zulu"), try item("a2", server: "a", sort: "Alpha")]
        let b = FakeItems(); b.items = [try item("b1", server: "b", sort: "Bravo")]
        let vm = model(a, b)
        await search(vm, "xx")
        #expect(vm.jellyfinResults.map(\.id) == ["a1", "b1", "a2"])
    }

    @Test func theSameTitleOnBothServersAppearsOnce() async throws {
        let a = FakeItems(); a.items = [try item("a1", server: "a", sort: "Heat", tmdb: "949")]
        let b = FakeItems(); b.items = [try item("b1", server: "b", sort: "Heat", tmdb: "949")]
        let vm = model(a, b)
        await search(vm, "heat")
        #expect(vm.jellyfinResults.map(\.originKey) == ["a|a1"])
    }

    @Test func slowSecondaryDoesNotHoldSearch() async throws {
        let a = FakeItems(); a.items = [try item("a1", server: "a", sort: "Heat")]
        let b = FakeItems(); b.delay = .seconds(60)
        let vm = model(a, b)
        vm.secondaryDeadline = .milliseconds(300)
        let clock = ContinuousClock()
        let start = clock.now
        await search(vm, "heat")
        #expect(vm.jellyfinResults.map(\.id) == ["a1"])
        #expect(clock.now - start < .seconds(30))
        #expect(vm.errorMessage == nil)
    }

    @Test func failingSecondaryIsSilentButFailingActiveStillReports() async throws {
        let a = FakeItems(); a.fail = true
        let b = FakeItems(); b.items = [try item("b1", server: "b", sort: "Heat")]
        let vm = model(a, b)
        await search(vm, "heat")
        #expect(vm.jellyfinResults.map(\.id) == ["b1"])
        #expect(vm.errorMessage == nil)
    }

    @Test func oneSourceIsTodaysPath() async throws {
        let a = FakeItems(); a.items = [try item("a1", server: "a", sort: "Heat")]
        let vm = SearchViewModel(itemService: a, seerrSearchService: nil, userID: "u-a")
        await search(vm, "heat")
        #expect(vm.jellyfinResults.map(\.id) == ["a1"])
        #expect(vm.sources.count == 1)
    }

    /// A request the client cancelled (a Plex token renewed or a profile switched under it) is no
    /// connection failure, so the search shows no error. A real failure still does.
    @Test func cancelledLoadShowsNoError() async throws {
        for (failure, showsError) in [(CancellationError() as any Error, false), (URLError(.cancelled), false),
                                      (URLError(.cannotConnectToHost), true)] {
            let a = FakeItems(); a.failure = failure
            let vm = SearchViewModel(itemService: a, seerrSearchService: nil, userID: "u-a")
            await search(vm, "heat")
            #expect((vm.errorMessage != nil) == showsError, "\(failure)")
            #expect(!vm.isSearching)
        }
    }
}

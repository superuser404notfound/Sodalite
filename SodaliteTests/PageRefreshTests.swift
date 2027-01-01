import Testing
import Foundation
@testable import Sodalite

/// Sodalite#295: pages keep themselves current, by one shared rule.
@MainActor
struct PageRefreshTests {
    private struct Boom: Error {}

    // MARK: - Clock

    @Test func aPageGoesStaleAfterAMinute() {
        let clock = PageRefreshClock()
        let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
        // Never read: the page's own first load is on its way.
        #expect(!clock.isStale(now: start))
        clock.markFresh(now: start)
        #expect(!clock.isStale(now: start.addingTimeInterval(60)))
        #expect(clock.isStale(now: start.addingTimeInterval(61)))
    }

    @Test(arguments: [(0.0, 300.0), (200, 100), (290, 30), (4000, 30), (-9000, 300)])
    func theIdleWaitStaysWithinBounds(age: Double, wait: Double) {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        #expect(PageRefreshPolicy.secondsUntilIdle(checkedAt: now.addingTimeInterval(-age), now: now) == wait)
    }

    @Test func anAskedReloadRunsAfterARunningOneAndOthersJoinIt() async {
        let clock = PageRefreshClock()
        var reasons: [PageRefreshReason] = []
        let (gate, open) = AsyncStream<Void>.makeStream()
        let (started, didStart) = AsyncStream<Void>.makeStream()
        clock.reload = { reason in
            reasons.append(reason)
            guard reason == .idle else { return }
            didStart.yield()
            for await _ in gate { break }
        }
        let idle = Task { await clock.run(.idle) }
        for await _ in started { break }
        let returned = Task { await clock.run(.returned) }
        let asked = Task { await clock.run(.asked) }
        open.yield()
        await idle.value
        await returned.value
        await asked.value
        #expect(reasons == [.idle, .asked])
    }

    // MARK: - Detail pages

    private final class Items: ItemsBackend, @unchecked Sendable {
        var detail: MediaItem?
        var seasons: [MediaItem] = []
        var episodes: [String: [MediaItem]] = [:]
        var members: [MediaItem] = []
        var duringEpisodes: (@MainActor () -> Void)?

        func getItemDetail(userID: String, itemID: String) async throws -> MediaItem {
            guard let detail else { throw Boom() }
            return detail
        }
        func getSeasons(seriesID: String, userID: String) async throws -> Page<MediaItem> {
            Page(items: seasons, total: seasons.count)
        }
        func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> Page<MediaItem> {
            let items = episodes[seasonID] ?? []
            await duringEpisodes?()
            return Page(items: items, total: items.count)
        }
        func getLocalTrailers(userID: String, itemID: String) async throws -> [MediaItem] { [] }
        func getSpecialFeatures(userID: String, itemID: String) async throws -> [MediaItem] { [] }
        func getSimilarItems(itemID: String, userID: String, limit: Int) async throws -> Page<MediaItem> { throw Boom() }
        func getPlaylistItems(playlistID: String, userID: String, startIndex: Int, limit: Int) async throws -> Page<MediaItem> {
            throw Boom()
        }
        func setFavorite(userID: String, itemID: String, isFavorite: Bool) async throws {}
        func setPlayed(userID: String, itemID: String, isPlayed: Bool) async throws {}
        func setRating(userID: String, itemID: String, rating: Double?) async throws {}
        func clearPlaybackPosition(userID: String, itemID: String) async throws {}
        func getCollectionItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
            Page(items: members, total: members.count)
        }
        func findByTmdbID(userID: String, tmdbID: Int, searchTerm: String?) async throws -> MediaItem? { nil }
        func findByProviderIDs(
            userID: String, tmdbID: Int?, tvdbID: Int?, imdbID: String?, kinds: [MediaKind], searchTerm: String?
        ) async throws -> MediaItem? { nil }
        func searchPersons(userID: String, name: String, limit: Int) async throws -> [MediaItem] { [] }
        func deleteItem(itemID: String) async throws {}
    }

    private func item(_ id: String, _ type: String, name: String = "x", season: String? = nil) throws -> MediaItem {
        let seasonField = season.map { ",\"SeasonId\":\"\($0)\"" } ?? ""
        return try JSONDecoder().decodeJellyfinItem(
            from: Data("{\"Id\":\"\(id)\",\"Name\":\"\(name)\",\"Type\":\"\(type)\"\(seasonField)}".utf8))
    }

    private func page(_ item: MediaItem, _ service: Items) async -> DetailViewModel {
        let vm = DetailViewModel(
            item: item, itemService: service, imageService: ArtworkService(baseURLProvider: { nil }), userID: "u")
        await vm.loadFullDetail()
        return vm
    }

    @Test func aMovieTakesTheServersValuesWithoutASpinner() async throws {
        let service = Items()
        service.detail = try item("m", "Movie", name: "Old")
        let vm = await page(try #require(service.detail), service)

        service.detail = try item("m", "Movie", name: "New")
        await vm.refreshInPlace()
        #expect(vm.item.name == "New")
        #expect(!vm.isLoading)

        // An unreachable server leaves the page as it was.
        service.detail = nil
        await vm.refreshInPlace()
        #expect(vm.item.name == "New")
    }

    @Test func aNewEpisodeShowsUpInTheSeasonOnScreen() async throws {
        let service = Items()
        let show = try item("s", "Series")
        service.detail = show
        service.seasons = [try item("s1", "Season"), try item("s2", "Season")]
        service.episodes = ["s1": [try item("e1", "Episode", season: "s1")], "s2": [try item("e9", "Episode", season: "s2")]]
        let vm = await page(show, service)
        await vm.loadEpisodes(seasonID: "s2")

        service.episodes["s2"]?.append(try item("e10", "Episode", season: "s2"))
        service.seasons.append(try item("s3", "Season"))
        await vm.refreshInPlace()

        #expect(vm.selectedSeasonID == "s2")
        #expect(vm.episodes.map(\.id) == ["e9", "e10"])
        #expect(vm.seasons.map(\.id) == ["s1", "s2", "s3"])
        #expect(!vm.isLoadingEpisodes)
    }

    @Test func aStopThatLandsMeanwhileWinsOverTheOlderAnswer() async throws {
        let service = Items()
        let show = try item("s", "Series")
        service.detail = show
        service.seasons = [try item("s1", "Season")]
        service.episodes = ["s1": [try item("e1", "Episode", season: "s1")]]
        let vm = await page(show, service)
        await vm.loadEpisodes(seasonID: "s1")

        service.duringEpisodes = { vm.applyPlaybackPosition(itemID: "e1", position: .seconds(90)) }
        await vm.refreshInPlace()
        #expect(vm.episodes.first?.userState?.position == .seconds(90))
    }

    /// Marked unwatched here, then started on the phone: the server's position counts again.
    @Test func aSettledMarkGivesWayToTheServer() async throws {
        let service = Items()
        let show = try item("s", "Series")
        service.detail = show
        service.seasons = [try item("s1", "Season")]
        let episode = try item("e1", "Episode", season: "s1")
        service.episodes = ["s1": [episode]]
        let vm = await page(show, service)
        await vm.loadEpisodes(seasonID: "s1")
        await vm.setEpisodePlayed(episode, isPlayed: false)
        #expect(vm.wasMarkedPlayedInSession(episode))

        var started = episode
        var state = started.userState ?? .none
        state.position = .seconds(1200)
        started.applyUserState(state)
        service.episodes["s1"] = [started]
        await vm.refreshInPlace()

        let shown = try #require(vm.episodes.first)
        #expect(!vm.wasMarkedPlayedInSession(shown))
        #expect(vm.effectiveState(of: shown).position == .seconds(1200))
    }

    @Test func aCollectionKeepsItsListWhenTheServerIsGone() async throws {
        let service = Items()
        let box = try item("b", "BoxSet")
        service.detail = box
        service.members = [try item("m1", "Movie")]
        let vm = await page(box, service)
        #expect(vm.collectionItems.map(\.id) == ["m1"])

        service.members.append(try item("m2", "Movie"))
        await vm.refreshInPlace()
        #expect(vm.collectionItems.map(\.id) == ["m1", "m2"])
        #expect(vm.collectionPlayQueue.map(\.id) == ["m1", "m2"])
    }
}

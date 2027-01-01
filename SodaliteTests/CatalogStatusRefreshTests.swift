import Testing
import Foundation
@testable import Sodalite

/// The Discover rows' badges kept the status of their first load until a restart: a title just
/// requested showed no badge, one that became available still read "requested".
@MainActor
struct CatalogStatusRefreshTests {
    private struct Boom: Error {}

    private static func media(_ id: Int, _ type: SeerrMediaType = .movie, status: SeerrMediaStatus? = nil) -> SeerrMedia {
        var media = SeerrMedia.stub(tmdbID: id, mediaType: type)
        media.mediaInfo = status.map { SeerrMediaInfo(id: id, tmdbId: id, status: $0, requests: nil, seasons: nil, jellyfinMediaId: nil) }
        return media
    }

    // MARK: - Merge

    @Test func patchesOnlyTheStatusAndKeepsTheShownOrder() throws {
        let shown = [Self.media(1), Self.media(2), Self.media(3)]
        // Trending reshuffled and dropped a title between the two fetches.
        let fresh = [Self.media(3), Self.media(2, status: .pending), Self.media(4, status: .available)]

        let patched = try #require(SeerrMediaStatusMerge.patched(shown, with: fresh))

        #expect(patched.map(\.stableKey) == shown.map(\.stableKey))
        #expect(patched.map { $0.mediaInfo?.status } == [nil, .pending, nil])
    }

    @Test func unchangedStatusesLeaveTheRowAlone() {
        let shown = [Self.media(1, status: .pending), Self.media(2)]
        let fresh = [Self.media(2), Self.media(1, status: .pending)]
        #expect(SeerrMediaStatusMerge.patched(shown, with: fresh) == nil)
    }

    @Test func aTitleMissingFromTheFreshPagesKeepsItsBadge() {
        #expect(SeerrMediaStatusMerge.patched([Self.media(1, status: .available)], with: []) == nil)
    }

    @Test func aMovieAndAShowSharingATMDBIdStayApart() throws {
        let shown = [Self.media(7, .movie), Self.media(7, .tv)]
        let patched = try #require(SeerrMediaStatusMerge.patched(shown, with: [Self.media(7, .tv, status: .available)]))
        #expect(patched.map { $0.mediaInfo?.status } == [nil, .available])
    }

    @Test func aStatusCanGoAwayToo() throws {
        // A request deleted from the detail page clears the badge.
        let patched = try #require(SeerrMediaStatusMerge.patched([Self.media(1, status: .pending)], with: [Self.media(1)]))
        #expect(patched.first?.mediaInfo == nil)
    }

    // MARK: - Policy

    @Test(arguments: [
        // (seconds since sync or nil, dirty, hidden, expected)
        (nil, true, false, false),        // first load still in flight
        (30.0, false, false, false),      // fresh, a tab return leaves it
        (121.0, false, false, true),      // past the window
        (1.0, true, false, true),         // a known change skips the window
        (3600.0, true, true, false),      // hidden waits, even dirty
    ] as [(Double?, Bool, Bool, Bool)])
    func policy(age: Double?, dirty: Bool, hidden: Bool, expected: Bool) {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let synced = age.map { now.addingTimeInterval(-$0) }
        #expect(CatalogStatusRefreshPolicy.shouldRefresh(syncedAt: synced, dirty: dirty, hidden: hidden, now: now) == expected)
    }

    // MARK: - View model

    private final class Discover: SeerrDiscoverServiceProtocol, @unchecked Sendable {
        var trendingPages: [Int: [SeerrMedia]] = [:]
        var failTrending = false
        var trendingCalls: [Int] = []
        /// Runs once, while the next trending fetch is in flight: an event landing mid-load or mid-pass.
        var beforeTrending: (@MainActor () async -> Void)?

        private func page(_ items: [SeerrMedia], _ page: Int, of total: Int) -> SeerrDiscoverResult {
            SeerrDiscoverResult(page: page, totalPages: total, totalResults: items.count, results: items)
        }

        func trending(page: Int) async throws -> SeerrDiscoverResult {
            trendingCalls.append(page)
            // The answer is what the server held when asked; the hook's change comes after it.
            let answer = self.page(trendingPages[page] ?? [], page, of: 3)
            let hook = beforeTrending
            beforeTrending = nil
            await hook?()
            if failTrending { throw Boom() }
            return answer
        }
        func popularMovies(page: Int) async throws -> SeerrDiscoverResult { self.page([], page, of: 1) }
        func popularTV(page: Int) async throws -> SeerrDiscoverResult { self.page([], page, of: 1) }
        func upcomingMovies(page: Int) async throws -> SeerrDiscoverResult { self.page([], page, of: 1) }
        func upcomingTV(page: Int) async throws -> SeerrDiscoverResult { self.page([], page, of: 1) }
        func moviesByGenre(genreID: Int, page: Int) async throws -> SeerrDiscoverResult { throw Boom() }
        func tvByGenre(genreID: Int, page: Int) async throws -> SeerrDiscoverResult { throw Boom() }
        func moviesByStudio(studioID: Int, page: Int) async throws -> SeerrDiscoverResult { throw Boom() }
        func tvByNetwork(networkID: Int, page: Int) async throws -> SeerrDiscoverResult { throw Boom() }
        func moviesByWatchProvider(providerID: Int, region: String, page: Int) async throws -> SeerrDiscoverResult { throw Boom() }
        func tvByWatchProvider(providerID: Int, region: String, page: Int) async throws -> SeerrDiscoverResult { throw Boom() }
        func movieGenres() async throws -> [SeerrGenreSlide] { throw Boom() }
        func tvGenres() async throws -> [SeerrGenreSlide] { throw Boom() }
    }

    private final class Media: SeerrMediaServiceProtocol, @unchecked Sendable {
        func movieDetail(tmdbID: Int) async throws -> SeerrMovieDetail { throw Boom() }
        func tvDetail(tmdbID: Int) async throws -> SeerrTVDetail { throw Boom() }
        func tvSeasonDetail(tmdbID: Int, seasonNumber: Int) async throws -> SeerrSeasonDetail { throw Boom() }
        func collection(collectionID: Int) async throws -> SeerrCollection { throw Boom() }
        func recommendations(mediaType: SeerrMediaType, tmdbID: Int) async throws -> [SeerrMedia] { [] }
        func similar(mediaType: SeerrMediaType, tmdbID: Int) async throws -> [SeerrMedia] { [] }
        func ratings(mediaType: SeerrMediaType, tmdbID: Int) async throws -> SeerrRatings { throw Boom() }
        func personDetail(tmdbID: Int) async throws -> SeerrPersonDetail { throw Boom() }
        func personCredits(tmdbID: Int) async throws -> SeerrPersonCredits { throw Boom() }
        func removeMovieFromRadarr(tmdbID: Int) async throws -> Bool { true }
        func removeSeriesFromSonarr(tmdbID: Int) async throws -> Bool { true }
    }

    private final class Requests: SeerrRequestServiceProtocol, @unchecked Sendable {
        func createRequest(mediaType: SeerrMediaType, tmdbID: Int, seasons: [Int]?, serverID: Int?, profileID: Int?, rootFolder: String?, languageProfileID: Int?, tags: [Int]?) async throws -> SeerrRequest { throw Boom() }
        func myRequests(userID: Int, take: Int, skip: Int, sort: SeerrRequestSort) async throws -> SeerrRequestsResult { throw Boom() }
        func allRequests(filter: SeerrRequestFilter, take: Int, skip: Int) async throws -> SeerrRequestsResult { throw Boom() }
        func approveRequest(requestID: Int) async throws -> SeerrRequest { throw Boom() }
        func retryRequest(requestID: Int) async throws -> SeerrRequest { throw Boom() }
        func declineRequest(requestID: Int) async throws -> SeerrRequest { throw Boom() }
        func deleteRequest(requestID: Int) async throws { throw Boom() }
        func updateRequest(requestID: Int, body: SeerrRequestUpdateBody) async throws -> SeerrRequest { throw Boom() }
    }

    private func loadedModel(_ discover: Discover) async -> CatalogViewModel {
        discover.trendingPages = [1: [Self.media(1), Self.media(2)], 2: [Self.media(3)]]
        let vm = CatalogViewModel(discoverService: discover, requestService: Requests(), mediaService: Media())
        await vm.loadDiscover()
        await vm.loadMore(row: .trending)
        return vm
    }

    @Test func aRefreshPatchesEveryLoadedPageInPlace() async {
        let discover = Discover()
        let vm = await loadedModel(discover)
        // Page 1 reshuffled; title 1 got requested, title 3 on page 2 became available.
        discover.trendingPages = [1: [Self.media(2), Self.media(1, status: .pending)], 2: [Self.media(3, status: .available)]]
        discover.trendingCalls = []

        await vm.refreshDiscoverStatusesIfDue(hidden: false, dirty: true)

        #expect(discover.trendingCalls == [1, 2])
        #expect(vm.trending.items.map(\.id) == [1, 2, 3])
        #expect(vm.trending.items.map { $0.mediaInfo?.status } == [.pending, nil, .available])
        #expect(vm.trending.currentPage == 2)
        #expect(vm.isLoadingDiscover == false)
    }

    @Test func anAskedReloadTakesTheServersOrderAndNewTitles() async {
        let discover = Discover()
        let vm = await loadedModel(discover)
        discover.trendingPages = [1: [Self.media(9), Self.media(2)], 2: [Self.media(2), Self.media(1)]]

        await vm.reloadDiscoverInPlace()

        #expect(vm.trending.items.map(\.id) == [9, 2, 1])
        #expect(vm.trending.currentPage == 2)
        #expect(!vm.isLoadingDiscover)
    }

    @Test func anAskedReloadTakesANewBadgeWhenTheOrderIsTheSame() async {
        let discover = Discover()
        let vm = await loadedModel(discover)
        discover.trendingPages = [1: [Self.media(1, status: .available), Self.media(2)], 2: [Self.media(3)]]
        await vm.reloadDiscoverInPlace()
        #expect(vm.trending.items.map(\.id) == [1, 2, 3])
        #expect(vm.trending.items.first?.mediaInfo?.status == .available)
    }

    @Test func anAskedReloadTakesARowThatGotShorter() async {
        let discover = Discover()
        let vm = await loadedModel(discover)
        discover.trendingPages = [1: [Self.media(1)], 2: [Self.media(3)]]
        await vm.reloadDiscoverInPlace()
        #expect(vm.trending.items.map(\.id) == [1, 3])
    }

    @Test func aFailedAskedReloadKeepsTheRows() async {
        let discover = Discover()
        let vm = await loadedModel(discover)
        discover.failTrending = true
        await vm.reloadDiscoverInPlace()
        #expect(vm.trending.items.map(\.id) == [1, 2, 3])
    }

    @Test func rowsCountAsOldAfterAnHour() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        #expect(!CatalogStatusRefreshPolicy.rowsAreOld(loadedAt: nil, now: now))
        #expect(!CatalogStatusRefreshPolicy.rowsAreOld(loadedAt: now.addingTimeInterval(-3600), now: now))
        #expect(CatalogStatusRefreshPolicy.rowsAreOld(loadedAt: now.addingTimeInterval(-3601), now: now))
    }

    @Test func aFreshRowIsNotRefetchedOnAReturn() async {
        let discover = Discover()
        let vm = await loadedModel(discover)
        discover.trendingCalls = []

        await vm.refreshDiscoverStatusesIfDue(hidden: false)

        #expect(discover.trendingCalls.isEmpty)
    }

    @Test func aFailedRefreshStaysDueAndKeepsTheRow() async {
        let discover = Discover()
        let vm = await loadedModel(discover)
        discover.failTrending = true

        await vm.refreshDiscoverStatusesIfDue(hidden: false, dirty: true)
        #expect(vm.trending.items.map(\.id) == [1, 2, 3])

        discover.failTrending = false
        discover.trendingPages = [1: [Self.media(1, status: .available)]]
        await vm.refreshDiscoverStatusesIfDue(hidden: false)
        #expect(vm.trending.items.first?.mediaInfo?.status == .available)
    }

    @Test func aHiddenCatalogHoldsTheChangeUntilShown() async {
        let discover = Discover()
        let vm = await loadedModel(discover)
        discover.trendingPages = [1: [Self.media(1, status: .pending)]]
        discover.trendingCalls = []

        await vm.refreshDiscoverStatusesIfDue(hidden: true, dirty: true)
        #expect(discover.trendingCalls.isEmpty)

        await vm.refreshDiscoverStatusesIfDue(hidden: false)
        #expect(vm.trending.items.first?.mediaInfo?.status == .pending)
    }

    @Test func aChangeDuringTheFirstLoadIsNotLost() async {
        let discover = Discover()
        discover.trendingPages = [1: [Self.media(1)]]
        let vm = CatalogViewModel(discoverService: discover, requestService: Requests(), mediaService: Media())
        discover.beforeTrending = {
            // Title 1 gets requested while the first page is on its way.
            discover.trendingPages = [1: [Self.media(1, status: .pending)]]
            await vm.refreshDiscoverStatusesIfDue(hidden: false, dirty: true)
        }
        await vm.loadDiscover()

        #expect(discover.trendingCalls == [1, 1])
        #expect(vm.trending.items.first?.mediaInfo?.status == .pending)
    }

    @Test func aLateOlderLoadDoesNotOverwriteTheNewerRows() async {
        let discover = Discover()
        discover.trendingPages = [1: [Self.media(1)]]
        let vm = CatalogViewModel(discoverService: discover, requestService: Requests(), mediaService: Media())
        discover.beforeTrending = {
            // A Retry starts a second load while the first one's answer is still out.
            discover.trendingPages = [1: [Self.media(9)]]
            await vm.loadDiscover()
        }
        await vm.loadDiscover()

        #expect(vm.trending.items.map(\.id) == [9])
        #expect(vm.isLoadingDiscover == false)
    }

    @Test func aCatalogCoveredMidRefreshStopsAndKeepsTheChange() async {
        let discover = Discover()
        let vm = await loadedModel(discover)
        discover.trendingPages = [1: [Self.media(1, status: .pending)], 2: [Self.media(3, status: .available)]]
        discover.trendingCalls = []
        discover.beforeTrending = {
            await vm.refreshDiscoverStatusesIfDue(hidden: true, dirty: true)
        }

        await vm.refreshDiscoverStatusesIfDue(hidden: false, dirty: true)
        #expect(discover.trendingCalls == [1])

        await vm.refreshDiscoverStatusesIfDue(hidden: false)
        #expect(discover.trendingCalls == [1, 1, 2])
        #expect(vm.trending.items.map { $0.mediaInfo?.status } == [.pending, nil, .available])
    }
}

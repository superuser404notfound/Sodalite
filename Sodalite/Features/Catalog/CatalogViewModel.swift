import Foundation
import Observation

@MainActor
@Observable
final class CatalogViewModel {

    struct PagedSection {
        var items: [SeerrMedia] = []
        var currentPage: Int = 0
        var totalPages: Int = 1
        var isLoading = false

        var hasMore: Bool { currentPage < totalPages }
    }

    var trending = PagedSection()
    var popularMovies = PagedSection()
    var popularTV = PagedSection()
    var upcomingMovies = PagedSection()
    var upcomingTV = PagedSection()
    /// Genre slider lists from `/discover/genreslider/{movie,tv}`; each entry carries backdrop paths for a hero-image tile.
    var movieGenres: [SeerrGenreSlide] = []
    var tvGenres: [SeerrGenreSlide] = []
    /// Sample backdrop path per network/studio TMDB id, resolved in the background after first discover load (page-1 first-result backdrop).
    var networkBackdrops: [Int: String] = [:]
    var studioBackdrops: [Int: String] = [:]
    /// Provider tiles whose page-1 is known-empty (nothing in the region). Computed once per load (cache + live resolve) to avoid ~41 sync FilterCache disk reads per body render.
    private(set) var hiddenNetworkIDs: Set<Int> = []
    private(set) var hiddenStudioIDs: Set<Int> = []
    var myRequests: [SeerrRequest] = [] {
        didSet { noteQueueEntries(in: myRequests) }
    }
    var isLoadingMoreRequests: Bool = false
    private var myRequestsTotal: Int = 0
    private var myRequestsSkip: Int = 0
    private var myRequestsUserID: Int?

    // MARK: - Admin requests (Phase B)
    /// Via `allRequests(filter:)`; visible only when the SeerrUser has MANAGE_REQUESTS or ADMIN.
    var allRequests: [SeerrRequest] = [] {
        didSet { noteQueueEntries(in: allRequests) }
    }
    var allRequestsFilter: SeerrRequestFilter = .pending
    /// Per-filter total for chip badges; fetched in parallel on load + after each mutation, no full reload.
    var allRequestsCounts: [SeerrRequestFilter: Int] = [:]
    var isLoadingAllRequests: Bool = false
    var isLoadingMoreAllRequests: Bool = false
    /// Toast surface for `CatalogAllRequestsView`; set by the admin actions, consumed via `.onChange`, cleared after a display window.
    enum AdminRequestOutcome: Equatable {
        case approved
        case declined
        case deleted
        case updated
        case failed(message: String)
        case permissionDenied
    }
    var lastAdminRequestOutcome: AdminRequestOutcome?
    private var allRequestsTotal: Int = 0
    private var allRequestsSkip: Int = 0
    /// Bumped by every loadAllRequests; stale responses (e.g. filter-chip tap mid-flight) check it and discard instead of landing in the new filter's list.
    private var allRequestsGeneration = 0
    private let allRequestsPageSize: Int = 50

    /// Per-request enrichment by tmdbID, populated in the background after loadMyRequests so rows swap "#42" placeholders for title/year/poster as detail fetches return.
    var requestMovieDetails: [Int: SeerrMovieDetail] = [:]
    var requestTVDetails: [Int: SeerrTVDetail] = [:]

    var isLoadingDiscover = false
    @ObservationIgnored private var statusesSyncedAt: Date?
    /// When the rows themselves were last taken, not only their badges.
    @ObservationIgnored private var rowsLoadedAt: Date?
    /// A known change (request sent, title available) the Discover rows do not show yet.
    @ObservationIgnored private var statusesDirty = false
    @ObservationIgnored private var isRefreshingStatuses = false
    /// What the view last reported: a pass running when the Catalog gets covered stops at the next page.
    @ObservationIgnored private var isHidden = false
    /// Lets an await that outlived a loadDiscover drop its result instead of writing into the new rows.
    @ObservationIgnored private var discoverGeneration = 0
    var isLoadingRequests = false
    var errorMessage: String?
    /// The admin queue's own load failure. It used to land in `errorMessage`, which this view never
    /// reads, so a failed load looked like an empty queue (CAT-206).
    var allRequestsError: String?

    private let discoverService: SeerrDiscoverServiceProtocol
    private let requestService: SeerrRequestServiceProtocol
    private let mediaService: SeerrMediaServiceProtocol
    /// Scope for the cached discover pages. Seerr's data is TMDB-shaped, but its session is per Jellyfin identity, so the pages belong to one profile like the Home tiles do. nil leaves them uncached.
    private let cacheIdentity: CacheIdentity?
    /// Asks the library whether it already holds a file of what was requested; nil when it could not be
    /// asked. Without a check at all (no library user), the lists go by Seerr alone.
    typealias LibraryCheck = (SeerrRequest, SeerrRequestedTitle) async -> Bool?
    private let libraryCheck: LibraryCheck?
    private let sightings: SeerrQueueSightings

    init(
        discoverService: SeerrDiscoverServiceProtocol,
        requestService: SeerrRequestServiceProtocol,
        mediaService: SeerrMediaServiceProtocol,
        cacheIdentity: CacheIdentity? = nil,
        libraryCheck: LibraryCheck? = nil,
        sightings: SeerrQueueSightings? = nil
    ) {
        self.discoverService = discoverService
        self.requestService = requestService
        self.mediaService = mediaService
        self.cacheIdentity = cacheIdentity
        self.libraryCheck = libraryCheck
        self.sightings = sightings ?? SeerrQueueSightings()
    }

    // MARK: - Request enrichment

    func title(for request: SeerrRequest) -> String? {
        guard let tmdbID = request.media?.tmdbId else { return nil }
        switch request.type {
        case .movie:  return requestMovieDetails[tmdbID]?.title
        case .tv:     return requestTVDetails[tmdbID]?.name
        case .person, .unknown: return nil
        }
    }

    func year(for request: SeerrRequest) -> String? {
        guard let tmdbID = request.media?.tmdbId else { return nil }
        switch request.type {
        case .movie:  return requestMovieDetails[tmdbID]?.displayYear
        case .tv:     return requestTVDetails[tmdbID]?.displayYear
        case .person, .unknown: return nil
        }
    }

    private func noteQueueEntries(in requests: [SeerrRequest], at now: Date = .now) {
        for request in requests where request.downloadProgress != nil {
            sightings.note(request, at: now)
        }
    }

    /// Nil keeps Seerr's status, also until the title's detail fetch lands. "No source found" waits for the
    /// library to answer that it does not hold the title: a download that ran while the app was closed left
    /// no queue sighting here. A date only gives way once the library does hold it: Radarr can find a film
    /// before the first home release TMDB knows of.
    func wait(for request: SeerrRequest, now: Date = .now) -> SeerrWait? {
        let wait = waitBeforeLibraryCheck(for: request, now: now)
        guard libraryCheck != nil else { return wait }
        let holdsFile = libraryAnswers[request.id]?.holdsFile
        return wait == .notFound ? (holdsFile == false ? wait : nil) : (holdsFile == true ? nil : wait)
    }

    private func waitBeforeLibraryCheck(for request: SeerrRequest, now: Date = .now) -> SeerrWait? {
        let lastSeen = sightings.lastSeen(request)
        switch requestedTitle(of: request) {
        case .movie(let movie): return request.movieWait(homeRelease: movie.homeRelease, queueLastSeen: lastSeen, now: now)
        case .series(let show): return request.seriesWait(show: show, queueLastSeen: lastSeen, now: now)
        case nil: return nil
        }
    }

    private func requestedTitle(of request: SeerrRequest) -> SeerrRequestedTitle? {
        guard let tmdbID = request.media?.tmdbId else { return nil }
        switch request.type {
        case .movie: return requestMovieDetails[tmdbID].map(SeerrRequestedTitle.movie)
        case .tv: return requestTVDetails[tmdbID].map(SeerrRequestedTitle.series)
        case .person, .unknown: return nil
        }
    }

    /// By request, not title: two requests for one series ask about different seasons.
    private var libraryAnswers: [Int: (holdsFile: Bool, at: Date)] = [:]
    @ObservationIgnored private var libraryChecksRunning: Set<Int> = []
    private static let libraryAnswerLifetime: TimeInterval = 10 * 60

    /// Only rows that would show a wait cost a lookup. A failed one drops the previous answer: the
    /// row is back on Processing until the next refresh asks again.
    func checkLibrary(for requests: [SeerrRequest], now: Date = .now) async {
        guard let libraryCheck else { return }
        for request in requests {
            guard let title = requestedTitle(of: request),
                  waitBeforeLibraryCheck(for: request, now: now) != nil,
                  !libraryChecksRunning.contains(request.id) else { continue }
            if let answer = libraryAnswers[request.id], now.timeIntervalSince(answer.at) < Self.libraryAnswerLifetime {
                continue
            }
            libraryChecksRunning.insert(request.id)
            libraryAnswers[request.id] = await libraryCheck(request, title).map { (holdsFile: $0, at: now) }
            libraryChecksRunning.remove(request.id)
        }
    }

    func posterURL(for request: SeerrRequest) -> URL? {
        guard let tmdbID = request.media?.tmdbId else { return nil }
        let path: String?
        switch request.type {
        case .movie:  path = requestMovieDetails[tmdbID]?.posterPath
        case .tv:     path = requestTVDetails[tmdbID]?.posterPath
        case .person, .unknown: path = nil
        }
        return SeerrImageURL.poster(path: path, size: .w342)
    }

    func loadDiscover() async {
        // First-page bulk load of every row in parallel; later pages via loadMore(row:) on demand.
        isLoadingDiscover = true
        errorMessage = nil
        discoverGeneration &+= 1
        let generation = discoverGeneration
        // Cleared before the fetch, not after: a change landing while the rows load is newer than them.
        statusesDirty = false

        trending = PagedSection()
        popularMovies = PagedSection()
        popularTV = PagedSection()
        upcomingMovies = PagedSection()
        upcomingTV = PagedSection()

        do {
            async let trendingTask = discoverService.trending(page: 1)
            async let moviesTask = discoverService.popularMovies(page: 1)
            async let tvTask = discoverService.popularTV(page: 1)
            async let upcomingMoviesTask = discoverService.upcomingMovies(page: 1)
            async let upcomingTVTask = discoverService.upcomingTV(page: 1)

            let (t, m, tv, um, ut) = try await (
                trendingTask, moviesTask, tvTask,
                upcomingMoviesTask, upcomingTVTask
            )
            // A Retry or reconnect started a newer load meanwhile; its rows and flags are the ones that count.
            guard generation == discoverGeneration else { return }
            trending = PagedSection(items: t.results, currentPage: 1, totalPages: t.totalPages)
            popularMovies = PagedSection(items: m.results, currentPage: 1, totalPages: m.totalPages)
            popularTV = PagedSection(items: tv.results, currentPage: 1, totalPages: tv.totalPages)
            upcomingMovies = PagedSection(items: um.results, currentPage: 1, totalPages: um.totalPages)
            upcomingTV = PagedSection(items: ut.results, currentPage: 1, totalPages: ut.totalPages)
            statusesSyncedAt = .now
            rowsLoadedAt = .now
        } catch {
            guard generation == discoverGeneration else { return }
            errorMessage = ErrorText.user(for: error)
        }

        // Best-effort background loads; failures just leave rows plain, don't poison the discover screen.
        Task { await loadGenres() }
        Task { await loadProviderBackdrops() }

        // A request sent or a title made available while the rows loaded.
        isLoadingDiscover = false
        if statusesDirty { await refreshDiscoverStatusesIfDue(hidden: isHidden) }
    }

    private func loadGenres() async {
        async let movieTask = try? discoverService.movieGenres()
        async let tvTask = try? discoverService.tvGenres()
        let (movie, tv) = await (movieTask, tvTask)
        if let movie { movieGenres = movie }
        if let tv { tvGenres = tv }
    }

    private func loadProviderBackdrops() async {
        // One fetch per provider/studio, doing two jobs: (1) pull a sample backdrop (page 1, default sort) for the tile hero image; (2) persist page 1 to FilterCache under the exact key CatalogDiscoverView's empty-tile-hide filter checks, so region-empty providers (Hulu/Peacock outside US, Hotstar outside India) drop on first render instead of after one tap.
        // Watch-provider streamers fetch movies + tv in parallel and merge (same shape as a tile tap, so the cache hit is exact); broadcast-only entries (ABC, NBC, CBS) fall back to the TV-network endpoint.
        let region = Locale.current.region?.identifier ?? "US"

        // Seed hide sets from cache so tiles known-empty from a prior session disappear on first render before the live resolve lands.
        var hiddenNetworks: Set<Int> = []
        for provider in CatalogProviders.networks {
            let key: String
            if let id = provider.tmdbWatchProviderID {
                key = FilterCacheKey.Catalog.streamingService(watchProviderID: id, region: region)
            } else {
                key = FilterCacheKey.Catalog.tvNetwork(id: provider.id)
            }
            if let identity = cacheIdentity,
               let cached = FilterCache.shared.catalogPage(filterKey: key, identity: identity),
               cached.items.isEmpty {
                hiddenNetworks.insert(provider.id)
            }
        }
        hiddenNetworkIDs = hiddenNetworks
        var hiddenStudios: Set<Int> = []
        for provider in CatalogProviders.studios {
            let key = FilterCacheKey.Catalog.movieStudio(id: provider.id)
            if let identity = cacheIdentity,
               let cached = FilterCache.shared.catalogPage(filterKey: key, identity: identity),
               cached.items.isEmpty {
                hiddenStudios.insert(provider.id)
            }
        }
        hiddenStudioIDs = hiddenStudios

        let results = await withTaskGroup(
            of: ProviderResolveResult.self,
            returning: [ProviderResolveResult].self
        ) { group in
            for provider in CatalogProviders.networks {
                group.addTask { [discoverService] in
                    if let watchID = provider.tmdbWatchProviderID {
                        async let moviesTask = try? discoverService.moviesByWatchProvider(
                            providerID: watchID, region: region, page: 1
                        )
                        async let tvTask = try? discoverService.tvByWatchProvider(
                            providerID: watchID, region: region, page: 1
                        )
                        let (movies, tv) = await (moviesTask, tvTask)
                        let merged = (movies?.results ?? []) + (tv?.results ?? [])
                        let totalPages = max(movies?.totalPages ?? 0, tv?.totalPages ?? 0)
                        var backdrop = merged.first(where: { $0.backdropPath != nil })?.backdropPath
                        if backdrop == nil {
                            // Fallback: TV-network endpoint sometimes carries different items.
                            let fallback = try? await discoverService.tvByNetwork(
                                networkID: provider.id, page: 1
                            )
                            backdrop = fallback?.results.first(where: { $0.backdropPath != nil })?.backdropPath
                        }
                        return ProviderResolveResult(
                            kind: .network,
                            displayID: provider.id,
                            cacheKey: FilterCacheKey.Catalog.streamingService(
                                watchProviderID: watchID, region: region
                            ),
                            items: merged,
                            totalPages: max(totalPages, 1),
                            backdrop: backdrop,
                            fetchFailed: movies == nil && tv == nil
                        )
                    } else {
                        let result = try? await discoverService.tvByNetwork(
                            networkID: provider.id, page: 1
                        )
                        return ProviderResolveResult(
                            kind: .network,
                            displayID: provider.id,
                            cacheKey: FilterCacheKey.Catalog.tvNetwork(id: provider.id),
                            items: result?.results ?? [],
                            totalPages: max(result?.totalPages ?? 1, 1),
                            backdrop: result?.results.first(where: { $0.backdropPath != nil })?.backdropPath,
                            fetchFailed: result == nil
                        )
                    }
                }
            }
            for provider in CatalogProviders.studios {
                group.addTask { [discoverService] in
                    let result = try? await discoverService.moviesByStudio(
                        studioID: provider.id, page: 1
                    )
                    return ProviderResolveResult(
                        kind: .studio,
                        displayID: provider.id,
                        cacheKey: FilterCacheKey.Catalog.movieStudio(id: provider.id),
                        items: result?.results ?? [],
                        totalPages: max(result?.totalPages ?? 1, 1),
                        backdrop: result?.results.first(where: { $0.backdropPath != nil })?.backdropPath,
                        fetchFailed: result == nil
                    )
                }
            }
            var collected: [ProviderResolveResult] = []
            for await item in group { collected.append(item) }
            return collected
        }

        // MainActor sweep: write cache + backdrop once resolved (keeping FilterCache writes off the detached closures dodges async-isolation).
        for result in results {
            // A failed fetch must not persist as a valid empty page (would hide the tile until a successful revisit) nor flip the hide sets.
            guard !result.fetchFailed else { continue }
            if let identity = cacheIdentity {
                FilterCache.shared.setCatalogPage(
                    result.items,
                    totalPages: result.totalPages,
                    filterKey: result.cacheKey,
                    identity: identity
                )
            }
            switch result.kind {
            case .network:
                if result.items.isEmpty {
                    hiddenNetworkIDs.insert(result.displayID)
                } else {
                    hiddenNetworkIDs.remove(result.displayID)
                }
            case .studio:
                if result.items.isEmpty {
                    hiddenStudioIDs.insert(result.displayID)
                } else {
                    hiddenStudioIDs.remove(result.displayID)
                }
            }
            if let backdrop = result.backdrop {
                switch result.kind {
                case .network: networkBackdrops[result.displayID] = backdrop
                case .studio: studioBackdrops[result.displayID] = backdrop
                }
            }
        }
    }

    private struct ProviderResolveResult: Sendable {
        let kind: ProviderKind
        let displayID: Int
        let cacheKey: String
        let items: [SeerrMedia]
        let totalPages: Int
        let backdrop: String?
        let fetchFailed: Bool
    }

    private enum ProviderKind { case network, studio }

    enum DiscoverRow: CaseIterable {
        case trending, movies, tv, upcomingMovies, upcomingTV
    }

    /// Load the next page for one row (on scroll-near-end). Dedupes against current items: Seerr repeats entries across adjacent pages when the list shifts.
    func loadMore(row: DiscoverRow) async {
        var section = section(for: row)
        guard !section.isLoading, section.hasMore else { return }

        section.isLoading = true
        updateSection(row, to: section)

        let generation = discoverGeneration
        let result = try? await fetch(row, page: section.currentPage + 1)
        // Re-read: writing back the pre-await copy would undo a status patch made meanwhile.
        guard generation == discoverGeneration else { return }
        var current = self.section(for: row)
        current.isLoading = false
        if let result {
            let existingKeys = Set(current.items.map(\.stableKey))
            let additions = result.results.filter { !existingKeys.contains($0.stableKey) }
            current.items.append(contentsOf: additions)
            current.currentPage = result.page
            current.totalPages = result.totalPages
        }
        // A failed page is swallowed; page 1 stays visible, a mid-scroll banner would jar.
        updateSection(row, to: current)
    }

    private func fetch(_ row: DiscoverRow, page: Int) async throws -> SeerrDiscoverResult {
        switch row {
        case .trending: try await discoverService.trending(page: page)
        case .movies: try await discoverService.popularMovies(page: page)
        case .tv: try await discoverService.popularTV(page: page)
        case .upcomingMovies: try await discoverService.upcomingMovies(page: page)
        case .upcomingTV: try await discoverService.upcomingTV(page: page)
        }
    }

    // MARK: - Discover statuses

    /// Patches the Discover badges in place (no spinner, no row reset, extra pages kept). A known
    /// change landing mid-refresh sends it round once more; one only due by age does not.
    ///
    /// Rows an hour old are taken whole instead, new titles and order included, so an Apple TV left open
    /// for days does not keep the day it was started. Not on an idle tick: someone may be in a row.
    func refreshDiscoverStatusesIfDue(hidden: Bool, dirty: Bool = false, idle: Bool = false) async {
        isHidden = hidden
        if dirty { statusesDirty = true }
        guard CatalogStatusRefreshPolicy.shouldRefresh(
            syncedAt: statusesSyncedAt, dirty: statusesDirty, hidden: hidden, now: .now
        ) else { return }
        guard !isRefreshingStatuses, !isLoadingDiscover else { return }
        isRefreshingStatuses = true
        defer { isRefreshingStatuses = false }
        repeat {
            // Only a known change stays due after a failed or interrupted pass. One due by age
            // alone waits for the age rule again, or every trigger would refetch every page.
            let hadKnownChange = statusesDirty
            statusesDirty = false
            let takesRows = !idle && CatalogStatusRefreshPolicy.rowsAreOld(loadedAt: rowsLoadedAt, now: .now)
            guard await refreshStatusesOnce(takingRows: takesRows) else {
                statusesDirty = statusesDirty || hadKnownChange
                return
            }
        } while statusesDirty && !isHidden
    }

    /// Pulled down or Cmd-R: the rows as the server lists them now, new titles and order included.
    func reloadDiscoverInPlace() async {
        guard !isLoadingDiscover, !isRefreshingStatuses else { return }
        guard statusesSyncedAt != nil else { return await loadDiscover() }
        isRefreshingStatuses = true
        defer { isRefreshingStatuses = false }
        statusesDirty = false
        if !(await refreshStatusesOnce(takingRows: true)) { statusesDirty = true }
    }

    /// False on a failed page or a superseding reload, so the next trigger retries.
    private func refreshStatusesOnce(takingRows: Bool = false) async -> Bool {
        let generation = discoverGeneration
        let pagesRead = Dictionary(uniqueKeysWithValues: DiscoverRow.allCases.map { ($0, section(for: $0).currentPage) })
        let fetched = await withTaskGroup(of: (DiscoverRow, [SeerrMedia]?).self) { group in
            for row in DiscoverRow.allCases {
                group.addTask { (row, await self.loadedPages(row)) }
            }
            var collected: [(DiscoverRow, [SeerrMedia]?)] = []
            for await item in group { collected.append(item) }
            return collected
        }
        guard generation == discoverGeneration else { return false }
        var complete = true
        for (row, fresh) in fetched {
            guard let fresh else {
                complete = false
                continue
            }
            var current = section(for: row)
            // A page loaded meanwhile is not in `fresh`; patch then, or the row would shrink.
            if takingRows, !fresh.isEmpty, current.currentPage == pagesRead[row] {
                var seen = Set<String>()
                let rows = fresh.filter { seen.insert($0.stableKey).inserted }
                // A title is equal by id alone, so its badge has to be compared as well.
                if rows != current.items || rows.map(\.mediaInfo) != current.items.map(\.mediaInfo) {
                    current.items = rows
                    updateSection(row, to: current)
                }
            } else if let patched = SeerrMediaStatusMerge.patched(current.items, with: fresh) {
                current.items = patched
                updateSection(row, to: current)
            }
        }
        if complete {
            statusesSyncedAt = .now
            if takingRows { rowsLoadedAt = .now }
        }
        return complete
    }

    /// nil if a page failed. Pages in sequence to stay gentle on the shared request limiter.
    private func loadedPages(_ row: DiscoverRow) async -> [SeerrMedia]? {
        let pages = section(for: row).currentPage
        guard pages > 0 else { return [] }
        var results: [SeerrMedia] = []
        for page in 1...pages {
            // Covered meanwhile: stop here, the change stays due until the Catalog shows again.
            guard !isHidden else { return nil }
            guard let result = try? await fetch(row, page: page) else { return nil }
            results.append(contentsOf: result.results)
        }
        return results
    }

    func loadMyRequests(userID: Int) async {
        isLoadingRequests = true
        errorMessage = nil
        myRequestsUserID = userID
        myRequestsSkip = 0
        myRequestsTotal = 0
        defer { isLoadingRequests = false }

        do {
            let result = try await requestService.myRequests(
                userID: userID,
                take: 50,
                skip: 0,
                sort: .added
            )
            myRequests = result.results
            myRequestsTotal = result.pageInfo.results
            myRequestsSkip = result.results.count
            // Background enrichment; list renders immediately with placeholders, swaps to real metadata as fetches return.
            Task { await enrichRequestMetadata(for: result.results) }
        } catch {
            errorMessage = ErrorText.user(for: error)
        }
    }

    /// Next page for "My Requests" (mirrors loadMoreAllRequests): prolific users have more than one
    /// page, so the tab must paginate instead of capping at the first 50.
    func loadMoreMyRequests() async {
        guard let userID = myRequestsUserID,
              myRequests.count < myRequestsTotal,
              !isLoadingMoreRequests,
              !isLoadingRequests else { return }
        isLoadingMoreRequests = true
        defer { isLoadingMoreRequests = false }

        do {
            let result = try await requestService.myRequests(
                userID: userID,
                take: 50,
                skip: myRequestsSkip,
                sort: .added
            )
            // Dedupe against the visible list: Seerr repeats records across adjacent pages when status counts shift between fetches.
            let existing = Set(myRequests.map(\.id))
            let additions = result.results.filter { !existing.contains($0.id) }
            myRequests.append(contentsOf: additions)
            myRequestsTotal = result.pageInfo.results
            myRequestsSkip += result.results.count
            Task { await enrichRequestMetadata(for: additions) }
        } catch {
            // Mid-scroll error stays silent; the visible page remains.
        }
    }

    // MARK: - Live refresh (downloads in flight)

    /// Last `download-sync` schedule read for an admin; reused while its next run is still ahead.
    private var downloadSyncJob: SeerrJob?
    /// Set once the schedule could not be read (old Seerr, proxy, revoked admin): no retry for this
    /// view model, the fixed interval takes over.
    private var downloadSyncJobUnavailable = false

    /// Something in the loaded list is still on its way (see `SeerrRequest.isInFlight`).
    var hasInFlightRequests: Bool {
        myRequests.contains(where: \.isInFlight)
    }

    /// How long to wait before the next `refreshMyRequestsInPlace()`. Admins get a delay aligned on
    /// Seerr's next queue sync; everyone else the fixed fallback.
    func liveRefreshDelay(isAdmin: Bool, now: Date = .now) async -> TimeInterval {
        guard myRequests.contains(where: \.isDownloading) else { return MyRequestsLiveRefresh.settleDelay }
        guard isAdmin, !downloadSyncJobUnavailable else { return MyRequestsLiveRefresh.fallbackDelay }
        if !MyRequestsLiveRefresh.isFresh(downloadSyncJob, now: now) {
            downloadSyncJob = await requestService.downloadSyncJob()
            if downloadSyncJob == nil { downloadSyncJobUnavailable = true }
        }
        return MyRequestsLiveRefresh.nextDelay(job: downloadSyncJob, now: .now)
    }

    /// Re-reads the pages already on screen and swaps them in place: no spinner, no reset, and the
    /// rows keep their ids, so scroll position and tvOS focus survive. Errors are ignored; the next
    /// tick tries again.
    func refreshMyRequestsInPlace(now: Date = .now) async {
        guard let userID = myRequestsUserID,
              !isLoadingRequests,
              !isLoadingMoreRequests else { return }
        let shownIDs = myRequests.map(\.id)
        guard let result = try? await requestService.myRequests(
            userID: userID,
            take: max(shownIDs.count, 50),
            skip: 0,
            sort: .added
        ),
        // A page loaded or a reload landed meanwhile: these rows are older than the list, drop them.
        userID == myRequestsUserID, myRequests.map(\.id) == shownIDs else { return }

        let known = Set(myRequests.map(\.id))
        // Every reading counts as a sighting, also one identical to the last (a paused download).
        noteQueueEntries(in: result.results, at: now)
        if result.results != myRequests {
            myRequests = result.results
        }
        myRequestsTotal = result.pageInfo.results
        myRequestsSkip = result.results.count
        let due = result.results.filter { !known.contains($0.id) || hasOutdatedDetail($0, now: now) }
        Task {
            if !due.isEmpty { await enrichRequestMetadata(for: due, now: now) }
            await checkLibrary(for: myRequests)
        }
    }

    /// Per title, when its detail was last asked for.
    @ObservationIgnored private var detailsAskedAt: [String: Date] = [:]
    private static let detailLifetime: TimeInterval = 6 * 3600

    private static func detailKey(_ request: SeerrRequest) -> String {
        "\(request.type.rawValue)-\(request.media?.tmdbId ?? 0)"
    }

    /// Release dates move, and an Apple TV can keep the app open for weeks. Only titles still on their way
    /// show a date.
    private func hasOutdatedDetail(_ request: SeerrRequest, now: Date) -> Bool {
        guard request.status == .approved, request.mediaStatus != .available,
              let askedAt = detailsAskedAt[Self.detailKey(request)] else { return false }
        return now.timeIntervalSince(askedAt) >= Self.detailLifetime
    }

    private func enrichRequestMetadata(for requests: [SeerrRequest], now: Date = .now) async {
        // Dedupe not-yet-enriched tmdbIDs, then fetch details in parallel; row bodies read through the dicts and update as entries land.
        var movieIDs = Set<Int>()
        var tvIDs = Set<Int>()
        for request in requests {
            guard let tmdbID = request.media?.tmdbId else { continue }
            let outdated = hasOutdatedDetail(request, now: now)
            switch request.type {
            case .movie:
                if requestMovieDetails[tmdbID] == nil || outdated { movieIDs.insert(tmdbID) }
            case .tv:
                if requestTVDetails[tmdbID] == nil || outdated { tvIDs.insert(tmdbID) }
            case .person, .unknown:
                break
            }
        }
        for request in requests {
            guard let tmdbID = request.media?.tmdbId, movieIDs.contains(tmdbID) || tvIDs.contains(tmdbID) else { continue }
            detailsAskedAt[Self.detailKey(request)] = now
        }

        await withTaskGroup(of: Void.self) { group in
            for id in movieIDs {
                group.addTask { [weak self] in
                    guard let detail = try? await self?.mediaService.movieDetail(tmdbID: id) else { return }
                    await MainActor.run {
                        self?.requestMovieDetails[id] = detail
                    }
                }
            }
            for id in tvIDs {
                group.addTask { [weak self] in
                    guard let detail = try? await self?.mediaService.tvDetail(tmdbID: id) else { return }
                    await MainActor.run {
                        self?.requestTVDetails[id] = detail
                    }
                }
            }
        }
        await checkLibrary(for: requests)
    }

    /// A detail page saw a newer state for a title: carry it onto the Discover cards showing it.
    func applyMediaInfo(of updated: SeerrMedia) {
        for row in DiscoverRow.allCases {
            var shown = section(for: row)
            var changed = false
            for index in shown.items.indices where shown.items[index].stableKey == updated.stableKey
                && shown.items[index].mediaInfo != updated.mediaInfo {
                shown.items[index].mediaInfo = updated.mediaInfo
                changed = true
            }
            if changed { updateSection(row, to: shown) }
        }
    }

    // MARK: - Helpers

    private func section(for row: DiscoverRow) -> PagedSection {
        switch row {
        case .trending: trending
        case .movies: popularMovies
        case .tv: popularTV
        case .upcomingMovies: upcomingMovies
        case .upcomingTV: upcomingTV
        }
    }

    private func updateSection(_ row: DiscoverRow, to new: PagedSection) {
        switch row {
        case .trending: trending = new
        case .movies: popularMovies = new
        case .tv: popularTV = new
        case .upcomingMovies: upcomingMovies = new
        case .upcomingTV: upcomingTV = new
        }
    }

    // MARK: - Admin requests

    /// Jellyseerr exposes no server-side "declined" request filter (its filters are all/pending/approved/
    /// available/processing/unavailable/failed); declined requests only come back under `all`. So the
    /// Declined tab queries `all` on the server and keeps status == .declined client-side. Works
    /// regardless of the server's filter support.
    private func serverFilter(for filter: SeerrRequestFilter) -> SeerrRequestFilter {
        filter == .declined ? .all : filter
    }

    private func applyClientFilter(_ requests: [SeerrRequest], for filter: SeerrRequestFilter) -> [SeerrRequest] {
        filter == .declined ? requests.filter { $0.status == .declined } : requests
    }

    func loadAllRequests() async {
        // Supersede via generation, not an `!isLoadingAllRequests` guard: a chip tap during the initial load otherwise no-op'd the new filter and the in-flight response self-dropped, leaving an empty list.
        allRequestsGeneration &+= 1
        let generation = allRequestsGeneration
        allRequestsSkip = 0
        allRequests = []
        allRequestsTotal = 0
        allRequestsError = nil
        isLoadingAllRequests = true
        defer {
            if generation == allRequestsGeneration { isLoadingAllRequests = false }
        }

        let filter = allRequestsFilter
        let server = serverFilter(for: filter)
        do {
            // Client-side filters (declined) may find no match on the first raw page, so keep pulling
            // raw pages until at least one match lands or the source is exhausted. `allRequestsSkip`
            // (raw cursor) drives has-more; `allRequests` holds only the matches.
            repeat {
                let result = try await requestService.allRequests(
                    filter: server,
                    take: allRequestsPageSize,
                    skip: allRequestsSkip
                )
                guard generation == allRequestsGeneration else { return }
                let matches = applyClientFilter(result.results, for: filter)
                allRequests.append(contentsOf: matches)
                allRequestsTotal = result.pageInfo.results
                allRequestsSkip += result.results.count
                Task { await enrichRequestMetadata(for: matches) }
                if result.results.isEmpty { break }
            } while filter == .declined && allRequests.isEmpty && allRequestsSkip < allRequestsTotal
        } catch {
            guard generation == allRequestsGeneration else { return }
            allRequestsError = ErrorText.user(for: error)
        }
    }

    /// Re-reads what the admin list shows and swaps it in place, like `refreshMyRequestsInPlace()`.
    func refreshAllRequestsInPlace() async {
        guard !isLoadingAllRequests, !isLoadingMoreAllRequests else { return }
        let generation = allRequestsGeneration
        let shown = allRequests
        let filter = allRequestsFilter
        guard let result = try? await requestService.allRequests(
            filter: serverFilter(for: filter), take: max(allRequestsSkip, allRequestsPageSize), skip: 0
        ),
        // A filter switch, a loaded page or an approval landed meanwhile and is newer than this.
        generation == allRequestsGeneration, !isLoadingMoreAllRequests, allRequests == shown else { return }
        let matches = applyClientFilter(result.results, for: filter)
        if matches != allRequests { allRequests = matches }
        allRequestsTotal = result.pageInfo.results
        allRequestsSkip = result.results.count
        allRequestsError = nil
        Task { await enrichRequestMetadata(for: matches) }
        await refreshAllRequestsCounts()
    }

    func loadMoreAllRequests() async {
        // Has-more is driven by the raw cursor vs the server total, not the visible count: with a
        // client-side filter (declined) the visible list stays smaller than the raw total, and dedupe
        // can shrink it below the cursor for normal filters too.
        guard allRequestsSkip < allRequestsTotal,
              !isLoadingMoreAllRequests,
              !isLoadingAllRequests else { return }
        isLoadingMoreAllRequests = true
        defer { isLoadingMoreAllRequests = false }

        // Generation snapshot: a reload (filter switch or refresh) can reset the list mid-flight (separate loading flags), so this page's response must not append.
        let generation = allRequestsGeneration
        let filter = allRequestsFilter
        let server = serverFilter(for: filter)
        do {
            // For a client-side filter, keep pulling raw pages until this call adds at least one new
            // match or the source is exhausted, so a scroll-triggered load never appears to do nothing.
            repeat {
                let result = try await requestService.allRequests(
                    filter: server,
                    take: allRequestsPageSize,
                    skip: allRequestsSkip
                )
                guard generation == allRequestsGeneration else { return }
                if result.results.isEmpty { break }
                // Dedupe against the visible list: Seerr repeats records across adjacent pages when status counts shift between fetches.
                let existing = Set(allRequests.map(\.id))
                let additions = applyClientFilter(result.results, for: filter).filter { !existing.contains($0.id) }
                allRequests.append(contentsOf: additions)
                allRequestsTotal = result.pageInfo.results
                allRequestsSkip += result.results.count
                Task { await enrichRequestMetadata(for: additions) }
                if !additions.isEmpty { break }
            } while filter == .declined && allRequestsSkip < allRequestsTotal
        } catch {
            // Mid-scroll error stays silent; visible page remains, retry by switching filters.
        }
    }

    func setAllRequestsFilter(_ filter: SeerrRequestFilter) async {
        guard allRequestsFilter != filter else { return }
        allRequestsFilter = filter
        await loadAllRequests()
    }

    /// Per-filter `pageInfo.results` counts via `take=0` (no array transferred) for the chip badges; failures keep existing values (stale over blanked).
    func refreshAllRequestsCounts() async {
        // No `declined` count: Jellyseerr has no server-side declined filter, so a take=0 count query
        // is unreliable. The chip shows no number rather than a wrong one (deriving it would mean
        // scanning the whole `all` list client-side).
        async let pending  = try? requestService.allRequests(filter: .pending,  take: 0, skip: 0)
        async let approved = try? requestService.allRequests(filter: .approved, take: 0, skip: 0)
        async let all      = try? requestService.allRequests(filter: .all,      take: 0, skip: 0)
        let results = await (pending, approved, all)
        if let p = results.0 { allRequestsCounts[.pending]  = p.pageInfo.results }
        if let a = results.1 { allRequestsCounts[.approved] = a.pageInfo.results }
        if let x = results.2 { allRequestsCounts[.all]      = x.pageInfo.results }
        // Nudge the Catalog tab badge: this runs on queue load and after every admin mutation.
        NotificationCenter.default.post(name: .seerrPendingRequestsShouldRefresh, object: nil)
    }

    // MARK: - Admin mutations

    func approveRequest(_ request: SeerrRequest) async {
        await runAdminMutation(originalRequest: request, outcome: .approved) {
            try await self.requestService.approveRequest(requestID: request.id)
        }
    }

    func declineRequest(_ request: SeerrRequest) async {
        await runAdminMutation(originalRequest: request, outcome: .declined) {
            try await self.requestService.declineRequest(requestID: request.id)
        }
    }

    func deleteRequest(_ request: SeerrRequest) async {
        // Optimistic remove; restore on failure so the user can retry.
        let generation = allRequestsGeneration
        let removed = allRequests.firstIndex(where: { $0.id == request.id })
        allRequests.removeAll { $0.id == request.id }
        do {
            try await requestService.deleteRequest(requestID: request.id)
            lastAdminRequestOutcome = .deleted
            await refreshAllRequestsCounts()
        } catch let error as APIError where error.isUnauthorized {
            reinsert(request, at: removed, ifGeneration: generation)
            lastAdminRequestOutcome = .permissionDenied
            // No local permission refresh: the 403 toast is the signal; next session restore reloads activeSeerrUser (AppRouter hides the tab if the revoke sticks).
        } catch let error as APIError where error.isNotFound {
            // Already gone server-side, keep the optimistic remove.
            lastAdminRequestOutcome = .deleted
            await refreshAllRequestsCounts()
        } catch {
            reinsert(request, at: removed, ifGeneration: generation)
            lastAdminRequestOutcome = .failed(message: ErrorText.user(for: error))
        }
    }

    /// Puts back only the row a failed delete took out, at its old place. A reload that replaced the
    /// list meanwhile is newer and is left alone; a page appended or another mutation since then is
    /// kept, which assigning the old list would have thrown away (CAT-207, audit review R-CATALOG-6).
    private func reinsert(_ request: SeerrRequest, at index: Int?, ifGeneration generation: Int) {
        guard generation == allRequestsGeneration, let index,
              !allRequests.contains(where: { $0.id == request.id }) else { return }
        allRequests.insert(request, at: min(index, allRequests.count))
    }

    func updateRequest(_ request: SeerrRequest, body: SeerrRequestUpdateBody) async -> SeerrRequest? {
        do {
            let updated = try await requestService.updateRequest(
                requestID: request.id,
                body: body
            )
            replaceRequest(updated)
            lastAdminRequestOutcome = .updated
            return updated
        } catch let error as APIError where error.isUnauthorized {
            lastAdminRequestOutcome = .permissionDenied
            // No local permission refresh: the 403 toast is the signal; next session restore reloads activeSeerrUser (AppRouter hides the tab if the revoke sticks).
            return nil
        } catch let error as APIError where error.isNotFound {
            await loadAllRequests()
            return nil
        } catch {
            lastAdminRequestOutcome = .failed(message: ErrorText.user(for: error))
            return nil
        }
    }

    /// Shared approve/decline body: optimistically replaces the row with the server response, drops it if the new status no longer matches the active filter, restores on failure for retry.
    private func runAdminMutation(
        originalRequest: SeerrRequest,
        outcome: AdminRequestOutcome,
        action: @escaping () async throws -> SeerrRequest
    ) async {
        // Nothing is changed before the await, so a failure has nothing to undo.
        do {
            let updated = try await action()
            replaceRequest(updated)
            if !filterMatches(updated, filter: allRequestsFilter) {
                allRequests.removeAll { $0.id == updated.id }
            }
            lastAdminRequestOutcome = outcome
            await refreshAllRequestsCounts()
        } catch let error as APIError where error.isUnauthorized {
            lastAdminRequestOutcome = .permissionDenied
            // No local permission refresh: the 403 toast is the signal; next session restore reloads activeSeerrUser (AppRouter hides the tab if the revoke sticks).
        } catch let error as APIError where error.isNotFound {
            // Stale row (another admin already changed it); silent reload of the current filter drops it.
            await loadAllRequests()
        } catch {
            lastAdminRequestOutcome = .failed(message: ErrorText.user(for: error))
        }
    }

    private func replaceRequest(_ updated: SeerrRequest) {
        if let idx = allRequests.firstIndex(where: { $0.id == updated.id }) {
            allRequests[idx] = updated
        }
    }

    private func filterMatches(_ request: SeerrRequest, filter: SeerrRequestFilter) -> Bool {
        switch filter {
        case .all:      return true
        case .pending:  return request.status == .pendingApproval
        case .approved: return request.status == .approved
        case .declined: return request.status == .declined
        }
    }
}

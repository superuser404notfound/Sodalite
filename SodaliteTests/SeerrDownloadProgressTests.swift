import Testing
import Foundation
@testable import Sodalite

/// `media.downloadStatus` as Seerr serializes it on GET /request, and what the badge makes of it.
@MainActor
struct SeerrDownloadProgressTests {
    @Test func aMovieAlreadyInTheLibraryDropsTheQueueReading() throws {
        let json = "{\"status\": 3, \"requests\": [], \"downloadStatus\": [{\"size\": 1000, \"sizeLeft\": 200}]}"
        let info = try JSONDecoder().decode(SeerrMediaInfo.self, from: Data(json.utf8))
        #expect(info.downloadProgress != nil)
        let landed = info.markedAvailable
        #expect(landed.displayStatus == .available)
        #expect(landed.downloadProgress == nil)
    }

    /// Same key strategy as `SeerrClient`.
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private func request(
        type: String = "movie",
        status: Int = 2,
        mediaStatus: Int = 3,
        mediaStatus4k: Int = 1,
        is4k: Bool = false,
        seasons: String = "[]",
        downloads: String = "[]",
        downloads4k: String = "[]"
    ) throws -> SeerrRequest {
        let json = """
        {
          "id": 16, "status": \(status), "type": "\(type)", "is4k": \(is4k),
          "seasons": \(seasons),
          "media": {
            "id": 3, "tmdbId": 550, "mediaType": "\(type)", "status": \(mediaStatus), "status4k": \(mediaStatus4k),
            "downloadStatus": \(downloads), "downloadStatus4k": \(downloads4k)
          }
        }
        """
        return try decoder.decode(SeerrRequest.self, from: Data(json.utf8))
    }

    private func item(
        size: Double = 1000,
        sizeLeft: Double = 250,
        status: String = "downloading",
        eta: String = "2026-12-10T09:12:30.000Z",
        season: Int? = nil
    ) -> String {
        let episode = season.map { #", "episode": {"seasonNumber": \#($0), "episodeNumber": 1, "absoluteEpisodeNumber": 1, "id": 9}"# } ?? ""
        return """
        {"mediaType": "movie", "externalId": 42, "size": \(size), "sizeLeft": \(sizeLeft),
         "status": "\(status)", "timeLeft": "00:12:00", "estimatedCompletionTime": "\(eta)",
         "title": "Release", "downloadId": "abc"\(episode)}
        """
    }

    @Test func decodesQueueEntryWithMillisecondDate() throws {
        let request = try request(downloads: "[\(item())]")
        let entry = try #require(request.media?.downloadStatus?.first)
        #expect(entry.size == 1000)
        #expect(entry.sizeLeft == 250)
        #expect(entry.estimatedCompletion == Date(timeIntervalSince1970: 1_796_893_950))
    }

    @Test func olderSeerrWithoutTheFieldStillDecodes() throws {
        let json = #"{"id": 1, "status": 2, "type": "movie", "media": {"tmdbId": 1, "status": 3}}"#
        let request = try decoder.decode(SeerrRequest.self, from: Data(json.utf8))
        #expect(request.media?.downloadStatus == nil)
        #expect(request.downloadProgress == nil)
    }

    @Test func emptyQueueMeansNoProgress() throws {
        #expect(try request().downloadProgress == nil)
    }

    @Test func singleDownloadReportsFractionAndETA() throws {
        let progress = try #require(try request(downloads: "[\(item())]").downloadProgress)
        #expect(progress.phase == .downloading)
        #expect(progress.fraction == 0.75)
        #expect(progress.eta != nil)
    }

    @Test func episodesAddUpBySize() throws {
        let downloads = "[\(item(size: 1000, sizeLeft: 1000, season: 1)), \(item(size: 3000, sizeLeft: 0, season: 1))]"
        let request = try request(type: "tv", seasons: #"[{"id": 1, "seasonNumber": 1, "status": 2}]"#, downloads: downloads)
        #expect(request.downloadProgress?.fraction == 0.75)
    }

    @Test func seriesOnlyCountsTheSeasonsThisRequestAskedFor() throws {
        let downloads = "[\(item(season: 1)), \(item(season: 2))]"
        let request = try request(type: "tv", seasons: #"[{"id": 1, "seasonNumber": 2, "status": 2}]"#, downloads: downloads)
        #expect(request.activeDownloads.count == 1)
        #expect(request.activeDownloads.first?.episode?.seasonNumber == 2)
    }

    @Test func fourKRequestReadsTheFourKQueue() throws {
        let request = try request(is4k: true, downloads: "[\(item())]", downloads4k: "[]")
        #expect(request.downloadProgress == nil)
    }

    @Test func allCompletedMeansImporting() throws {
        let progress = try #require(try request(downloads: "[\(item(sizeLeft: 0, status: "completed"))]").downloadProgress)
        #expect(progress.phase == .importing)
        #expect(progress.fraction == 1)
    }

    @Test func nothingLeftToTransferMeansImportingEvenBeforeTheQueueSaysSo() throws {
        let progress = try #require(try request(downloads: "[\(item(sizeLeft: 0, status: "downloading"))]").downloadProgress)
        #expect(progress.phase == .importing)
        #expect(progress.displayPercent == 100)
    }

    @Test func percentRoundsDownAndNeverShowsHundredWhileTransferring() throws {
        let almost = try #require(try request(downloads: "[\(item(size: 10_000, sizeLeft: 1))]").downloadProgress)
        #expect(almost.displayPercent == 99)
        let half = try #require(try request(downloads: "[\(item(size: 1000, sizeLeft: 425))]").downloadProgress)
        #expect(half.displayPercent == 57)
    }

    @Test func mediaInfoCarriesTheQueueForCardsAndDetail() throws {
        let json = """
        {"id": 3, "tmdbId": 550, "status": 3, "downloadStatus": [\(item())]}
        """
        let info = try decoder.decode(SeerrMediaInfo.self, from: Data(json.utf8))
        #expect(info.downloadProgress?.fraction == 0.75)
        let bare = try decoder.decode(SeerrMediaInfo.self, from: Data(#"{"id": 3, "status": 3}"#.utf8))
        #expect(bare.downloadProgress == nil)
    }

    @Test func unknownSizesGiveNoFraction() throws {
        let progress = try #require(try request(downloads: "[\(item(size: 0, sizeLeft: 0, status: "queued"))]").downloadProgress)
        #expect(progress.phase == .downloading)
        #expect(progress.fraction == nil)
    }

    @Test func remainingTimeRoundsUpToTheMinute() throws {
        let progress = try #require(try request(downloads: "[\(item())]").downloadProgress)
        let eta = Date(timeIntervalSince1970: 1_796_893_950)
        #expect(progress.remainingMinutes(now: eta.addingTimeInterval(-(12 * 60 + 5))) == 13)
        #expect(progress.remainingMinutes(now: eta.addingTimeInterval(-12 * 60)) == 12)
        #expect(progress.remainingMinutes(now: eta.addingTimeInterval(-59)) == 0)
    }

    @Test func noRemainingTimeOncePastOrImporting() throws {
        let progress = try #require(try request(downloads: "[\(item())]").downloadProgress)
        let eta = Date(timeIntervalSince1970: 1_796_893_950)
        #expect(progress.remainingMinutes(now: eta) == nil)
        #expect(progress.remainingMinutes(now: eta.addingTimeInterval(30)) == nil)
        let importing = try #require(try request(downloads: "[\(item(sizeLeft: 0, status: "completed"))]").downloadProgress)
        #expect(importing.remainingMinutes(now: eta.addingTimeInterval(-600)) == nil)
    }

    @Test func inFlightOnlyForApprovedRequestsStillOnTheirWay() throws {
        #expect(try request(status: 2, mediaStatus: 3).isInFlight)
        #expect(try request(status: 2, mediaStatus: 5).isInFlight == false)
        #expect(try request(status: 1, mediaStatus: 2).isInFlight == false)
        #expect(try request(status: 2, mediaStatus: 4, downloads: "[\(item())]").isInFlight)
    }

    @Test func onlyAQueueEntryEarnsTheFastRate() throws {
        // Processing alone can last months (unreleased, still searched), so it polls slowly.
        #expect(try request(status: 2, mediaStatus: 3).isDownloading == false)
        #expect(try request(status: 2, mediaStatus: 3, downloads: "[\(item())]").isDownloading)
        #expect(try request(status: 1, mediaStatus: 3, downloads: "[\(item())]").isDownloading == false)
    }

    @Test func aFourKRequestFollowsTheFourKStatus() throws {
        // The regular copy is on the server, the 4K one still processing.
        let fourK = try request(mediaStatus: 5, mediaStatus4k: 3, is4k: true)
        #expect(fourK.mediaStatus == .processing)
        #expect(fourK.isInFlight)
        let regular = try request(mediaStatus: 5, mediaStatus4k: 3)
        #expect(regular.mediaStatus == .available)
        #expect(regular.isInFlight == false)
    }
}

/// `CatalogViewModel` updates that patch what is on screen rather than reloading it.
@MainActor
struct CatalogInPlaceUpdateTests {
    private struct Boom: Error {}

    private final class Discover: SeerrDiscoverServiceProtocol, @unchecked Sendable {
        func trending(page: Int) async throws -> SeerrDiscoverResult { throw Boom() }
        func popularMovies(page: Int) async throws -> SeerrDiscoverResult { throw Boom() }
        func popularTV(page: Int) async throws -> SeerrDiscoverResult { throw Boom() }
        func upcomingMovies(page: Int) async throws -> SeerrDiscoverResult { throw Boom() }
        func upcomingTV(page: Int) async throws -> SeerrDiscoverResult { throw Boom() }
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
        var all: [SeerrRequest] = []
        /// Runs once while the next list fetch is in flight, after its answer is taken.
        var whileFetching: (@MainActor () async -> Void)?
        func myRequests(userID: Int, take: Int, skip: Int, sort: SeerrRequestSort) async throws -> SeerrRequestsResult {
            let rows = Array(all.dropFirst(skip).prefix(take))
            let hook = whileFetching
            whileFetching = nil
            await hook?()
            return SeerrRequestsResult(pageInfo: SeerrPageInfo(pages: 2, pageSize: 50, results: all.count, page: 1), results: rows)
        }
        func createRequest(mediaType: SeerrMediaType, tmdbID: Int, seasons: [Int]?, serverID: Int?, profileID: Int?, rootFolder: String?, languageProfileID: Int?, tags: [Int]?) async throws -> SeerrRequest { throw Boom() }
        func allRequests(filter: SeerrRequestFilter, take: Int, skip: Int) async throws -> SeerrRequestsResult { throw Boom() }
        func approveRequest(requestID: Int) async throws -> SeerrRequest { throw Boom() }
        func retryRequest(requestID: Int) async throws -> SeerrRequest { throw Boom() }
        func declineRequest(requestID: Int) async throws -> SeerrRequest { throw Boom() }
        func deleteRequest(requestID: Int) async throws { throw Boom() }
        func updateRequest(requestID: Int, body: SeerrRequestUpdateBody) async throws -> SeerrRequest { throw Boom() }
    }

    private func request(_ id: Int) -> SeerrRequest {
        let json = "{\"id\": \(id), \"status\": 2, \"type\": \"movie\"}"
        return try! JSONDecoder().decode(SeerrRequest.self, from: Data(json.utf8))
    }

    @Test func aPageLoadedDuringTheRefreshIsKept() async {
        let requests = Requests()
        requests.all = (1...60).map(request)
        let vm = CatalogViewModel(discoverService: Discover(), requestService: requests, mediaService: Media())
        await vm.loadMyRequests(userID: 7)
        #expect(vm.myRequests.count == 50)

        // The user scrolls to page 2 while the refresh of page 1 is on its way.
        requests.whileFetching = { await vm.loadMoreMyRequests() }
        await vm.refreshMyRequestsInPlace()

        #expect(vm.myRequests.map(\.id) == Array(1...60))
    }

    private func decode<T: Decodable>(_ json: String) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: Data(json.utf8))
    }

    /// A list holding a movie released long ago, whose old request reads "No source found" on an empty queue.
    private func releasedMovieList(
        requests: Requests = Requests(), libraryCheck: CatalogViewModel.LibraryCheck? = nil
    ) throws -> CatalogViewModel {
        let vm = CatalogViewModel(
            discoverService: Discover(), requestService: requests, mediaService: Media(), libraryCheck: libraryCheck
        )
        vm.requestMovieDetails[550] = try decode("{\"id\": 550, \"title\": \"American Gangster\", \"releaseDate\": \"2007-11-02\"}")
        return vm
    }

    private func approvedMovie(mediaStatus: Int = 3, linkedID: String? = nil, downloads: String = "[]") throws -> SeerrRequest {
        try decode("""
        {"id": 21, "status": 2, "type": "movie", "updatedAt": "2026-01-01T00:00:00.000Z",
         "media": {"id": 3, "tmdbId": 550, "status": \(mediaStatus), "serviceId": 0, "downloadStatus": \(downloads),
                   "jellyfinMediaId": \(linkedID.map { "\"\($0)\"" } ?? "null")}}
        """)
    }

    @Test func aQueueThatJustEmptiedIsAnImportNotANoSourceFound() async throws {
        let requests = Requests()
        let vm = try releasedMovieList(requests: requests)
        let empty = try approvedMovie()
        // Never seen downloading: an old approval on a released movie reads as nothing found.
        #expect(vm.wait(for: empty) == .notFound)

        // A paused download reads the same for an hour, then the queue empties: the last reading counts.
        requests.all = [try approvedMovie(downloads: "[{\"size\": 1000, \"sizeLeft\": 400}]")]
        await vm.loadMyRequests(userID: 7)
        let anHourLater = Date.now.addingTimeInterval(3600)
        await vm.refreshMyRequestsInPlace(now: anHourLater)
        requests.all = [empty]
        await vm.refreshMyRequestsInPlace(now: anHourLater.addingTimeInterval(60))
        #expect(vm.wait(for: empty, now: anHourLater.addingTimeInterval(60)) == nil)
        #expect(vm.wait(for: empty, now: anHourLater.addingTimeInterval(SeerrWait.afterQueueGrace)) == .notFound)
    }

    @Test func theListsAskTheLibraryBeforeNoSourceFound() async throws {
        var answer: Bool?
        var lookups = 0
        let vm = try releasedMovieList(libraryCheck: { _, _ in lookups += 1; return answer })
        let waiting = try approvedMovie()

        // An available movie costs no lookup.
        await vm.checkLibrary(for: [try approvedMovie(mediaStatus: 5)])
        #expect(lookups == 0)

        // Not asked yet, then a failed lookup: Processing.
        #expect(vm.wait(for: waiting) == nil)
        await vm.checkLibrary(for: [waiting])
        #expect(vm.wait(for: waiting) == nil)

        // The failure is not kept; the library's "no" is, and not asked again right away.
        answer = false
        await vm.checkLibrary(for: [waiting])
        await vm.checkLibrary(for: [waiting])
        #expect(lookups == 2)
        #expect(vm.wait(for: waiting) == .notFound)

        // An old "no" does not outlive a failed lookup, and a file keeps the row on Processing.
        let later = Date.now.addingTimeInterval(3600)
        for next in [nil, true] as [Bool?] {
            answer = next
            await vm.checkLibrary(for: [waiting], now: later)
            #expect(vm.wait(for: waiting) == nil)
        }
    }

    @Test func aDateGivesWayOnceTheLibraryHoldsTheTitle() async throws {
        var answer: Bool?
        let vm = try releasedMovieList(libraryCheck: { _, _ in answer })
        vm.requestMovieDetails[550] = try decode("""
        {"id": 550, "title": "Kraken", "releases": {"results": [{"iso_3166_1": "US",
         "release_dates": [{"certification": "", "type": 4, "release_date": "2099-03-12T00:00:00.000Z"}]}]}}
        """)
        let waiting = try approvedMovie()
        let out = SeerrWait.upcoming(SeerrWait.parseDate("2099-03-12")!)
        #expect(vm.wait(for: waiting) == out)
        await vm.checkLibrary(for: [waiting])
        #expect(vm.wait(for: waiting) == out)
        answer = true
        await vm.checkLibrary(for: [waiting])
        #expect(vm.wait(for: waiting) == nil)
    }

    @Test func aSightingInTheListsReachesTheDetailPage() throws {
        let sightings = SeerrQueueSightings()
        let now = Date.now
        sightings.note(try approvedMovie(), at: now)
        #expect(sightings.movie(550) == now)
        let series: SeerrRequest = try decode("""
        {"id": 22, "status": 2, "type": "tv", "seasons": [{"id": 2, "seasonNumber": 2, "status": 2}],
         "media": {"id": 4, "tmdbId": 1399, "status": 3, "downloadStatus": []}}
        """)
        #expect(sightings.lastSeen(series) == nil)
        sightings.note(seasons: [2, 3], ofSeries: 1399, at: now)
        #expect(sightings.lastSeen(series) == now)
        #expect(sightings.seasons(ofSeries: 1399) == [2: now, 3: now])
    }

    @Test func onlyAProvenAbsenceAnswersNo() async throws {
        let spy = ServerTwinsTests.Spy()
        let title = SeerrRequestedTitle.movie(try decode("{\"id\": 550, \"title\": \"American Gangster\"}"))
        let linked = try approvedMovie(linkedID: "x"), unlinked = try approvedMovie()
        let admin = SeerrLibraryLookup(service: spy, userID: "u", seesWholeLibrary: true)
        let restricted = SeerrLibraryLookup(service: spy, userID: "u", seesWholeLibrary: false)

        // The title search knows no such movie, which a restricted profile cannot tell from a hidden one.
        #expect(await admin.holdsFile(of: unlinked, title: title) == false)
        #expect(await restricted.holdsFile(of: unlinked, title: title) == nil)
        // The server is unreachable.
        #expect(await admin.holdsFile(of: linked, title: title) == nil)
        // A dead link: gone, or only hidden from a restricted profile.
        spy.detailError = APIError.httpError(statusCode: 404, data: nil)
        #expect(await admin.holdsFile(of: linked, title: title) == false)
        #expect(await restricted.holdsFile(of: linked, title: title) == nil)
    }

    @Test func aSeasonsEpisodeCountIsReadOnEveryBackend() async throws {
        func season(_ n: Int, _ count: String) throws -> MediaItem {
            try JSONDecoder().decodeJellyfinItem(from: Data(
                "{\"Id\": \"s\(n)\", \"Name\": \"S\", \"Type\": \"Season\", \"IndexNumber\": \(n)\(count)}".utf8
            ))
        }
        let spy = ServerTwinsTests.Spy()
        // Jellyfin and Silo, Plex, an emptied season, no count at all.
        spy.seasons = [
            try season(1, ", \"ChildCount\": 3"), try season(2, ", \"RecursiveItemCount\": 3"),
            try season(3, ", \"ChildCount\": 0"), try season(4, ""),
        ]
        let lookup = SeerrLibraryLookup(service: spy, userID: "u", seesWholeLibrary: true)
        #expect(try await lookup.seasonsWithFiles(seriesID: "x") == [1: true, 2: true, 3: false, 4: false])
    }

    @Test func twoRequestsForOneSeriesAskTheLibrarySeparately() async throws {
        // The library holds season 1 only.
        let vm = try releasedMovieList(libraryCheck: { request, _ in request.covers(season: 1) })
        vm.requestTVDetails[1399] = try decode("""
        {"id": 1399, "name": "Dragons",
         "seasons": [{"id": 1, "seasonNumber": 1, "airDate": "2020-01-01"},
                     {"id": 2, "seasonNumber": 2, "airDate": "2021-01-01", "episodeCount": 1}],
         "lastEpisodeToAir": {"id": 9, "episodeNumber": 1, "seasonNumber": 2, "airDate": "2021-03-01"}}
        """)
        func approved(_ id: Int, season: Int) throws -> SeerrRequest {
            try decode("""
            {"id": \(id), "status": 2, "type": "tv", "updatedAt": "2026-01-01T00:00:00.000Z",
             "seasons": [{"id": \(season), "seasonNumber": \(season), "status": 2}],
             "media": {"id": 4, "tmdbId": 1399, "status": 3, "serviceId": 0, "downloadStatus": []}}
            """)
        }
        let first = try approved(21, season: 1), second = try approved(22, season: 2)
        await vm.checkLibrary(for: [first, second])
        #expect(vm.wait(for: first) == nil)
        #expect(vm.wait(for: second) == .notFound)
    }

    private func media(_ id: Int, type: String = "movie", info: String?) -> SeerrMedia {
        let mediaInfo = info.map { ", \"mediaInfo\": \($0)" } ?? ""
        let json = "{\"id\": \(id), \"mediaType\": \"\(type)\"\(mediaInfo)}"
        return try! JSONDecoder().decode(SeerrMedia.self, from: Data(json.utf8))
    }

    @Test func aDetailReadingReachesEveryCardOfTheTitle() {
        let vm = CatalogViewModel(discoverService: Discover(), requestService: Requests(), mediaService: Media())
        let stale = "{\"status\": 3, \"downloadStatus\": [{\"size\": 1000, \"sizeLeft\": 800}]}"
        vm.trending.items = [media(550, info: stale), media(551, info: nil)]
        vm.popularMovies.items = [media(550, info: stale)]
        // Same TMDB id, other type: a different title.
        vm.popularTV.items = [media(550, type: "tv", info: stale)]

        vm.applyMediaInfo(of: media(550, info: "{\"status\": 5}"))

        #expect(vm.trending.items.map { $0.mediaInfo?.status } == [.available, nil])
        #expect(vm.popularMovies.items.first?.mediaInfo?.downloadProgress == nil)
        #expect(vm.popularTV.items.first?.mediaInfo?.status == .processing)
    }
}

/// Refresh timing for "My Requests" while downloads are in flight.
struct MyRequestsLiveRefreshTests {
    private let now = Date(timeIntervalSince1970: 1_796_893_000)

    private func job(next: Date?, cron: String? = "0 * * * * *", running: Bool = false) -> SeerrJob {
        let iso = next.map { $0.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
        return SeerrJob(id: SeerrJob.downloadSyncID, cronSchedule: cron, nextExecutionTime: iso, running: running)
    }

    @Test func nonAdminUsesFallback() {
        #expect(MyRequestsLiveRefresh.nextDelay(job: nil, now: now) == MyRequestsLiveRefresh.fallbackDelay)
    }

    @Test func adminWaitsUntilJustAfterTheNextSync() {
        let delay = MyRequestsLiveRefresh.nextDelay(job: job(next: now.addingTimeInterval(40)), now: now)
        #expect(delay == 40 + MyRequestsLiveRefresh.syncGrace)
    }

    @Test func delayIsClamped() {
        #expect(MyRequestsLiveRefresh.nextDelay(job: job(next: now.addingTimeInterval(0.5)), now: now) >= MyRequestsLiveRefresh.minDelay)
        #expect(MyRequestsLiveRefresh.nextDelay(job: job(next: now.addingTimeInterval(3600)), now: now) == MyRequestsLiveRefresh.maxDelay)
    }

    @Test func runningJobRetriesShortly() {
        let delay = MyRequestsLiveRefresh.nextDelay(job: job(next: nil, running: true), now: now)
        #expect(delay == MyRequestsLiveRefresh.syncGrace)
    }

    @Test func pastNextRunFallsBackToCronPeriod() {
        let delay = MyRequestsLiveRefresh.nextDelay(job: job(next: now.addingTimeInterval(-5), cron: "*/30 * * * * *"), now: now)
        #expect(delay == 30)
    }

    @Test func cronPeriods() {
        #expect(MyRequestsLiveRefresh.period(ofCron: "0 * * * * *") == 60)
        #expect(MyRequestsLiveRefresh.period(ofCron: "*/30 * * * * *") == 30)
        #expect(MyRequestsLiveRefresh.period(ofCron: "*/60 * * * * *") == 60)
        #expect(MyRequestsLiveRefresh.period(ofCron: "0 */2 * * * *") == 120)
        #expect(MyRequestsLiveRefresh.period(ofCron: "0 0 * * *") == nil)
    }

    @Test func freshness() {
        #expect(MyRequestsLiveRefresh.isFresh(job(next: now.addingTimeInterval(10)), now: now))
        #expect(MyRequestsLiveRefresh.isFresh(job(next: now.addingTimeInterval(-1)), now: now) == false)
        #expect(MyRequestsLiveRefresh.isFresh(nil, now: now) == false)
    }
}

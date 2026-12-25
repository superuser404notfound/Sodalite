import Testing
import Foundation
@testable import Sodalite

/// Splitting Seerr's PROCESSING for a movie or season with an empty queue: not out yet, or nothing found.
@MainActor
struct SeerrWaitTests {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private let now = SeerrWait.parseDate("2026-12-20T12:00:00.000Z")!
    private func date(_ raw: String) -> Date { SeerrWait.parseDate(raw)! }

    // MARK: - Release dates

    private func movie(releaseDate: String? = nil, dates: [(String, Int, String)]) throws -> SeerrMovieDetail {
        let regions = Dictionary(grouping: dates, by: \.0).map { region, entries in
            let list = entries.map { "{\"certification\": \"\", \"type\": \($0.1), \"release_date\": \"\($0.2)\"}" }
            return "{\"iso_3166_1\": \"\(region)\", \"release_dates\": [\(list.joined(separator: ","))]}"
        }
        let release = releaseDate.map { "\"\($0)\"" } ?? "null"
        let json = """
        {"id": 550, "title": "Kraken", "releaseDate": \(release), "releases": {"results": [\(regions.joined(separator: ","))]}}
        """
        return try decoder.decode(SeerrMovieDetail.self, from: Data(json.utf8))
    }

    @Test func theEarliestDigitalOrDiscReleaseInAnyRegionCounts() throws {
        let detail = try movie(dates: [
            ("US", 3, "2026-05-01T00:00:00.000Z"),
            ("US", 4, "2026-08-01T00:00:00.000Z"),
            ("FR", 5, "2026-07-15T00:00:00.000Z"),
        ])
        #expect(detail.homeRelease == SeerrHomeRelease(date: date("2026-07-15T00:00:00.000Z")))
    }

    @Test func withoutAHomeReleaseItIsTheTheatricalDatePlusNinetyDays() throws {
        let detail = try movie(dates: [("US", 3, "2026-05-01T00:00:00.000Z"), ("FR", 2, "2026-04-20T00:00:00.000Z")])
        #expect(detail.homeRelease == SeerrHomeRelease(date: date("2026-04-20T00:00:00.000Z").addingTimeInterval(SeerrWait.theatricalWindow), isEstimate: true))
    }

    @Test func theBareReleaseDateIsTheLastResort() throws {
        let detail = try movie(releaseDate: "2007-11-02", dates: [])
        #expect(detail.homeRelease == SeerrHomeRelease(date: date("2007-11-02").addingTimeInterval(SeerrWait.theatricalWindow), isEstimate: true))
        #expect(try movie(dates: []).homeRelease == nil)
    }

    @Test func aNewEditionOfAnOldFilmIsNotItsRelease() throws {
        let theatrical = "1985-06-01T00:00:00.000Z"
        let reissued = try movie(dates: [("US", 3, theatrical), ("US", 5, "2027-03-02T00:00:00.000Z")])
        #expect(reissued.homeRelease == SeerrHomeRelease(date: date(theatrical).addingTimeInterval(SeerrWait.theatricalWindow), isEstimate: true))
        // Announced later than Radarr's 90 days, but the film's first copy all the same.
        let slow = try movie(dates: [("US", 3, "2026-08-01T00:00:00.000Z"), ("US", 4, "2027-02-01T00:00:00.000Z")])
        #expect(slow.homeRelease == SeerrHomeRelease(date: date("2027-02-01T00:00:00.000Z")))
    }

    // MARK: - Resolve

    @Test func aReleaseAndTheSearchGraceDecide() {
        func resolve(_ release: String?, handedOver: String) -> SeerrWait? {
            SeerrWait.resolve(release: release.map(date), handedOverAt: date(handedOver), now: now)
        }
        #expect(resolve("2027-03-12", handedOver: "2026-12-01") == .upcoming(date("2027-03-12")))
        #expect(resolve("2008-02-19", handedOver: "2026-12-20T09:00:00.000Z") == .notFound)
        // Requested an hour ago: still searching.
        #expect(resolve("2008-02-19", handedOver: "2026-12-20T11:00:00.000Z") == nil)
        // Out since this morning: the indexers get a day.
        #expect(resolve("2026-12-20", handedOver: "2026-11-01") == nil)
        #expect(resolve(nil, handedOver: "2026-01-01") == nil)
    }

    @Test func anEstimatedReleaseIsNeverShownAsADate() {
        let handedOver = date("2026-01-01T00:00:00Z")
        let inCinemas = date("2027-03-12")
        #expect(SeerrWait.resolve(release: inCinemas, isEstimate: true, handedOverAt: handedOver, now: now) == nil)
        // Once the estimate has passed, it counts like a release.
        let past = date("2026-11-01")
        #expect(SeerrWait.resolve(release: past, isEstimate: true, handedOverAt: handedOver, now: now) == .notFound)
    }

    // MARK: - Request gating

    private func request(
        type: String = "movie", status: Int = 2, mediaStatus: Int = 3,
        updatedAt: String = "2026-12-19T10:00:00.000Z", downloads: String = "[]",
        is4k: Bool = false, serviceId: String = "0"
    ) throws -> SeerrRequest {
        let json = """
        {
          "id": 21, "status": \(status), "type": "\(type)", "is4k": \(is4k), "updatedAt": "\(updatedAt)",
          "media": {"id": 3, "tmdbId": 550, "mediaType": "\(type)", "status": \(mediaStatus), "status4k": \(mediaStatus), "serviceId": \(serviceId), "downloadStatus": \(downloads)}
        }
        """
        return try decoder.decode(SeerrRequest.self, from: Data(json.utf8))
    }

    private let released = SeerrHomeRelease(date: SeerrWait.parseDate("2008-02-19T00:00:00.000Z")!)

    @Test func onlyApprovedProcessingMoviesWithAnEmptyQueueQualify() throws {
        #expect(try request().movieWait(homeRelease: released, now: now) == .notFound)
        let downloading = "[{\"size\": 1000, \"sizeLeft\": 400, \"status\": \"downloading\"}]"
        for other in try [
            request(downloads: downloading), request(type: "tv"), request(status: 1),
            request(status: 5, mediaStatus: 5), request(mediaStatus: 5), request(is4k: true),
        ] {
            #expect(other.movieWait(homeRelease: released, now: now) == nil)
        }
        let upcoming = SeerrHomeRelease(date: date("2027-03-12"))
        #expect(try request(is4k: true).movieWait(homeRelease: upcoming, now: now) == nil)
    }

    @Test func withoutARadarrServerAnEmptyQueueSaysNothing() throws {
        let manual = try request(serviceId: "null")
        #expect(manual.movieWait(homeRelease: released, now: now) == nil)
        // A release date does not depend on Radarr.
        let out = date("2027-03-12")
        #expect(manual.movieWait(homeRelease: SeerrHomeRelease(date: out), now: now) == .upcoming(out))
    }

    @Test func aDetailPageKeepsAJustEmptiedQueueOnProcessing() throws {
        let info = try mediaInfo()
        let justNow = now.addingTimeInterval(-60)
        #expect(info.movieWait(homeRelease: released, queueLastSeen: justNow, now: now) == nil)
        let longAgo = now.addingTimeInterval(-SeerrWait.afterQueueGrace)
        #expect(info.movieWait(homeRelease: released, queueLastSeen: longAgo, now: now) == .notFound)
    }

    private func mediaInfo(serviceId: String = "0") throws -> SeerrMediaInfo {
        let json = """
        {"status": 3, "serviceId": \(serviceId), "requests": [
          {"id": 21, "status": 2, "type": "movie", "is4k": false, "updatedAt": "2026-12-19T10:00:00.000Z"}
        ], "downloadStatus": []}
        """
        return try decoder.decode(SeerrMediaInfo.self, from: Data(json.utf8))
    }

    @Test func aDetailPageReadsTheApprovedRequest() throws {
        let info = try mediaInfo()
        #expect(info.movieWait(homeRelease: released, now: now) == .notFound)
        let upcoming = date("2027-03-12T00:00:00.000Z")
        #expect(info.movieWait(homeRelease: SeerrHomeRelease(date: upcoming), now: now) == .upcoming(upcoming))
        #expect(try mediaInfo(serviceId: "null").movieWait(homeRelease: released, now: now) == nil)
    }

    // MARK: - Seasons

    @Test func aSeasonWaitsForItsPremiereThenItsFinale() {
        func resolve(premiere: String, finale: String?) -> SeerrWait? {
            SeerrWait.resolveSeason(
                premiere: date(premiere), finale: finale.map(date), handedOverAt: date("2026-12-01"), now: now
            )
        }
        #expect(resolve(premiere: "2027-01-08", finale: nil) == .upcoming(date("2027-01-08")))
        // On air: Sonarr grabs each episode as it comes, so an empty queue says nothing.
        #expect(resolve(premiere: "2026-10-01", finale: nil) == nil)
        #expect(resolve(premiere: "2026-09-01", finale: "2026-11-20") == .notFound)
        #expect(resolve(premiere: "2026-09-01", finale: "2026-12-20") == nil)
    }

    @Test func seasonsTakenTogether() {
        let soon = date("2027-01-08"), later = date("2027-06-01")
        #expect(SeerrWait.combined([]) == nil)
        #expect(SeerrWait.combined([.notFound, nil]) == nil)
        #expect(SeerrWait.combined([.upcoming(later), .notFound]) == .notFound)
        #expect(SeerrWait.combined([.upcoming(later), .upcoming(soon)]) == .upcoming(soon))
    }

    private func show(
        seasons: [(Int, String?)], last: (Int, String)? = nil, next: (Int, String)? = nil,
        lastNumber: Int = 1, episodeCount: Int? = 1, downloads: String = "[]"
    ) throws -> SeerrTVDetail {
        func episode(_ value: (Int, String)?, number: Int = 1) -> String {
            value.map { "{\"id\": 9, \"episodeNumber\": \(number), \"seasonNumber\": \($0.0), \"airDate\": \"\($0.1)\"}" } ?? "null"
        }
        let list = seasons.map { n, air in
            "{\"id\": \(n), \"seasonNumber\": \(n), \"airDate\": \(air.map { "\"\($0)\"" } ?? "null"), \"episodeCount\": \(episodeCount.map(String.init) ?? "null")}"
        }
        let json = """
        {"id": 1399, "name": "Dragons", "seasons": [\(list.joined(separator: ","))],
         "lastEpisodeToAir": \(episode(last, number: lastNumber)), "nextEpisodeToAir": \(episode(next)),
         "mediaInfo": {"status": 3, "downloadStatus": \(downloads)}}
        """
        return try decoder.decode(SeerrTVDetail.self, from: Data(json.utf8))
    }

    private func episodes(_ days: [String?]) -> [SeerrEpisode] {
        days.enumerated().map { index, day in
            SeerrEpisode(
                id: index, episodeNumber: index + 1, seasonNumber: 2, name: nil, overview: nil,
                stillPath: nil, airDate: day, voteAverage: nil, runtime: nil
            )
        }
    }

    @Test func theSeasonListingGivesTheFinale() throws {
        let tv = try show(seasons: [(1, "2024-01-01"), (2, "2026-09-01")], last: (2, "2026-11-20"))
        #expect(tv.finale(ofSeason: 2, episodes: episodes(["2026-09-01", "2026-11-20"]), now: now) == date("2026-11-20"))
        // An undated or future episode is still to come.
        #expect(tv.finale(ofSeason: 2, episodes: episodes(["2026-09-01", nil]), now: now) == nil)
        #expect(tv.finale(ofSeason: 2, episodes: episodes(["2026-09-01", "2027-01-01"]), now: now) == nil)
    }

    @Test func withoutTheListingTheShowsLastAndNextEpisodesTell() throws {
        let seasons: [(Int, String?)] = [(1, "2024-01-01"), (2, "2026-09-01"), (3, "2027-03-01")]
        // Season 2 ended with the show's last aired episode; the next one opens season 3.
        let between = try show(seasons: seasons, last: (2, "2026-11-20"), next: (3, "2027-03-01"))
        #expect(between.finale(ofSeason: 2, episodes: nil, now: now) == date("2026-11-20"))
        // Season 2 airs: its next episode is announced.
        let airing = try show(seasons: seasons, last: (2, "2026-12-13"), next: (2, "2026-12-27"))
        #expect(airing.finale(ofSeason: 2, episodes: nil, now: now) == nil)
        // The show is past season 1: it ended by season 2's premiere at the latest.
        #expect(airing.finale(ofSeason: 1, episodes: nil, now: now) == date("2026-09-01"))
        // Nothing aired from season 3 yet.
        #expect(between.finale(ofSeason: 3, episodes: nil, now: now) == nil)
    }

    @Test func aSeasonOnABreakIsNotOver() throws {
        // 5 of 10 episodes aired, the others have no date yet: TMDB announces no next episode.
        let seasons: [(Int, String?)] = [(1, "2024-01-01"), (2, "2026-09-01")]
        let onBreak = try show(seasons: seasons, last: (2, "2026-11-20"), lastNumber: 5, episodeCount: 10)
        #expect(onBreak.finale(ofSeason: 2, episodes: nil, now: now) == nil)
        #expect(try seriesRequest(seasons: [2]).seriesWait(show: onBreak, now: now) == nil)
        let over = try show(seasons: seasons, last: (2, "2026-11-20"), lastNumber: 10, episodeCount: 10)
        #expect(over.finale(ofSeason: 2, episodes: nil, now: now) == date("2026-11-20"))
        // The page's listing may lack the undated episodes, and the count may be missing.
        let listed = episodes(["2026-09-01", "2026-11-20"])
        #expect(onBreak.finale(ofSeason: 2, episodes: listed, now: now) == nil)
        let uncounted = try show(seasons: seasons, last: (2, "2026-11-20"), lastNumber: 5, episodeCount: nil)
        #expect(uncounted.finale(ofSeason: 2, episodes: listed, now: now) == nil)
        #expect(uncounted.finale(ofSeason: 2, episodes: nil, now: now) == nil)
        // A season the show has moved past is over whatever the count says.
        #expect(uncounted.finale(ofSeason: 1, episodes: listed, now: now) == date("2026-11-20"))
    }

    @Test func episodesNumberedThroughTheShowSayNothingAboutTheSeason() throws {
        let seasons: [(Int, String?)] = [(1, "2024-01-01"), (2, "2026-09-01")]
        let onBreak = try show(seasons: seasons, last: (2, "2026-11-20"), lastNumber: 1100, episodeCount: 60)
        #expect(onBreak.finale(ofSeason: 2, episodes: nil, now: now) == nil)
    }

    @Test func specialsDoNotSpeakForTheRequest() throws {
        let seasons: [(Int, String?)] = [(0, "2024-06-01"), (1, "2024-01-01"), (2, "2026-09-01"), (3, "2027-03-01")]
        let tv = try show(seasons: seasons, last: (2, "2026-11-20"), next: (3, "2027-03-01"))
        #expect(try seriesRequest(seasons: [0, 3]).seriesWait(show: tv, now: now) == .upcoming(date("2027-03-01")))
        #expect(try seriesRequest(seasons: [0]).seriesWait(show: tv, now: now) == nil)
    }

    @Test func aSeriesFollowsTheMovieRules() throws {
        let tv = try show(seasons: [(1, "2024-01-01"), (2, "2026-09-01")], last: (2, "2026-11-20"))
        #expect(try seriesRequest(seasons: [2]).seriesWait(show: tv, now: now) == .notFound)
        #expect(try seriesRequest(seasons: [2], is4k: true).seriesWait(show: tv, now: now) == nil)
        #expect(try seriesRequest(seasons: [2], serviceId: "null").seriesWait(show: tv, now: now) == nil)
        #expect(try seriesRequest(seasons: [2], mediaStatus: 4).seriesWait(show: tv, now: now) == nil)
        let queued = "[{\"size\": 1000, \"sizeLeft\": 400}]"
        #expect(try seriesRequest(seasons: [2], downloads: queued).seriesWait(show: tv, now: now) == nil)
        let justNow = now.addingTimeInterval(-60)
        #expect(try seriesRequest(seasons: [2]).seriesWait(show: tv, queueLastSeen: justNow, now: now) == nil)
    }

    @Test func aSeasonPackInTheQueueIsASightingOfEverySeason() throws {
        let seasons: [(Int, String?)] = [(1, "2024-01-01"), (2, "2026-09-01")]
        let pack = "{\"size\": 1000, \"sizeLeft\": 0}"
        let episode = "{\"size\": 1000, \"sizeLeft\": 0, \"episode\": {\"seasonNumber\": 2}}"
        #expect(try show(seasons: seasons, downloads: "[\(pack)]").seasonsInQueue == [1, 2])
        #expect(try show(seasons: seasons, downloads: "[\(episode)]").seasonsInQueue == [2])
        #expect(try show(seasons: seasons).seasonsInQueue == [])
    }

    private func seriesRequest(
        seasons: [Int], mediaStatus: Int = 3, downloads: String = "[]",
        is4k: Bool = false, serviceId: String = "0"
    ) throws -> SeerrRequest {
        let list = seasons.map { "{\"id\": \($0), \"seasonNumber\": \($0), \"status\": 2}" }
        let json = """
        {
          "id": 22, "status": 2, "type": "tv", "is4k": \(is4k), "updatedAt": "2026-12-01T10:00:00.000Z",
          "seasons": [\(list.joined(separator: ","))],
          "media": {"id": 4, "tmdbId": 1399, "mediaType": "tv", "status": \(mediaStatus), "status4k": \(mediaStatus),
                    "serviceId": \(serviceId), "downloadStatus": \(downloads)}
        }
        """
        return try decoder.decode(SeerrRequest.self, from: Data(json.utf8))
    }

    @Test func aSeriesRequestReadsEverySeasonItAskedFor() throws {
        let seasons: [(Int, String?)] = [(1, "2024-01-01"), (2, "2026-09-01"), (3, "2027-03-01")]
        let between = try show(seasons: seasons, last: (2, "2026-11-20"), next: (3, "2027-03-01"))
        #expect(try seriesRequest(seasons: [3]).seriesWait(show: between, now: now) == .upcoming(date("2027-03-01")))
        #expect(try seriesRequest(seasons: [1, 2, 3]).seriesWait(show: between, now: now) == .notFound)
        // A season on air keeps the whole request on Processing.
        let airing = try show(seasons: seasons, last: (2, "2026-12-13"), next: (2, "2026-12-27"))
        #expect(try seriesRequest(seasons: [1, 2]).seriesWait(show: airing, now: now) == nil)
    }

    private func seriesInfo(downloads: String) throws -> SeerrMediaInfo {
        let json = """
        {"status": 3, "serviceId": 0,
         "seasons": [{"id": 1, "seasonNumber": 1, "status": 3}, {"id": 2, "seasonNumber": 2, "status": 3}],
         "requests": [{"id": 22, "status": 2, "type": "tv", "is4k": false, "updatedAt": "2026-12-01T10:00:00.000Z",
                       "seasons": [{"id": 2, "seasonNumber": 2, "status": 2}]}],
         "downloadStatus": \(downloads)}
        """
        return try decoder.decode(SeerrMediaInfo.self, from: Data(json.utf8))
    }

    @Test func aDetailPageReadsEachSeasonOnItsOwn() throws {
        let tv = try show(seasons: [(1, "2024-01-01"), (2, "2026-09-01")], last: (2, "2026-11-20"))
        let otherSeason = "[{\"size\": 1000, \"sizeLeft\": 400, \"episode\": {\"seasonNumber\": 1}}]"
        #expect(try seriesInfo(downloads: otherSeason).seasonWait(2, show: tv, episodes: nil, now: now) == .notFound)
        // Its queue emptied a minute ago: most likely importing.
        let justNow = now.addingTimeInterval(-60)
        #expect(try seriesInfo(downloads: "[]").seasonWait(
            2, show: tv, episodes: nil, queueLastSeen: justNow, now: now) == nil)
        // Its own episode, or a season pack that could be any season, is a download.
        let ownSeason = "[{\"size\": 1000, \"sizeLeft\": 400, \"episode\": {\"seasonNumber\": 2}}]"
        #expect(try seriesInfo(downloads: ownSeason).seasonWait(2, show: tv, episodes: nil, now: now) == nil)
        let pack = "[{\"size\": 1000, \"sizeLeft\": 400}]"
        #expect(try seriesInfo(downloads: pack).seasonWait(2, show: tv, episodes: nil, now: now) == nil)
        // No approved request covers season 1: nothing says when Sonarr got it.
        #expect(try seriesInfo(downloads: "[]").seasonWait(1, show: tv, episodes: nil, now: now) == nil)
    }
}

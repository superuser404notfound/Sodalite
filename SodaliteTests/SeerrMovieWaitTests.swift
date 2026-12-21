import Testing
import Foundation
@testable import Sodalite

/// Splitting Seerr's PROCESSING for a movie with an empty Radarr queue: not out yet, or nothing found.
@MainActor
struct SeerrMovieWaitTests {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private let now = SeerrMovieWait.parseDate("2026-12-20T12:00:00.000Z")!
    private func date(_ raw: String) -> Date { SeerrMovieWait.parseDate(raw)! }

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
        #expect(detail.homeReleaseDate == date("2026-07-15T00:00:00.000Z"))
    }

    @Test func withoutAHomeReleaseItIsTheTheatricalDatePlusNinetyDays() throws {
        let detail = try movie(dates: [("US", 3, "2026-05-01T00:00:00.000Z"), ("FR", 2, "2026-04-20T00:00:00.000Z")])
        #expect(detail.homeReleaseDate == date("2026-04-20T00:00:00.000Z").addingTimeInterval(SeerrMovieWait.theatricalWindow))
    }

    @Test func theBareReleaseDateIsTheLastResort() throws {
        let detail = try movie(releaseDate: "2007-11-02", dates: [])
        #expect(detail.homeReleaseDate == date("2007-11-02").addingTimeInterval(SeerrMovieWait.theatricalWindow))
        #expect(try movie(dates: []).homeReleaseDate == nil)
    }

    // MARK: - Resolve

    @Test func aMovieNotOutYetIsUpcoming() {
        let out = date("2027-03-12T00:00:00.000Z")
        #expect(SeerrMovieWait.resolve(homeRelease: out, handedOverAt: date("2026-12-01T00:00:00Z"), now: now) == .upcoming(out))
    }

    @Test func aReleasedMovieRadarrHadForHoursIsNotFound() {
        let wait = SeerrMovieWait.resolve(
            homeRelease: date("2008-02-19T00:00:00.000Z"), handedOverAt: date("2026-12-20T09:00:00.000Z"), now: now
        )
        #expect(wait == .notFound)
    }

    @Test func aFreshRequestIsStillSearching() {
        let wait = SeerrMovieWait.resolve(
            homeRelease: date("2008-02-19T00:00:00.000Z"), handedOverAt: date("2026-12-20T11:00:00.000Z"), now: now
        )
        #expect(wait == nil)
    }

    @Test func aMovieOutSinceThisMorningGetsADay() {
        let wait = SeerrMovieWait.resolve(
            homeRelease: date("2026-12-20T00:00:00.000Z"), handedOverAt: date("2026-11-01T00:00:00.000Z"), now: now
        )
        #expect(wait == nil)
    }

    @Test func noDateKeepsProcessing() {
        #expect(SeerrMovieWait.resolve(homeRelease: nil, handedOverAt: date("2026-01-01T00:00:00Z"), now: now) == nil)
    }

    // MARK: - Request gating

    private func request(
        type: String = "movie", status: Int = 2, mediaStatus: Int = 3,
        updatedAt: String = "2026-12-19T10:00:00.000Z", downloads: String = "[]"
    ) throws -> SeerrRequest {
        let json = """
        {
          "id": 21, "status": \(status), "type": "\(type)", "is4k": false, "updatedAt": "\(updatedAt)",
          "media": {"id": 3, "tmdbId": 550, "mediaType": "\(type)", "status": \(mediaStatus), "downloadStatus": \(downloads)}
        }
        """
        return try decoder.decode(SeerrRequest.self, from: Data(json.utf8))
    }

    private let released = SeerrMovieWait.parseDate("2008-02-19T00:00:00.000Z")!

    @Test func anApprovedProcessingMovieWithAnEmptyQueueIsNotFound() throws {
        #expect(try request().movieWait(homeRelease: released, now: now) == .notFound)
    }

    @Test func aQueueEntryLeavesItToTheDownloadBadge() throws {
        let downloading = try request(downloads: "[{\"size\": 1000, \"sizeLeft\": 400, \"status\": \"downloading\"}]")
        #expect(downloading.movieWait(homeRelease: released, now: now) == nil)
    }

    @Test func onlyApprovedProcessingMoviesQualify() throws {
        #expect(try request(type: "tv").movieWait(homeRelease: released, now: now) == nil)
        #expect(try request(status: 1).movieWait(homeRelease: released, now: now) == nil)
        #expect(try request(status: 5, mediaStatus: 5).movieWait(homeRelease: released, now: now) == nil)
        #expect(try request(mediaStatus: 5).movieWait(homeRelease: released, now: now) == nil)
    }

    @Test func aDetailPageReadsTheApprovedRequest() throws {
        let json = """
        {"status": 3, "requests": [
          {"id": 21, "status": 2, "type": "movie", "is4k": false, "updatedAt": "2026-12-19T10:00:00.000Z"}
        ], "downloadStatus": []}
        """
        let info = try decoder.decode(SeerrMediaInfo.self, from: Data(json.utf8))
        #expect(info.movieWait(homeRelease: released, now: now) == .notFound)
        let upcoming = date("2027-03-12T00:00:00.000Z")
        #expect(info.movieWait(homeRelease: upcoming, now: now) == .upcoming(upcoming))
    }
}

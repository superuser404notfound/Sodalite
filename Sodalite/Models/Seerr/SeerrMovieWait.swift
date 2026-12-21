import Foundation

/// What an approved movie with nothing in the Radarr queue is waiting for. Seerr reads all of it as
/// PROCESSING, so a title Radarr searched for and found nothing looked exactly like one still on its way.
/// Neither Seerr nor Sodalite sees Radarr's search results, so this is inferred from the release dates
/// and from how long ago Radarr got the movie. The queue still wins: once Radarr grabs a release, the
/// badge shows the download instead.
/// Nonisolated: `SeerrReleases` parses its dates while the detail decodes, off the main actor.
nonisolated enum SeerrMovieWait: Equatable, Sendable {
    /// Not out on digital or disc yet, so the indexers have nothing to offer before that date.
    case upcoming(Date)
    /// Out, and Radarr has had the movie long enough to search for it, yet nothing is in its queue.
    /// Radarr keeps watching its RSS feeds, so this can still turn into a download later.
    case notFound

    /// Radarr searches for a movie when Seerr adds it. Two hours covers that search and a slow
    /// download-sync before an empty queue is read as "nothing found".
    static let searchGrace: TimeInterval = 2 * 3600
    /// A copy usually reaches the indexers within a day of its digital release.
    static let releaseGrace: TimeInterval = 24 * 3600
    /// With no digital or physical date, Radarr treats a movie as released 90 days after its theatrical
    /// release, so the badge uses the same estimate.
    static let theatricalWindow: TimeInterval = 90 * 24 * 3600
    /// A queue that just emptied usually means an import Seerr has not seen yet (its library scan runs
    /// every few minutes), not a failed search, so a title seen downloading stays on Processing this long.
    static let afterQueueGrace: TimeInterval = 30 * 60

    /// - Parameters:
    ///   - homeRelease: `SeerrMovieDetail.homeReleaseDate`; nil leaves the title on Processing.
    ///   - handedOverAt: when the request was approved, i.e. when Radarr got the movie. Seerr keeps no
    ///     approval time, so this is the request's `updatedAt`: an admin edit later restarts the grace,
    ///     which only delays "No source found", never shows it early.
    static func resolve(homeRelease: Date?, handedOverAt: Date?, now: Date = .now) -> SeerrMovieWait? {
        guard let homeRelease else { return nil }
        if homeRelease > now { return .upcoming(homeRelease) }
        guard let handedOverAt,
              now.timeIntervalSince(handedOverAt) >= searchGrace,
              now.timeIntervalSince(homeRelease) >= releaseGrace else { return nil }
        return .notFound
    }

    /// Seerr stamps and TMDB dates, or a bare day ("2007-11-02") read as midnight UTC.
    static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return ISODateParser.parse(raw.contains("T") ? raw : raw + "T00:00:00Z")
    }
}

extension SeerrMovieDetail {
    /// The first day a copy can be on the indexers: the earliest digital or physical release in any
    /// region (a WEB release from one country is enough). Without either, the theatrical date plus
    /// `SeerrMovieWait.theatricalWindow`, as Radarr does. Nil when TMDB has no date at all.
    var homeReleaseDate: Date? {
        if let home = releases?.earliestHome { return home }
        let theatrical = releases?.earliestTheatrical ?? SeerrMovieWait.parseDate(releaseDate)
        return theatrical?.addingTimeInterval(SeerrMovieWait.theatricalWindow)
    }
}

extension SeerrRequest {
    /// The wait for an approved movie request with an empty queue on its own axis. Nil for anything else,
    /// which keeps Seerr's status. `homeRelease` is only read once the request qualifies, so rows that
    /// do not pay no release-date parse.
    func movieWait(homeRelease: @autoclosure () -> Date?, now: Date = .now) -> SeerrMovieWait? {
        guard type == .movie, status == .approved, downloadProgress == nil else { return nil }
        switch mediaStatus {
        case .processing, .unknown, nil: break
        default: return nil
        }
        return SeerrMovieWait.resolve(
            homeRelease: homeRelease(),
            handedOverAt: SeerrMovieWait.parseDate(updatedAt ?? createdAt),
            now: now
        )
    }
}

extension SeerrMediaInfo {
    /// The same reading for a detail page, through the latest approved request behind a Processing movie.
    /// Only the regular copy: the page's badge shows `status`, not the 4K one. The nested requests carry
    /// no media, so the request-level checks above pass on them and this one gates on the media.
    func movieWait(homeRelease: @autoclosure () -> Date?, now: Date = .now) -> SeerrMovieWait? {
        guard displayStatus == .processing, downloadProgress == nil else { return nil }
        let approved = (requests ?? []).filter { $0.status == .approved && $0.is4k != true }
        let latest = approved.max { ($0.updatedAt ?? "") < ($1.updatedAt ?? "") }
        return latest?.movieWait(homeRelease: homeRelease(), now: now)
    }
}

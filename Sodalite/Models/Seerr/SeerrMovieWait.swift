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
    /// release. The badge waits for the same day before saying "No source found".
    static let theatricalWindow: TimeInterval = 90 * 24 * 3600
    /// A queue that just emptied usually means an import Seerr has not seen yet (its library scan runs
    /// every few minutes), not a failed search, so a title seen downloading stays on Processing this long.
    static let afterQueueGrace: TimeInterval = 30 * 60

    /// - Parameters:
    ///   - homeRelease: `SeerrMovieDetail.homeRelease`; nil leaves the title on Processing.
    ///   - handedOverAt: when the request was approved, i.e. when Radarr got the movie. Seerr keeps no
    ///     approval time, so this is the request's `updatedAt`: an admin edit later restarts the grace,
    ///     which only delays "No source found", never shows it early.
    static func resolve(homeRelease: SeerrHomeRelease?, handedOverAt: Date?, now: Date = .now) -> SeerrMovieWait? {
        guard let homeRelease else { return nil }
        // An estimate holds back "No source found", but it is not a date anyone announced: not shown.
        if homeRelease.date > now { return homeRelease.isEstimate ? nil : .upcoming(homeRelease.date) }
        guard let handedOverAt,
              now.timeIntervalSince(handedOverAt) >= searchGrace,
              now.timeIntervalSince(homeRelease.date) >= releaseGrace else { return nil }
        return .notFound
    }

    /// Read with queue entries less than `afterQueueGrace` ago.
    static func queueJustEmptied(lastSeen: Date?, now: Date) -> Bool {
        lastSeen.map { now.timeIntervalSince($0) < afterQueueGrace } ?? false
    }

    /// Seerr stamps and TMDB dates, or a bare day ("2007-11-02") read as midnight UTC.
    static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return ISODateParser.parse(raw.contains("T") ? raw : raw + "T00:00:00Z")
    }
}

/// The first day a copy of a movie can be on the indexers.
nonisolated struct SeerrHomeRelease: Equatable, Sendable {
    let date: Date
    /// Worked out from the theatrical release, not announced.
    var isEstimate = false
}

extension SeerrMovieDetail {
    /// The earliest digital or physical release in any region (a WEB release from one country is enough).
    /// Without either, the theatrical date plus `SeerrMovieWait.theatricalWindow`, as Radarr does. Nil
    /// when TMDB has no date at all.
    var homeRelease: SeerrHomeRelease? {
        if let home = releases?.earliestHome { return SeerrHomeRelease(date: home) }
        let theatrical = releases?.earliestTheatrical ?? SeerrMovieWait.parseDate(releaseDate)
        return theatrical.map {
            SeerrHomeRelease(date: $0.addingTimeInterval(SeerrMovieWait.theatricalWindow), isEstimate: true)
        }
    }
}

extension SeerrRequest {
    /// The wait for an approved regular movie request with an empty queue. Nil for anything else, 4K
    /// included, which keeps Seerr's status. `homeRelease` is only read once the request qualifies, so
    /// rows that do not pay no release-date lookup.
    /// - Parameter queueLastSeen: when the title was last read with queue entries.
    func movieWait(
        homeRelease: @autoclosure () -> SeerrHomeRelease?, queueLastSeen: Date? = nil, now: Date = .now
    ) -> SeerrMovieWait? {
        guard type == .movie, is4k != true, status == .approved, downloadProgress == nil,
              !SeerrMovieWait.queueJustEmptied(lastSeen: queueLastSeen, now: now) else { return nil }
        switch mediaStatus {
        case .processing, .unknown, nil: break
        default: return nil
        }
        let wait = SeerrMovieWait.resolve(
            homeRelease: homeRelease(),
            handedOverAt: SeerrMovieWait.parseDate(updatedAt ?? createdAt),
            now: now
        )
        // Seerr only reads the queue of the server a media is attached to. Without one (no Radarr, a movie
        // added by hand) an empty queue says nothing. A server with queue sync or automatic search turned
        // off cannot be told apart: Seerr shows those settings to admins only.
        if wait == .notFound, let media, media.serviceId == nil { return nil }
        return wait
    }
}

extension SeerrMediaInfo {
    /// The same reading for a detail page, through the latest approved request behind a Processing movie.
    /// Only the regular copy: the page's badge shows `status`, not the 4K one. The nested requests carry
    /// no media, so the request-level checks above pass on them and this one gates on the media.
    func movieWait(
        homeRelease: @autoclosure () -> SeerrHomeRelease?, queueLastSeen: Date? = nil, now: Date = .now
    ) -> SeerrMovieWait? {
        guard displayStatus == .processing, downloadProgress == nil else { return nil }
        let approved = (requests ?? []).filter { $0.status == .approved && $0.is4k != true }
        let latest = approved.max { ($0.updatedAt ?? "") < ($1.updatedAt ?? "") }
        let wait = latest?.movieWait(homeRelease: homeRelease(), queueLastSeen: queueLastSeen, now: now)
        return wait == .notFound && serviceId == nil ? nil : wait
    }
}

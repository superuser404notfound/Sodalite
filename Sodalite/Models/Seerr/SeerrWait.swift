import Foundation

/// What an approved movie or season with nothing in the Radarr/Sonarr queue is waiting for. Seerr reads
/// all of it as PROCESSING, so a title the indexers had nothing for looked exactly like one still on its
/// way. Neither Seerr nor Sodalite sees Radarr's or Sonarr's search results, so this is inferred from the
/// release or air dates and from how long ago the request was handed over. The queue still wins: once a
/// release is grabbed, the badge shows the download instead.
/// Nonisolated: `SeerrReleases` parses its dates while the detail decodes, off the main actor.
nonisolated enum SeerrWait: Equatable, Sendable {
    /// Not out yet (a movie on digital or disc, a season's first episode), so the indexers have nothing
    /// to offer before that date.
    case upcoming(Date)
    /// Out, and Radarr/Sonarr has had it long enough to search for it, yet nothing is in its queue. Both
    /// keep watching their RSS feeds, so this can still turn into a download later.
    case notFound

    /// Radarr and Sonarr search when Seerr adds the title. Two hours covers that search and a slow
    /// download-sync before an empty queue is read as "nothing found".
    static let searchGrace: TimeInterval = 2 * 3600
    /// A copy usually reaches the indexers within a day of its digital release or its broadcast.
    static let releaseGrace: TimeInterval = 24 * 3600
    /// With no digital or physical date, Radarr treats a movie as released 90 days after its theatrical
    /// release, so the badge uses the same estimate.
    static let theatricalWindow: TimeInterval = 90 * 24 * 3600
    /// A queue that just emptied usually means an import Seerr has not seen yet (its library scan runs
    /// every few minutes), not a failed search, so a title seen downloading stays on Processing this long.
    static let afterQueueGrace: TimeInterval = 30 * 60

    /// - Parameters:
    ///   - release: when copies can exist: a movie's `homeReleaseDate`, a season's last episode. Nil
    ///     leaves the title on Processing.
    ///   - handedOverAt: when the request was approved, i.e. when Radarr/Sonarr got the title. Seerr keeps
    ///     no approval time, so this is the request's `updatedAt`: an admin edit later restarts the grace,
    ///     which only delays "No source found", never shows it early.
    static func resolve(release: Date?, handedOverAt: Date?, now: Date = .now) -> SeerrWait? {
        guard let release else { return nil }
        if release > now { return .upcoming(release) }
        guard let handedOverAt,
              now.timeIntervalSince(handedOverAt) >= searchGrace,
              now.timeIntervalSince(release) >= releaseGrace else { return nil }
        return .notFound
    }

    /// A season: upcoming until its first episode airs, then Processing for as long as it airs (Sonarr
    /// grabs each episode as it comes, so an empty queue says nothing about a search then), then the
    /// movie rule from its last episode.
    /// - Parameter finale: when the season's last episode aired; nil while it airs or when unknown.
    static func resolveSeason(premiere: Date?, finale: Date?, handedOverAt: Date?, now: Date = .now) -> SeerrWait? {
        if let premiere, premiere > now { return .upcoming(premiere) }
        guard let finale, finale <= now else { return nil }
        return resolve(release: finale, handedOverAt: handedOverAt, now: now)
    }

    /// Several seasons behind one badge. Any season still on Processing keeps the badge there; otherwise
    /// a season with nothing found outweighs the ones still to come, and an all-upcoming set shows the
    /// earliest date. Nil for no seasons.
    static func combined(_ waits: [SeerrWait?]) -> SeerrWait? {
        var earliest: Date?
        var notFound = false
        for wait in waits {
            switch wait {
            case nil: return nil
            case .notFound: notFound = true
            case .upcoming(let date): earliest = min(earliest ?? date, date)
            }
        }
        if notFound { return .notFound }
        return earliest.map(SeerrWait.upcoming)
    }

    /// Seerr stamps and TMDB dates, or a bare day ("2007-11-02") read as midnight UTC.
    static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return ISODateParser.parse(raw.contains("T") ? raw : raw + "T00:00:00Z")
    }
}

/// When each request (or season) was last read with queue entries, so a queue that just emptied keeps
/// the title on Processing for `SeerrWait.afterQueueGrace` instead of reading as "nothing found".
struct SeerrQueueSightings<Key: Hashable> {
    private var lastSeen: [Key: Date] = [:]

    mutating func note(_ keys: some Sequence<Key>, at now: Date = .now) {
        for key in keys { lastSeen[key] = now }
    }

    func seenRecently(_ key: Key, now: Date = .now) -> Bool {
        guard let seen = lastSeen[key] else { return false }
        return now.timeIntervalSince(seen) < SeerrWait.afterQueueGrace
    }
}

extension SeerrMovieDetail {
    /// The first day a copy can be on the indexers: the earliest digital or physical release in any
    /// region (a WEB release from one country is enough). Without either, the theatrical date plus
    /// `SeerrWait.theatricalWindow`, as Radarr does. Nil when TMDB has no date at all.
    var homeReleaseDate: Date? {
        if let home = releases?.earliestHome { return home }
        let theatrical = releases?.earliestTheatrical ?? SeerrWait.parseDate(releaseDate)
        return theatrical?.addingTimeInterval(SeerrWait.theatricalWindow)
    }
}

extension SeerrTVDetail {
    /// The air date of season `n`'s first episode.
    private func premiere(ofSeason n: Int) -> Date? {
        SeerrWait.parseDate(seasons?.first { $0.seasonNumber == n }?.airDate)
    }

    /// When season `n`'s last episode aired, nil while the season is still airing or when nothing says.
    /// - Parameter episodes: the season's own listing (`/tv/{id}/season/{n}`) when the page has it; every
    ///   episode needs a date there, an undated one is still to come. Without it, TMDB's last and next
    ///   episodes of the show: a season the show has moved past ended by the next season's premiere at
    ///   the latest, an upper bound that can only delay "No source found".
    func finale(ofSeason n: Int, episodes: [SeerrEpisode]?, now: Date = .now) -> Date? {
        if let next = nextEpisodeToAir?.seasonNumber, next <= n { return nil }
        if let episodes, !episodes.isEmpty {
            let dates = episodes.map { SeerrWait.parseDate($0.airDate) }
            guard let last = dates.compactMap(\.self).max(), !dates.contains(nil), last <= now else { return nil }
            return last
        }
        guard let last = lastEpisodeToAir, let lastSeason = last.seasonNumber, lastSeason >= n else { return nil }
        if lastSeason == n { return SeerrWait.parseDate(last.airDate) }
        return (seasons ?? [])
            .filter { $0.seasonNumber > n }
            .compactMap { SeerrWait.parseDate($0.airDate) }
            .min()
    }

    func seasonWait(_ n: Int, episodes: [SeerrEpisode]? = nil, handedOverAt: Date?, now: Date = .now) -> SeerrWait? {
        SeerrWait.resolveSeason(
            premiere: premiere(ofSeason: n),
            finale: finale(ofSeason: n, episodes: episodes, now: now),
            handedOverAt: handedOverAt,
            now: now
        )
    }
}

extension SeerrRequest {
    /// Approved, still in flight on its own axis, and nothing in its queue: the only requests a wait applies to.
    fileprivate var waitsWithEmptyQueue: Bool {
        guard status == .approved, downloadProgress == nil else { return false }
        switch mediaStatus {
        case .processing, .unknown, nil: return true
        default: return false
        }
    }

    fileprivate var handedOverAt: Date? {
        SeerrWait.parseDate(updatedAt ?? createdAt)
    }

    /// The wait for an approved movie request with an empty queue on its own axis. Nil for anything else,
    /// which keeps Seerr's status. `homeRelease` is only read once the request qualifies, so rows that
    /// do not pay no release-date parse.
    func movieWait(homeRelease: @autoclosure () -> Date?, now: Date = .now) -> SeerrWait? {
        guard type == .movie, waitsWithEmptyQueue else { return nil }
        return SeerrWait.resolve(release: homeRelease(), handedOverAt: handedOverAt, now: now)
    }

    /// The same for a series request, over the seasons it asked for (`SeerrWait.combined`). Lists have no
    /// season listing, so each season reads the show's own dates. A partly available series keeps its
    /// badge: its media is no longer Processing.
    func seriesWait(show: SeerrTVDetail?, now: Date = .now) -> SeerrWait? {
        guard type == .tv, waitsWithEmptyQueue, let seasons, !seasons.isEmpty, let show else { return nil }
        let handedOverAt = handedOverAt
        return SeerrWait.combined(seasons.map { show.seasonWait($0.seasonNumber, handedOverAt: handedOverAt, now: now) })
    }
}

extension SeerrMediaInfo {
    /// The same reading for a detail page, through the latest approved request behind a Processing movie.
    /// Only the regular copy: the page's badge shows `status`, not the 4K one. The nested requests carry
    /// no media, so the request-level checks above pass on them and this one gates on the media.
    func movieWait(homeRelease: @autoclosure () -> Date?, now: Date = .now) -> SeerrWait? {
        guard displayStatus == .processing, downloadProgress == nil else { return nil }
        return latestApproved { _ in true }?.movieWait(homeRelease: homeRelease(), now: now)
    }

    /// Season `n` of a series page: Processing on its own (`SeerrSeasonStatusResolver`), nothing of it in
    /// the regular queue, and the latest approved request covering it gives the handover time.
    func seasonWait(_ n: Int, show: SeerrTVDetail, episodes: [SeerrEpisode]?, now: Date = .now) -> SeerrWait? {
        guard SeerrSeasonStatusResolver.status(seasonNumber: n, mediaInfo: self) == .processing,
              !(downloadStatus ?? []).contains(where: { $0.mayBelong(to: [n]) }),
              let request = latestApproved({ $0.covers(season: n) })
        else { return nil }
        return show.seasonWait(n, episodes: episodes, handedOverAt: request.handedOverAt, now: now)
    }

    /// The title badge of a Processing series: its Processing seasons taken together
    /// (`SeerrWait.combined`), each read by `seasonWait`, the page's reading of one season.
    func seriesWait(show: SeerrTVDetail, seasonWait: (Int) -> SeerrWait?) -> SeerrWait? {
        guard displayStatus == .processing else { return nil }
        let processing = (show.seasons ?? []).map(\.seasonNumber).filter {
            $0 > 0 && SeerrSeasonStatusResolver.status(seasonNumber: $0, mediaInfo: self) == .processing
        }
        return SeerrWait.combined(processing.map(seasonWait))
    }

    private func latestApproved(_ covers: (SeerrRequest) -> Bool) -> SeerrRequest? {
        (requests ?? [])
            .filter { $0.status == .approved && $0.is4k != true && covers($0) }
            .max { ($0.updatedAt ?? "") < ($1.updatedAt ?? "") }
    }
}

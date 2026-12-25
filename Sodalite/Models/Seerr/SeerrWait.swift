import Foundation

/// What an approved movie or season with nothing in the Radarr/Sonarr queue is waiting for. Seerr reads
/// all of it as PROCESSING and exposes no search result, so this is inferred from the release or air dates
/// and the time since approval.
/// Nonisolated: `SeerrReleases` parses its dates while the detail decodes, off the main actor.
nonisolated enum SeerrWait: Equatable, Sendable {
    /// Not out yet: a movie on digital or disc, a season's first episode.
    case upcoming(Date)
    /// Out and searched for, yet nothing is queued. Can still turn into a download later (RSS feeds).
    case notFound

    /// Covers the search Radarr/Sonarr runs when Seerr adds the title, and a slow download-sync.
    static let searchGrace: TimeInterval = 2 * 3600
    /// A copy usually reaches the indexers within a day of its digital release or its broadcast.
    static let releaseGrace: TimeInterval = 24 * 3600
    /// With no digital or physical date, Radarr counts a movie as released this long after its theatrical one.
    static let theatricalWindow: TimeInterval = 90 * 24 * 3600
    /// A home release this long after the theatrical one is a new edition of an old film, not its first copy.
    static let reissueGap: TimeInterval = 365 * 24 * 3600
    /// A queue that just emptied usually means an import Seerr's library scan has not seen yet.
    static let afterQueueGrace: TimeInterval = 30 * 60

    /// - Parameters:
    ///   - isEstimate: nobody announced `release`: it holds back "No source found" but is not shown.
    ///   - handedOverAt: the request's `updatedAt`, as Seerr keeps no approval time. A later admin edit only
    ///     delays "No source found".
    static func resolve(
        release: Date?, isEstimate: Bool = false, handedOverAt: Date?, now: Date = .now
    ) -> SeerrWait? {
        guard let release else { return nil }
        if release > now { return isEstimate ? nil : .upcoming(release) }
        guard let handedOverAt,
              now.timeIntervalSince(handedOverAt) >= searchGrace,
              now.timeIntervalSince(release) >= releaseGrace else { return nil }
        return .notFound
    }

    /// A season stays on Processing while it airs: Sonarr grabs each episode as it comes, so an empty queue
    /// says nothing about a search then.
    /// - Parameter finale: when the last episode aired; nil while the season airs or when unknown.
    static func resolveSeason(premiere: Date?, finale: Date?, handedOverAt: Date?, now: Date = .now) -> SeerrWait? {
        if let premiere, premiere > now { return .upcoming(premiere) }
        guard let finale, finale <= now else { return nil }
        return resolve(release: finale, handedOverAt: handedOverAt, now: now)
    }

    /// Several seasons behind one badge: Processing wins, then nothing found, then the earliest date.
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

    static func queueJustEmptied(lastSeen: Date?, now: Date) -> Bool {
        lastSeen.map { now.timeIntervalSince($0) < afterQueueGrace } ?? false
    }

    /// Seerr only reads the queue of the server a media is attached to, so without one an empty queue says
    /// nothing. A server with queue sync or automatic search turned off cannot be told apart: Seerr shows
    /// those settings to admins only.
    static func checkingServer(_ wait: SeerrWait?, serviceId: Int?) -> SeerrWait? {
        wait == .notFound && serviceId == nil ? nil : wait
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
    /// Without either, the theatrical date plus `SeerrWait.theatricalWindow`, as Radarr does. TMDB often
    /// lists no home release for an older film until a new disc edition comes, so one a year or more after
    /// the theatrical date does not count.
    var homeRelease: SeerrHomeRelease? {
        let theatrical = releases?.earliestTheatrical ?? SeerrWait.parseDate(releaseDate)
        if let home = releases?.earliestHome,
           theatrical.map({ home.timeIntervalSince($0) < SeerrWait.reissueGap }) ?? true {
            return SeerrHomeRelease(date: home)
        }
        return theatrical.map {
            SeerrHomeRelease(date: $0.addingTimeInterval(SeerrWait.theatricalWindow), isEstimate: true)
        }
    }
}

extension SeerrTVDetail {
    private func season(_ n: Int) -> SeerrSeason? {
        seasons?.first { $0.seasonNumber == n }
    }

    /// When season `n`'s last episode aired; nil while it airs or when nothing says.
    /// - Parameter episodes: the season's own listing when the page has it. Without it, TMDB's last and next
    ///   episodes of the show: a season the show has moved past ended by the next premiere at the latest,
    ///   an upper bound that can only delay "No source found".
    func finale(ofSeason n: Int, episodes: [SeerrEpisode]?, now: Date = .now) -> Date? {
        if let next = nextEpisodeToAir?.seasonNumber, next <= n { return nil }
        let lastSeason = lastEpisodeToAir?.seasonNumber ?? 0
        // TMDB announces no next episode during a break either: then only the season's full count says it is over.
        func isComplete(_ aired: Int) -> Bool {
            nextEpisodeToAir != nil || lastSeason > n || (season(n)?.episodeCount).map { aired >= $0 } ?? false
        }
        if let episodes, !episodes.isEmpty {
            let dates = episodes.compactMap { SeerrWait.parseDate($0.airDate) }
            guard dates.count == episodes.count, isComplete(episodes.count),
                  let last = dates.max(), last <= now else { return nil }
            return last
        }
        guard let last = lastEpisodeToAir, lastSeason >= n else { return nil }
        if lastSeason == n {
            // A number past the season's count means the show counts through its seasons (long-running anime),
            // which says nothing about how far this one is.
            let countsThrough = last.episodeNumber > season(n)?.episodeCount ?? .max
            return isComplete(countsThrough ? 0 : last.episodeNumber) ? SeerrWait.parseDate(last.airDate) : nil
        }
        return (seasons ?? [])
            .filter { $0.seasonNumber > n }
            .compactMap { SeerrWait.parseDate($0.airDate) }
            .min()
    }

    func seasonWait(_ n: Int, episodes: [SeerrEpisode]? = nil, handedOverAt: Date?, now: Date = .now) -> SeerrWait? {
        SeerrWait.resolveSeason(
            premiere: SeerrWait.parseDate(season(n)?.airDate),
            finale: finale(ofSeason: n, episodes: episodes, now: now),
            handedOverAt: handedOverAt,
            now: now
        )
    }

    /// Every season something in the queue may belong to: all of them for a season pack.
    var seasonsInQueue: [Int] {
        let items = mediaInfo?.downloadStatus ?? []
        return (seasons ?? []).map(\.seasonNumber).filter { n in items.contains { $0.mayBelong(to: [n]) } }
    }
}

extension SeerrRequest {
    /// The only requests a wait applies to. 4K requests keep Seerr's status.
    fileprivate func waitsWithEmptyQueue(queueLastSeen: Date?, now: Date) -> Bool {
        guard is4k != true, status == .approved, downloadProgress == nil,
              !SeerrWait.queueJustEmptied(lastSeen: queueLastSeen, now: now) else { return false }
        switch mediaStatus {
        case .processing, .unknown, nil: return true
        default: return false
        }
    }

    fileprivate var handedOverAt: Date? {
        SeerrWait.parseDate(updatedAt ?? createdAt)
    }

    /// Nil keeps Seerr's status. `homeRelease` is only read once the request qualifies.
    /// - Parameter queueLastSeen: when the title was last read with queue entries.
    func movieWait(
        homeRelease: @autoclosure () -> SeerrHomeRelease?, queueLastSeen: Date? = nil, now: Date = .now
    ) -> SeerrWait? {
        guard type == .movie, waitsWithEmptyQueue(queueLastSeen: queueLastSeen, now: now) else { return nil }
        let release = homeRelease()
        let wait = SeerrWait.resolve(
            release: release?.date, isEstimate: release?.isEstimate ?? false, handedOverAt: handedOverAt, now: now
        )
        return media.map { SeerrWait.checkingServer(wait, serviceId: $0.serviceId) } ?? wait
    }

    /// The same over the seasons a series request asked for. Specials are left out: they keep coming for
    /// years, so no date says they are over.
    func seriesWait(show: SeerrTVDetail?, queueLastSeen: Date? = nil, now: Date = .now) -> SeerrWait? {
        guard type == .tv, waitsWithEmptyQueue(queueLastSeen: queueLastSeen, now: now), let seasons, let show
        else { return nil }
        let handedOverAt = handedOverAt
        return SeerrWait.checkingServer(SeerrWait.combined(
            seasons.map(\.seasonNumber).filter { $0 > 0 }
                .map { show.seasonWait($0, handedOverAt: handedOverAt, now: now) }
        ), serviceId: media?.serviceId)
    }
}

extension SeerrMediaInfo {
    /// The same reading for a detail page, through the latest approved request. Nested requests carry no
    /// media, so the status and server are checked here.
    func movieWait(
        homeRelease: @autoclosure () -> SeerrHomeRelease?, queueLastSeen: Date? = nil, now: Date = .now
    ) -> SeerrWait? {
        guard displayStatus == .processing, downloadProgress == nil else { return nil }
        let wait = latestApproved { _ in true }?
            .movieWait(homeRelease: homeRelease(), queueLastSeen: queueLastSeen, now: now)
        return SeerrWait.checkingServer(wait, serviceId: serviceId)
    }

    /// Season `n` of a series page, through the latest approved request covering it.
    /// - Parameter queueLastSeen: when the season was last among `SeerrTVDetail.seasonsInQueue`.
    func seasonWait(
        _ n: Int, show: SeerrTVDetail, episodes: [SeerrEpisode]?, queueLastSeen: Date? = nil, now: Date = .now
    ) -> SeerrWait? {
        guard !SeerrWait.queueJustEmptied(lastSeen: queueLastSeen, now: now),
              SeerrSeasonStatusResolver.status(seasonNumber: n, mediaInfo: self) == .processing,
              !(downloadStatus ?? []).contains(where: { $0.mayBelong(to: [n]) }),
              let request = latestApproved({ $0.covers(season: n) })
        else { return nil }
        let wait = show.seasonWait(n, episodes: episodes, handedOverAt: request.handedOverAt, now: now)
        return SeerrWait.checkingServer(wait, serviceId: serviceId)
    }

    /// The title badge of a Processing series: its Processing seasons taken together.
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

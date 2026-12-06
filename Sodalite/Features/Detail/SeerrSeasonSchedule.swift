import Foundation

/// One tab of a series page's season bar: a season the library holds, or one only Seerr knows.
struct SeasonTabEntry: Identifiable, Equatable {
    let id: String
    let name: String
    /// nil for a season the library does not hold.
    let librarySeason: MediaItem?
    /// Set for a season only Seerr knows.
    let announcedSeasonNumber: Int?

    var isAnnounced: Bool { announcedSeasonNumber != nil }

    static func announcedID(seasonNumber: Int) -> String { "seerr-season:\(seasonNumber)" }

    static func == (lhs: SeasonTabEntry, rhs: SeasonTabEntry) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.announcedSeasonNumber == rhs.announcedSeasonNumber
    }
}

/// What Seerr (TMDB) knows about a show beyond what the library holds: seasons the library has
/// none of, and episodes of a held season that have not aired yet. Aired episodes missing from a
/// held season are left out on purpose, a gap there is Sonarr's business and would read as broken.
enum SeerrSeasonSchedule {

    /// The library's seasons with the ones only Seerr knows slotted in by number. Specials (season 0)
    /// from Seerr are never added, and neither is a season without a single episode listed yet.
    static func tabs(library: [MediaItem], seerr: [SeerrSeason]) -> [SeasonTabEntry] {
        let held = Set(library.compactMap(\.indexNumber))
        let announced = seerr
            .filter { $0.seasonNumber > 0 && !held.contains($0.seasonNumber) && ($0.episodeCount ?? 0) > 0 }
            .sorted { $0.seasonNumber < $1.seasonNumber }

        var result = library.map {
            SeasonTabEntry(id: $0.id, name: $0.name, librarySeason: $0, announcedSeasonNumber: nil)
        }
        for season in announced {
            let entry = SeasonTabEntry(
                id: SeasonTabEntry.announcedID(seasonNumber: season.seasonNumber),
                name: name(of: season),
                librarySeason: nil,
                announcedSeasonNumber: season.seasonNumber
            )
            // Before the first numbered season that comes after it. Specials stay where the library
            // put them, and a season without a number says nothing about the order.
            let index = result.firstIndex { tab in
                let number = tab.librarySeason?.indexNumber ?? tab.announcedSeasonNumber
                guard let number, number > 0 else { return false }
                return number > season.seasonNumber
            }
            if let index { result.insert(entry, at: index) } else { result.append(entry) }
        }
        return result
    }

    /// Seerr's own name ("Season 3"), or a numbered one when it sent none.
    static func name(of season: SeerrSeason) -> String {
        if let name = season.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        return String(
            format: String(localized: "catalog.allRequests.edit.season.format", defaultValue: "Season %d"),
            season.seasonNumber
        )
    }

    /// The Seerr episodes to show after the library's own. For a held season only those not in the
    /// library that air today or later (or have no date yet); for a season only Seerr knows, all.
    static func extraEpisodes(
        seerr: [SeerrEpisode], library: [MediaItem], isAnnouncedSeason: Bool,
        now: Date, calendar: Calendar
    ) -> [SeerrEpisode] {
        let sorted = seerr.sorted { $0.episodeNumber < $1.episodeNumber }
        guard !isAnnouncedSeason else { return sorted }
        let held = Set(library.flatMap(heldNumbers))
        return sorted.filter { episode in
            guard !held.contains(episode.episodeNumber) else { return false }
            guard let day = DateComponents(calendarDayOf: episode.airDate) else { return true }
            guard let days = HomeUpcoming.daysUntil(day: day, now: now, calendar: calendar) else { return true }
            return days >= 0
        }
    }

    /// A double episode file (E01-E02) holds both numbers. Only the first reaches the Domain, so
    /// the second stays out by the date filter alone, which is enough: it has aired.
    private static func heldNumbers(_ episode: MediaItem) -> [Int] {
        episode.indexNumber.map { [$0] } ?? []
    }

    /// A Seerr episode as a card the row can draw. Virtual, so nothing plays it; the id is
    /// namespaced so it never collides with a library item.
    static func item(for episode: SeerrEpisode, seasonNumber: Int, series: MediaItem) -> MediaItem {
        let day = DateComponents(calendarDayOf: episode.airDate)
        return MediaItem(
            id: "seerr-episode:\(series.id):\(seasonNumber):\(episode.episodeNumber)",
            name: episode.name ?? "",
            overview: episode.overview,
            kind: .episode,
            seriesName: series.name,
            seriesId: series.id,
            parentIndexNumber: seasonNumber,
            indexNumber: episode.episodeNumber,
            runtime: episode.runtime.flatMap { $0 > 0 ? .seconds($0 * 60) : nil },
            premiereDay: day,
            isVirtual: true,
            serverID: series.serverID
        )
    }

    /// Seerr's "available" for a season the library holds none of is stale, so it reads as
    /// deleted and can be asked for again.
    static func requestStatus(seerr: SeerrMediaStatus?, libraryHoldsSeason: Bool) -> SeerrMediaStatus? {
        if seerr == .available || seerr == .partiallyAvailable, !libraryHoldsSeason { return .deleted }
        return seerr
    }

    /// TMDB's still for the card, nil without one (the card then draws its placeholder).
    static func stillURL(for episode: SeerrEpisode) -> URL? {
        SeerrImageURL.backdrop(path: episode.stillPath, size: .w780)
    }

    /// Whether the card's day lies ahead of today, which decides its badge.
    static func isUpcoming(_ item: MediaItem, now: Date, calendar: Calendar) -> Bool {
        guard let day = item.premiereDay,
              let days = HomeUpcoming.daysUntil(day: day, now: now, calendar: calendar) else { return true }
        return days >= 0
    }
}

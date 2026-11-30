import Foundation

// Home's rows on Silo. Continue Watching and Next Up come out of Silo's own `home/sections`, where
// Continue Watching merges both by default (`ui.next_up_mode: combined`) and marks each card with
// `item_source`. With `separate` the server adds a row of type `next_up` for the next-up cards.

/// `Section` of `GET home/sections`. Only the rows Sodalite reads are looked at.
nonisolated struct SiloSectionDTO: Decodable, Sendable {
    let id: String
    let sectionType: String?
    let title: String?
    let totalCount: Int?
    let items: SiloList<SiloCatalogItemDTO>?
}

nonisolated struct SiloSectionCollectionDTO: Decodable, Sendable {
    private let entries: SiloList<SiloSectionDTO>?
    var sections: [SiloSectionDTO] { entries?.values ?? [] }
    private enum CodingKeys: String, CodingKey { case entries = "sections" }
}

/// `CalendarEvent`: an episode, a movie's home release, or a season premiere.
nonisolated struct SiloCalendarEventDTO: Decodable, Sendable {
    let contentId: String
    let type: String?
    /// The movie's or the show's title.
    let title: String?
    let episodeTitle: String?
    let seriesId: String?
    let seasonNumber: Int?
    let episodeNumber: Int?
    let airDate: String?
    /// The day in the viewer's zone, the one the event is listed under.
    let localAirDate: String?
    let airAt: String?
    let watched: Bool?
    let posterUrl: String?
    let posterThumbhash: String?
}

nonisolated struct SiloCalendarDayDTO: Decodable, Sendable {
    let date: String?
    let items: SiloList<SiloCalendarEventDTO>?
}

nonisolated struct SiloCalendarDTO: Decodable, Sendable {
    let events: SiloList<SiloCalendarDayDTO>?

    /// Every day's events in the order Silo lists them, soonest first.
    var flattened: [SiloCalendarEventDTO] {
        (events?.values ?? []).flatMap { $0.items?.values ?? [] }
    }
}

extension SiloCalendarEventDTO {
    nonisolated func toMediaItem() -> MediaItem {
        let isMovie = type == "movie"
        let day = SiloMapping.nonEmpty(localAirDate) ?? SiloMapping.nonEmpty(airDate)
        var state = UserState.none
        state.played = watched ?? false
        return MediaItem(
            id: contentId,
            name: isMovie ? (title ?? "") : (SiloMapping.nonEmpty(episodeTitle) ?? title ?? ""),
            // A season premiere is the first episode airing; Home treats it as that episode.
            kind: isMovie ? .movie : .episode,
            seriesName: isMovie ? nil : SiloMapping.nonEmpty(title),
            seriesId: isMovie ? nil : SiloMapping.nonEmpty(seriesId),
            parentIndexNumber: seasonNumber,
            indexNumber: episodeNumber,
            premiere: SiloMapping.date(airAt) ?? SiloMapping.date(day),
            premiereDay: DateComponents(calendarDayOf: day),
            artwork: ArtworkSet(
                primary: SiloArtworkResolver.ref(posterUrl),
                placeholders: SiloMapping.placeholders([(.primary, posterThumbhash)])
            ),
            reportsImages: true,
            userState: state
        )
    }
}

/// The Home requests. Only what `listHomeSections`, `listCatalogItems` and `getCalendar` declare.
nonisolated enum SiloHomeEncoding {
    /// `GET catalog` takes up to 200 a page.
    static let maxLatest = 200
    /// How far ahead the Upcoming row looks. `calendar` takes a window of up to 30 days.
    static let upcomingDays = 14

    /// No `item_limit`: Silo answers it only when `home/capabilities` says so, and an older server
    /// refuses it. Each row then keeps its own limit.
    static func sectionsRequest() -> SiloRequest {
        SiloRequest("home/sections", query: SiloQueryEncoding.imageQuery("medium"), scope: .profile)
    }

    /// The newest titles of one library or of all, nil when the kinds asked are ones Silo does not
    /// have (an unscoped browse would answer the whole catalog instead). `libraryType` is the
    /// parent's, for a request without kinds.
    static func latestRequest(
        parentID: String?, kinds: [MediaKind]?, limit: Int, libraryType: LibraryType? = nil
    ) -> SiloRequest? {
        var query: [URLQueryItem] = []
        if let parentID { query.append(URLQueryItem(name: "library_id", value: parentID)) }
        if let kinds, !kinds.isEmpty {
            switch SiloQueryEncoding.scope(for: kinds) {
            case .type(let type): query.append(URLQueryItem(name: "type", value: type))
            case .nothing: return nil
            case .unscoped, .titlesWithoutEpisodes: break
            }
        }
        query.append(URLQueryItem(name: "sort", value: latestSort(kinds: kinds, libraryType: libraryType)))
        query.append(URLQueryItem(name: "limit", value: String(min(max(limit, 1), maxLatest))))
        return SiloRequest("catalog", query: query + SiloQueryEncoding.imageQuery("medium"), scope: .profile)
    }

    /// Shows order by their newest episode, like Jellyfin's Latest Shows: a show's own `added_at`
    /// is when it first arrived, so a new episode of an old show would never come up. Movies and
    /// episodes never carry `latest_episode_added` (`docs/catalog-api.md`), so they keep `added_at`.
    static func latestSort(kinds: [MediaKind]?, libraryType: LibraryType?) -> String {
        let shows = if let kinds, !kinds.isEmpty {
            kinds.contains(.series) && !kinds.contains(.movie)
        } else {
            libraryType == .tvshows
        }
        return shows ? "-latest_episode_added" : "-added_at"
    }

    /// Today and the next 14 days, as the viewer's days in the viewer's zone.
    static func calendarRequest(now: Date, timeZone: TimeZone) -> SiloRequest {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let end = calendar.date(byAdding: .day, value: upcomingDays, to: now) ?? now
        let style = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()
        return SiloRequest("calendar", query: [
            URLQueryItem(name: "start", value: now.formatted(style)),
            URLQueryItem(name: "end", value: end.formatted(style)),
            URLQueryItem(name: "timezone", value: timeZone.identifier),
        ], scope: .profile)
    }
}

/// Reads Home's sections. Continue Watching and Next Up both come out of one answer, and the
/// combined row asks for both at once, so a read already on its way is shared.
@MainActor
final class SiloHomeService {
    private let client: SiloClient
    private var inFlight: Task<[SiloSectionDTO], Error>?

    init(client: SiloClient) {
        self.client = client
    }

    func sections() async throws -> [SiloSectionDTO] {
        if let inFlight { return try await inFlight.value }
        let client = client
        let task = Task { try await client.send(SiloHomeEncoding.sectionsRequest(), as: SiloSectionCollectionDTO.self).sections }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }

    /// The in-progress cards of Continue Watching. Audiobooks and anything else Home cannot play
    /// as video are left out.
    func resumeItems(limit: Int) async throws -> [MediaItem] {
        let cards = try await sections()
            .first { $0.sectionType == "continue_watching" }?.items?.values ?? []
        return Self.playable(cards.filter { $0.itemSource == "in_progress" }, limit: limit)
    }

    /// The next-up cards of Continue Watching, then a separate Next Up row when the server has one.
    func nextUp(limit: Int) async throws -> [MediaItem] {
        let all = try await sections()
        let merged = all.first { $0.sectionType == "continue_watching" }?.items?.values
            .filter { $0.itemSource == "next_up" } ?? []
        let separate = all.filter { $0.sectionType == "next_up" }.flatMap { $0.items?.values ?? [] }
        var seen = Set<String>()
        return Self.playable((merged + separate).filter { seen.insert($0.contentId).inserted }, limit: limit)
    }

    /// Section types Sodalite draws as rows of its own (Continue Watching, Next Up, the Latest
    /// rows) or cannot draw from cards (a row of collections has no items).
    private static let ownRowTypes: Set<String> = ["continue_watching", "next_up", "collection_posters"]

    static func offersAsRow(_ section: SiloSectionDTO) -> Bool {
        guard let type = section.sectionType, !ownRowTypes.contains(type), !type.hasPrefix("recently_added") else { return false }
        return !(section.title ?? "").isEmpty
    }

    func serverSections() async throws -> [ServerSection] {
        try await sections().filter(Self.offersAsRow).compactMap { section in
            section.title.map { ServerSection(id: section.id, title: $0) }
        }
    }

    func sectionItems(id: String, limit: Int) async throws -> Page<MediaItem> {
        guard let section = try await sections().first(where: { $0.id == id && Self.offersAsRow($0) }) else {
            return Page(items: [], total: 0)
        }
        let items = Array((section.items?.values ?? []).map { $0.toMediaItem() }.prefix(max(limit, 0)))
        return Page(items: items, total: section.totalCount ?? items.count)
    }

    private static func playable(_ cards: [SiloCatalogItemDTO], limit: Int) -> [MediaItem] {
        Array(cards.map { $0.toMediaItem() }.filter { $0.kind == .movie || $0.kind == .episode }.prefix(max(limit, 0)))
    }
}

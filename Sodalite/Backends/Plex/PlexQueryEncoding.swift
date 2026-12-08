import Foundation

/// Where a list query reads from, once the service knows what its `parent` is.
nonisolated enum PlexQueryScope: Equatable, Sendable {
    /// One section's `all`, or every section's (`/library/all`) without a key.
    case library(sectionKey: String?)
    /// A show's episodes, filtered through the whole library (`show.id=`).
    case show(String)
    /// A season's episodes, the same way (`season.id=`).
    case season(String)
    /// A collection's members.
    case collection(String)
    /// Any other item's direct children (a show's seasons), as Plex lists them.
    case children(String)
}

/// The slot a letter starts at in a title-sorted grid, counted from `firstCharacter`'s answer.
/// `firstCharacter` groups titles by the first character of their sort title, with `#` for
/// anything that is no letter, and honours the same filters as `all` (measured).
nonisolated enum PlexLetterBound: Equatable, Sendable {
    /// Titles before the letter (`MediaQuery.nameBefore`, an ascending rail).
    case before(String)
    /// Titles at or past the letter (`nameFromOrAfter`, a descending rail). `{` follows `z`.
    case fromOrAfter(String)

    func count(in letters: [PlexDirectoryDTO]) -> Int {
        letters.reduce(0) { total, entry in
            guard let size = entry.size else { return total }
            let rank = Self.rank(entry.key ?? entry.title ?? "")
            switch self {
            case .before(let value): return rank < Self.rank(value) ? total + size : total
            case .fromOrAfter(let value): return rank >= Self.rank(value) ? total + size : total
            }
        }
    }

    /// `#` (and anything that is no letter) is 0, A to Z are 1 to 26, `{` is 27. A first character
    /// outside Latin (`Я`, `あ`) ranks with `#`, the same bucket `AlphabetIndex.letter(for:)` puts
    /// such a title in, so the rail and the count agree on it. Where PMS sorts such titles is not
    /// measured (the test library has none); if it puts them after Z, the slots past `#` are off by
    /// their number.
    private static func rank(_ raw: String) -> Int {
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive],
                                 locale: Locale(identifier: "en_US_POSIX"))
        guard let first = folded.unicodeScalars.first else { return 0 }
        if first == "{" { return 27 }
        guard ("a"..."z").contains(first) else { return 0 }
        return Int(first.value - UnicodeScalar("a").value) + 1
    }
}

/// A `MediaQuery` as a Plex request.
nonisolated struct PlexEncodedQuery: Sendable {
    var request: PlexRequest
    /// Fields Plex has no filter for, left out and named in one log line.
    var dropped: [String]
    /// Nothing can match (favorites on a server without them, a provider id Plex cannot filter by),
    /// so the service answers an empty page without asking.
    var unanswerable: Bool
    /// Only the total is wanted.
    var countOnly: Bool
    /// The request is `firstCharacter`, counted by this bound.
    var letterBound: PlexLetterBound?
}

/// Turns a `MediaQuery` into Plex's media-query form. Every operator below was measured against a
/// PMS: a comma inside one key ORs, a repeated key ANDs, `key>=` and `key<=` are inclusive bounds,
/// shows filter their watch state through `unwatchedLeaves`, and paging rides in the query as
/// `X-Plex-Container-Start` / `-Size`.
nonisolated enum PlexQueryEncoding {
    static func encode(_ query: MediaQuery, scope: PlexQueryScope) -> PlexEncodedQuery {
        var dropped = Set<String>()
        var unanswerable = false

        let letterBound: PlexLetterBound? = if let before = query.nameBefore {
            .before(before)
        } else if let from = query.nameFromOrAfter {
            .fromOrAfter(from)
        } else {
            nil
        }

        let path: String
        var items: [URLQueryItem] = []
        var filters = true
        switch scope {
        case .library(let key?):
            path = letterBound == nil ? "/library/sections/\(key)/all" : "/library/sections/\(key)/firstCharacter"
        case .library(nil):
            // With a letter bound nothing goes out: only a section counts letters (`PlexCatalog`).
            path = "/library/all"
        case .show, .season:
            path = "/library/all"
        case .collection(let id):
            path = "/library/collections/\(id)/children"
            filters = false
        case .children(let id):
            path = "/library/metadata/\(id)/children"
            filters = false
        }

        // `type`: what the scope lists. A show or season scope lists episodes.
        let kinds = query.kinds ?? []
        let numbers = kinds.compactMap(\.plexTypeNumber)
        if !kinds.isEmpty, numbers.isEmpty { unanswerable = true }
        if numbers.count < kinds.count, !numbers.isEmpty { dropped.insert("kinds") }
        switch scope {
        case .show(let id):
            items.append(URLQueryItem(name: "type", value: "4"))
            items.append(URLQueryItem(name: "show.id", value: id))
        case .season(let id):
            items.append(URLQueryItem(name: "type", value: "4"))
            items.append(URLQueryItem(name: "season.id", value: id))
        case .library:
            if !numbers.isEmpty {
                items.append(URLQueryItem(name: "type", value: numbers.map(String.init).joined(separator: ",")))
            }
        case .collection, .children:
            break
        }

        if letterBound == nil, let sort = sortValue(query) {
            items.append(URLQueryItem(name: "sort", value: sort))
        }

        if filters {
            items += filterItems(query, dropped: &dropped)
        } else if hasFilters(query) {
            dropped.insert("filters under \(scope.name)")
        }
        if query.favoriteOnly == true || query.states.contains(.favorite) { unanswerable = true }
        if query.externalID != nil { unanswerable = true }

        if letterBound == nil, query.fields.level != .minimal {
            items.append(URLQueryItem(name: "includeGuids", value: "1"))
        }

        var countOnly = false
        if letterBound == nil {
            switch query.page {
            case .offset(let start, let limit):
                if let limit {
                    items.append(URLQueryItem(name: "X-Plex-Container-Start", value: String(max(start ?? 0, 0))))
                    items.append(URLQueryItem(name: "X-Plex-Container-Size", value: String(max(limit, 0))))
                    countOnly = limit == 0
                } else if let start, start > 0 {
                    items.append(URLQueryItem(name: "X-Plex-Container-Start", value: String(start)))
                }
            case .cursor:
                assertionFailure("Plex pages by offset; a cursor page is a programming error")
            }
        }

        return PlexEncodedQuery(
            request: PlexRequest(path, query: items),
            dropped: dropped.sorted(),
            unanswerable: unanswerable,
            countOnly: countOnly,
            letterBound: letterBound
        )
    }

    // MARK: Sort

    private static func sortValue(_ query: MediaQuery) -> String? {
        guard !query.sort.isEmpty else { return nil }
        let kinds = query.kinds ?? []
        let episodes = !kinds.isEmpty && kinds.allSatisfy { $0 == .episode }
        let descending = query.direction == .descending
        var fields: [String] = []
        for key in query.sort {
            let field: String
            switch key {
            case .title: field = "titleSort"
            case .seriesTitle: field = episodes ? "show.titleSort" : "titleSort"
            case .random:
                fields.append("random")
                continue
            case .premiereDate: field = "originallyAvailableAt"
            case .productionYear: field = "year"
            case .dateAdded: field = "addedAt"
            case .datePlayed: field = "lastViewedAt"
            // `communityRating` maps from `audienceRating`; Plex's `rating` is the critics' score and
            // is empty with the default agents' settings.
            case .communityRating: field = "audienceRating"
            case .runtime: field = "duration"
            case .playCount: field = "viewCount"
            // A show's own `addedAt` is when it first arrived.
            case .lastContentAdded: field = "episode.addedAt"
            case .parentIndex: field = "season.index"
            // `parentIndex`/`index` as sort fields answer 500 on episodes; the scoped names work.
            case .index: field = episodes ? "episode.index" : "index"
            }
            fields.append(descending ? field + ":desc" : field)
        }
        return fields.joined(separator: ",")
    }

    // MARK: Filters

    private static func hasFilters(_ query: MediaQuery) -> Bool {
        query.genres?.isEmpty == false || query.genreIDs?.isEmpty == false || query.studioNames?.isEmpty == false
            || query.studioIDs?.isEmpty == false || query.officialRatings?.isEmpty == false
            || query.years?.isEmpty == false || query.premieredAfter != nil || query.premieredBefore != nil
            || !query.states.subtracting([.favorite]).isEmpty || query.personIDs?.isEmpty == false
            || query.isHD != nil || query.is4K != nil || query.audioLanguages?.isEmpty == false
            || query.subtitleLanguages?.isEmpty == false
    }

    private static func filterItems(_ query: MediaQuery, dropped: inout Set<String>) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        func add(_ name: String, _ values: [String]?) {
            guard let values, !values.isEmpty else { return }
            items.append(URLQueryItem(name: name, value: values.joined(separator: ",")))
        }

        add("genre", query.genres)
        add("genre", query.genreIDs)
        // Names replace the menu's ids, the way `MediaQuery.studioIDs` says servers treat both.
        add("studio", query.studioNames?.isEmpty == false ? query.studioNames : query.studioIDs)
        add("contentRating", query.officialRatings)
        add("year", query.years?.map(String.init))
        if let after = query.premieredAfter { items.append(URLQueryItem(name: "originallyAvailableAt>", value: day(after))) }
        if let before = query.premieredBefore { items.append(URLQueryItem(name: "originallyAvailableAt<", value: day(before))) }

        // A show is watched when every episode is; its own `unwatched` means "never touched".
        let kinds = query.kinds ?? []
        let shows = !kinds.isEmpty && kinds.allSatisfy { $0 == .series }
        if query.states.contains(.played) { items.append(URLQueryItem(name: shows ? "unwatchedLeaves" : "unwatched", value: "0")) }
        if query.states.contains(.unplayed) { items.append(URLQueryItem(name: shows ? "unwatchedLeaves" : "unwatched", value: "1")) }
        if query.states.contains(.resumable) { items.append(URLQueryItem(name: "inProgress", value: "1")) }

        add("actor", query.personIDs)

        if query.is4K == true {
            items.append(URLQueryItem(name: "resolution", value: "4k"))
        } else if let hd = query.isHD {
            items.append(URLQueryItem(name: "resolution", value: hd ? "1080,720" : "576,480,sd"))
        }
        if query.is4K == false { dropped.insert("is4K") }
        add("audioLanguage", query.audioLanguages)
        add("subtitleLanguage", query.subtitleLanguages)

        if let search = query.search, !search.isEmpty { items.append(URLQueryItem(name: "title", value: search)) }

        if query.tags?.isEmpty == false { dropped.insert("tags") }
        if query.hasSubtitles != nil { dropped.insert("hasSubtitles") }
        if query.hasTrailer != nil { dropped.insert("hasTrailer") }
        if query.hasSpecialFeature != nil { dropped.insert("hasSpecialFeature") }
        if query.hasThemeSong != nil { dropped.insert("hasThemeSong") }
        if query.hasThemeVideo != nil { dropped.insert("hasThemeVideo") }
        if query.is3D != nil { dropped.insert("is3D") }
        if !query.videoTypes.isEmpty { dropped.insert("videoTypes") }
        if !query.seriesStatus.isEmpty { dropped.insert("seriesStatus") }
        if query.collapseCollections == true { dropped.insert("collapseCollections") }
        return items
    }

    /// A bound is a day; Plex compares `originallyAvailableAt` by day.
    private static func day(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    // MARK: Other requests

    /// Plex's own search, one hub per kind. `limit` is per hub.
    static func searchRequest(term: String, limit: Int, sectionKey: String?) -> PlexRequest {
        var query = [
            URLQueryItem(name: "query", value: term),
            URLQueryItem(name: "limit", value: String(max(limit, 1))),
            URLQueryItem(name: "includeGuids", value: "1"),
        ]
        if let sectionKey { query.append(URLQueryItem(name: "sectionId", value: sectionKey)) }
        return PlexRequest("/hubs/search", query: query)
    }

    /// Everything the detail page, the player and the version and track pickers read off an item.
    /// Plex leaves markers, chapters, streams, the next episode and extras out unless asked.
    static func detailRequest(id: String) -> PlexRequest {
        PlexRequest("/library/metadata/\(id)", query: [
            URLQueryItem(name: "includeMarkers", value: "1"),
            URLQueryItem(name: "includeChapters", value: "1"),
            URLQueryItem(name: "includeStreams", value: "1"),
            URLQueryItem(name: "includeOnDeck", value: "1"),
            URLQueryItem(name: "includeExtras", value: "1"),
        ])
    }

    static func pageItems(start: Int, limit: Int) -> [URLQueryItem] {
        [URLQueryItem(name: "X-Plex-Container-Start", value: String(max(start, 0))),
         URLQueryItem(name: "X-Plex-Container-Size", value: String(max(limit, 0)))]
    }

    private static let loggedLock = NSLock()
    nonisolated(unsafe) private static var loggedShapes = Set<String>()

    /// One `[Plex]` line per set of dropped fields, so a grid that pages fifty times says it once.
    static func noteDropped(_ dropped: [String]) {
        guard !dropped.isEmpty else { return }
        let shape = dropped.joined(separator: ", ")
        let isNew = loggedLock.withLock { loggedShapes.insert(shape).inserted }
        if isNew { LogTap.shared.note("[Plex] library query leaves out what Plex cannot filter: \(shape)") }
    }
}

private nonisolated extension PlexQueryScope {
    var name: String {
        switch self {
        case .library: "a library"
        case .show: "a show"
        case .season: "a season"
        case .collection: "a collection"
        case .children: "an item"
        }
    }
}

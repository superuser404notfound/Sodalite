import Foundation

/// One rule of a catalog query: `{field, op, value}`.
nonisolated struct SiloRule: Encodable, Sendable, Equatable {
    enum Value: Encodable, Sendable, Equatable {
        case text(String)
        case number(Int)
        case flag(Bool)

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .text(let value): try container.encode(value)
            case .number(let value): try container.encode(value)
            case .flag(let value): try container.encode(value)
            }
        }
    }

    let field: String
    let op: String
    let value: Value
}

/// A rule group. Groups combine with `all` (Silo's default), so each one narrows.
nonisolated struct SiloRuleGroup: Encodable, Sendable, Equatable {
    let match: String
    let rules: [SiloRule]
}

/// The `CatalogQuery` body of `POST catalog/query`. Nil fields stay out of the JSON.
nonisolated struct SiloCatalogQueryBody: Encodable, Sendable, Equatable {
    var source: String?
    var libraryId: String?
    var personId: String?
    var q: String?
    var type: String?
    var sort: String?
    var order: String?
    var limit: Int?
    var cursor: String?
    var groups: [SiloRuleGroup]?
}

/// A `MediaQuery` as Silo takes it.
nonisolated struct SiloEncodedQuery: Sendable, Equatable {
    var body: SiloCatalogQueryBody
    /// `medium` for rows, `large` for the detail level.
    var imageSize: String
    /// The fields Silo cannot express, left out of the request. Sorted, for the log line.
    var dropped: [String]
    /// The query asks only for kinds Silo does not have (box sets, music), so the answer is empty
    /// without asking. Dropping the kinds instead would list the whole library.
    var unanswerable: Bool
    /// The caller asked for no titles at all, only the count (a limit of 0, which Silo refuses).
    var countOnly: Bool
}

/// A box set as the app names it. Silo answers a box set only inside its library
/// (`catalog/box-sets/{id}` requires `library_id`), and a Domain item has nowhere else to keep the
/// library, so the item id carries both. Never sent to Silo as is.
nonisolated struct SiloBoxSetID: Hashable, Sendable {
    private static let prefix = "silo-box-set:"

    let id: String
    let libraryID: String

    init(id: String, libraryID: String) {
        self.id = id
        self.libraryID = libraryID
    }

    /// nil for any other id, a content id or a library id.
    init?(_ encoded: String) {
        guard encoded.hasPrefix(Self.prefix) else { return nil }
        let rest = encoded.dropFirst(Self.prefix.count)
        guard let colon = rest.firstIndex(of: ":") else { return nil }
        let library = String(rest[..<colon])
        let id = String(rest[rest.index(after: colon)...])
        guard !library.isEmpty, !id.isEmpty else { return nil }
        self.init(id: id, libraryID: library)
    }

    var encoded: String { Self.prefix + libraryID + ":" + id }
}

/// Turns the Domain's queries into Silo's catalog requests. The only place that knows Silo's rule
/// vocabulary and sort fields (`internal/catalog/query_definition.go` in Silo, read for behaviour).
nonisolated enum SiloQueryEncoding {
    /// Silo's page ceiling on `POST catalog/query`.
    static let maxPageSize = 100
    static let maxSimilar = 50
    static let maxPeople = 100

    /// `videoWithEpisodes`: the server offers the `video_with_episodes` search scope
    /// (`catalog/search/capabilities`). Only a search over titles and episodes asks.
    static func encode(_ query: MediaQuery, videoWithEpisodes: Bool = false) -> SiloEncodedQuery {
        var body = SiloCatalogQueryBody()
        var dropped = Set<String>()
        var groups: [SiloRuleGroup] = []
        var unanswerable = false
        var countOnly = false

        body.libraryId = query.parent
        if let search = query.search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            body.q = search
        }

        if let kinds = query.kinds, !kinds.isEmpty {
            switch scope(for: kinds, searching: body.q != nil, videoWithEpisodes: videoWithEpisodes) {
            case .type(let type): body.type = type
            case .titlesWithoutEpisodes:
                body.type = "video"
                dropped.insert("episodes")
            case .unscoped: break
            case .nothing: unanswerable = true
            }
            if kinds.contains(where: { scopeWord($0) == nil }) && !unanswerable { dropped.insert("kinds") }
        }

        // A search keeps Silo's own ranking. Jellyfin ranks by match whatever sort it is sent, Silo
        // takes the sort literally and lists every loose match by title (Sodalite#298).
        if body.q == nil, let first = query.sort.first {
            if let field = sortField(first) {
                body.sort = field
                if let direction = query.direction { body.order = direction == .ascending ? "asc" : "desc" }
            } else {
                dropped.insert("sort")
            }
            if query.sort.count > 1 { dropped.insert("sort tie-break") }
        }

        switch query.page {
        case .cursor(let cursor, let limit):
            body.cursor = cursor
            body.limit = limit.map { clampLimit($0, &countOnly) }
        case .offset(let start, let limit):
            if let start, start > 0 {
                assertionFailure("Silo pages by cursor; an offset of \(start) is a programming error")
            }
            body.limit = limit.map { clampLimit($0, &countOnly) }
        }

        if let people = query.personIDs, let person = people.first {
            body.source = "person"
            body.personId = person
            if people.count > 1 { dropped.insert("personIDs beyond the first") }
        }

        // Names and the menu's ids are the same values on Silo, and each list narrows on its own.
        groups += anyOf("genre", query.genres)
        groups += anyOf("genre", query.genreIDs)
        groups += anyOf("studio", query.studioNames)
        groups += anyOf("studio", query.studioIDs)
        groups += anyOf("content_rating", query.officialRatings)
        groups += anyOf("audio_language", query.audioLanguages)
        groups += anyOf("subtitle_language", query.subtitleLanguages)
        if let years = query.years, !years.isEmpty {
            groups.append(SiloRuleGroup(match: "any", rules: years.map { SiloRule(field: "year", op: "is", value: .number($0)) }))
        }

        var state: [SiloRule] = []
        if query.favoriteOnly == true || query.states.contains(.favorite) {
            state.append(SiloRule(field: "favorited", op: "is", value: .flag(true)))
        }
        if query.states.contains(.played) { state.append(SiloRule(field: "watched", op: "is", value: .flag(true))) }
        if query.states.contains(.unplayed) { state.append(SiloRule(field: "watched", op: "is", value: .flag(false))) }
        if query.states.contains(.resumable) { state.append(SiloRule(field: "in_progress", op: "is", value: .flag(true))) }
        if let before = query.premieredBefore {
            state.append(SiloRule(field: "release_date", op: "lt", value: .text(day(before))))
        }
        if let after = query.premieredAfter {
            state.append(SiloRule(field: "release_date", op: "gt", value: .text(day(after))))
        }
        if !state.isEmpty { groups.append(SiloRuleGroup(match: "all", rules: state)) }
        groups += resolutionGroups(isHD: query.isHD, is4K: query.is4K, dropped: &dropped)

        if !groups.isEmpty { body.groups = groups }

        // What has no Silo rule field. `isMissing` and `collapseCollections` need none: Silo lists
        // no file-less entries and never groups a library browse into box sets.
        if query.ids?.isEmpty == false { dropped.insert("ids") }
        if query.externalID != nil { dropped.insert("externalID") }
        if query.tags?.isEmpty == false { dropped.insert("tags") }
        if query.hasSubtitles != nil { dropped.insert("hasSubtitles") }
        if query.hasTrailer != nil { dropped.insert("hasTrailer") }
        if query.hasSpecialFeature != nil { dropped.insert("hasSpecialFeature") }
        if query.hasThemeSong != nil { dropped.insert("hasThemeSong") }
        if query.hasThemeVideo != nil { dropped.insert("hasThemeVideo") }
        if query.is3D != nil { dropped.insert("is3D") }
        if !query.videoTypes.isEmpty { dropped.insert("videoTypes") }
        if !query.seriesStatus.isEmpty { dropped.insert("seriesStatus") }
        if query.nameBefore != nil || query.nameFromOrAfter != nil { dropped.insert("name bounds") }
        if !query.recursive { dropped.insert("recursive") }

        return SiloEncodedQuery(
            body: body,
            imageSize: query.fields.level == .detail ? "large" : "medium",
            dropped: dropped.sorted(),
            unanswerable: unanswerable,
            countOnly: countOnly
        )
    }

    enum Scope: Equatable {
        case type(String)
        /// The titles of a search that also asked for episodes, on a server without the scope.
        case titlesWithoutEpisodes
        /// Episodes next to movies or shows outside a search: Silo has no scope for the mix, so
        /// the browse stays unscoped and the service keeps only the asked kinds.
        case unscoped
        /// Only kinds Silo does not have.
        case nothing
    }

    /// One `type` per browse. Movies and shows together are `video`; a kind Silo has no word for
    /// is left out.
    static func scope(for kinds: [MediaKind], searching: Bool = false, videoWithEpisodes: Bool = false) -> Scope {
        let words = Set(kinds.compactMap(scopeWord))
        if words.isEmpty { return .nothing }
        if words == ["movie", "series"] { return .type("video") }
        if words.count == 1, let word = words.first { return .type(word) }
        // Episodes with movies or shows. `video_with_episodes` is a search scope only.
        guard searching else { return .unscoped }
        return videoWithEpisodes ? .type("video_with_episodes") : .titlesWithoutEpisodes
    }

    /// Whether `encode` needs to know the search scope the server offers.
    static func needsSearchCapabilities(_ query: MediaQuery) -> Bool {
        guard let search = query.search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty,
              let kinds = query.kinds else { return false }
        let words = Set(kinds.compactMap(scopeWord))
        return words.contains("episode") && words.count > 1
    }

    private static func scopeWord(_ kind: MediaKind) -> String? {
        switch kind {
        case .movie: "movie"
        case .series: "series"
        case .episode: "episode"
        default: nil
        }
    }

    static func sortField(_ key: ItemSortKey) -> String? {
        switch key {
        case .title, .seriesTitle: "title"
        case .random: "random"
        case .premiereDate: "release_date"
        case .productionYear: "year"
        case .dateAdded: "added_at"
        case .datePlayed: "date_viewed"
        case .communityRating: "rating_imdb"
        case .runtime: "runtime"
        case .playCount: "plays"
        case .lastContentAdded: "latest_episode_added"
        case .parentIndex, .index: nil
        }
    }

    private static func clampLimit(_ limit: Int, _ countOnly: inout Bool) -> Int {
        if limit <= 0 { countOnly = true }
        return min(max(limit, 1), maxPageSize)
    }

    private static func anyOf(_ field: String, _ values: [String]?) -> [SiloRuleGroup] {
        guard let values, !values.isEmpty else { return [] }
        return [SiloRuleGroup(match: "any", rules: values.map { SiloRule(field: field, op: "is", value: .text($0)) })]
    }

    /// HD and 4K combine with OR, as on Jellyfin; SD is anything below 720p.
    private static func resolutionGroups(isHD: Bool?, is4K: Bool?, dropped: inout Set<String>) -> [SiloRuleGroup] {
        var wanted: [String] = []
        if is4K == true { wanted.append("2160p") }
        if isHD == true { wanted += ["1080p", "720p"] }
        if !wanted.isEmpty {
            if isHD == false { dropped.insert("isHD") }
            return [SiloRuleGroup(match: "any", rules: wanted.map { SiloRule(field: "resolution", op: "is", value: .text($0)) })]
        }
        if isHD == false {
            return [SiloRuleGroup(match: "all", rules: ["2160p", "1080p", "720p"].map {
                SiloRule(field: "resolution", op: "is_not", value: .text($0))
            })]
        }
        if is4K == false {
            return [SiloRuleGroup(match: "all", rules: [SiloRule(field: "resolution", op: "is_not", value: .text("2160p"))])]
        }
        return []
    }

    private static func day(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day())
    }

    // MARK: Requests

    private static func imageSize(_ size: String) -> URLQueryItem {
        URLQueryItem(name: "image_size", value: size)
    }

    /// A row draws posters as cards and the focused title's backdrop behind the whole screen, so
    /// the backdrop slot gets the screen's width while the rest stays `medium`.
    static func imageQuery(_ size: String) -> [URLQueryItem] {
        guard size == "medium" else { return [imageSize(size)] }
        return [imageSize(size), URLQueryItem(name: "backdrop_width", value: String(ImageWidth.fullBleed))]
    }

    static func librariesRequest() -> SiloRequest {
        SiloRequest("user/libraries", scope: .profile)
    }

    static func catalogQueryRequest(_ encoded: SiloEncodedQuery) -> SiloRequest {
        SiloRequest(.post, "catalog/query", query: imageQuery(encoded.imageSize), body: encoded.body, scope: .profile)
    }

    static func itemRequest(id: String) -> SiloRequest {
        SiloRequest("catalog/items/\(id)", query: [imageSize("large")], scope: .profile)
    }

    static func seasonsRequest(seriesID: String) -> SiloRequest {
        SiloRequest("catalog/series/\(seriesID)/seasons", query: [imageSize("medium")], scope: .profile)
    }

    static func episodesRequest(seasonID: String) -> SiloRequest {
        SiloRequest("catalog/items/\(seasonID)/episodes", query: [imageSize("medium")], scope: .profile)
    }

    static func similarRequest(itemID: String, limit: Int) -> SiloRequest {
        SiloRequest("recommendations/similar/\(itemID)", query: [
            URLQueryItem(name: "limit", value: String(min(max(limit, 1), maxSimilar))),
        ] + imageQuery("medium"), scope: .profile)
    }

    static func boxSetOfItemRequest(itemID: String) -> SiloRequest {
        SiloRequest("catalog/items/\(itemID)/box-set", query: imageQuery("medium"), scope: .profile)
    }

    static func boxSetRequest(_ boxSet: SiloBoxSetID) -> SiloRequest {
        SiloRequest("catalog/box-sets/\(boxSet.id)",
                    query: [URLQueryItem(name: "library_id", value: boxSet.libraryID)] + imageQuery("medium"),
                    scope: .profile)
    }

    static func searchCapabilitiesRequest() -> SiloRequest {
        SiloRequest("catalog/search/capabilities", scope: .profile)
    }

    static func peopleRequest(name: String, limit: Int) -> SiloRequest {
        SiloRequest("catalog/people", query: [
            URLQueryItem(name: "q", value: name),
            URLQueryItem(name: "limit", value: String(min(max(limit, 1), maxPeople))),
        ], scope: .profile)
    }

    /// The facets of one grid: only its library and kinds count, like on every other server.
    static func filtersRequest(_ query: MediaQuery) -> SiloRequest {
        var items: [URLQueryItem] = []
        if let parent = query.parent { items.append(URLQueryItem(name: "library_id", value: parent)) }
        if let kinds = query.kinds, case .type(let type) = scope(for: kinds) {
            items.append(URLQueryItem(name: "type", value: type))
        }
        return SiloRequest("catalog/filters", query: items, scope: .profile)
    }

    // MARK: Log

    private static let loggedLock = NSLock()
    nonisolated(unsafe) private static var loggedShapes = Set<String>()

    /// One `[Silo]` line per set of dropped fields, so a grid that pages fifty times says it once.
    static func noteDropped(_ dropped: [String]) {
        guard !dropped.isEmpty else { return }
        let shape = dropped.joined(separator: ", ")
        let isNew = loggedLock.withLock { loggedShapes.insert(shape).inserted }
        if isNew { LogTap.shared.note("[Silo] catalog query leaves out what Silo cannot filter: \(shape)") }
    }
}

import Foundation

/// The editor's fields in Plex's names, and the routes that write them. Every route names the
/// item (`/library/metadata/{id}`). The section form `PUT /library/sections/{s}/all?type=` is never
/// built: without its `id` it edits every item of that type in the library.
nonisolated enum PlexMetadataMapping {
    static let movieAgent = "tv.plex.agents.movie"
    static let showAgent = "tv.plex.agents.series"

    /// What the editor offers per kind. Studios stay out because Plex keeps one studio and the editor
    /// edits a list; the provider ids because Plex has no write for them. A show's year follows its
    /// first air date and an episode's comes from its own date, so neither offers a year.
    static func fields(for kind: MediaKind) -> [MetadataField] {
        switch kind {
        case .movie:
            [.title, .originalTitle, .sortTitle, .year, .releaseDate, .overview, .tagline, .genres, .contentRating]
        case .series:
            [.title, .originalTitle, .sortTitle, .releaseDate, .overview, .tagline, .genres, .contentRating]
        case .episode:
            [.title, .sortTitle, .releaseDate, .overview, .contentRating]
        default:
            []
        }
    }

    static func draft(from item: PlexMetadataDTO) -> MetadataDraft {
        var draft = MetadataDraft()
        draft.title = item.title ?? ""
        draft.originalTitle = item.originalTitle ?? ""
        draft.sortTitle = item.titleSort ?? ""
        draft.year = item.year.flatMap { $0 > 0 ? $0 : nil }
        draft.releaseDate = item.originallyAvailableAt.flatMap(MetadataDay.init(iso:))
        draft.overview = item.summary ?? ""
        draft.tagline = item.tagline ?? ""
        draft.genres = item.genres.compactMap(\.tag)
        draft.contentRating = item.contentRating ?? ""
        return draft
    }

    /// Plex's rating keys are numbers. Anything else could reach another route once it lands in a
    /// path, so it is refused before a request is built.
    static func isRatingKey(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// The query of the one write: each changed field as `<name>.value=` plus `<name>.locked=1`, in
    /// editor order. Empty when nothing changed.
    static func editQuery(_ edited: MetadataDraft, over original: MetadataDraft) -> [URLQueryItem] {
        let new = edited.normalized
        let changed = edited.changedFields(from: original)
        var query: [URLQueryItem] = []
        func set(_ name: String, _ value: String) {
            query.append(URLQueryItem(name: "\(name).value", value: value))
            query.append(URLQueryItem(name: "\(name).locked", value: "1"))
        }
        for field in MetadataField.allCases where changed.contains(field) {
            switch field {
            case .title: set("title", new.title)
            case .originalTitle: set("originalTitle", new.originalTitle)
            case .sortTitle: set("titleSort", new.sortTitle)
            case .year:
                // `year.value=` answers 500 and keeps the year (measured), so a cleared year is no write.
                guard let year = new.year else { continue }
                set("year", String(year))
            case .releaseDate: set("originallyAvailableAt", new.releaseDate?.isoString ?? "")
            case .overview: set("summary", new.overview)
            case .tagline: set("tagline", new.tagline)
            case .contentRating: set("contentRating", new.contentRating)
            case .genres: query += genreWrite(from: original.normalized.genres, to: new.genres)
            case .studios, .tmdbID, .imdbID, .tvdbID: continue
            }
        }
        return query
    }

    /// `genre[i].tag.tag=` replaces the whole list, locked or not, on a movie and on a show
    /// (measured on movie 1 and show 3; an earlier note that it adds was wrong). So every name of the
    /// new list goes out, and the removed ones as `genre[].tag.tag-=a,b`, which also empties the list
    /// when nothing is left. Names compare without case, as the draft keeps them. A removed name with
    /// a comma goes under a key of its own, which the server takes next to the list in one request
    /// (measured with "Zz A, B").
    static func genreWrite(from old: [String], to new: [String]) -> [URLQueryItem] {
        let oldKeys = old.map { $0.lowercased() }
        let newKeys = Set(new.map { $0.lowercased() })
        guard oldKeys != new.map({ $0.lowercased() }) else { return [] }
        let removed = old.filter { !newKeys.contains($0.lowercased()) }
        var query = new.enumerated().map { URLQueryItem(name: "genre[\($0.offset)].tag.tag", value: $0.element) }
        let plain = removed.filter { !$0.contains(",") }
        if !plain.isEmpty {
            query.append(URLQueryItem(name: "genre[].tag.tag-", value: plain.joined(separator: ",")))
        }
        for name in removed where name.contains(",") {
            query.append(URLQueryItem(name: "genre[].tag.tag-", value: name))
        }
        query.append(URLQueryItem(name: "genre.locked", value: "1"))
        return query
    }

    static func editRequest(id: String, query: [URLQueryItem]) -> PlexRequest {
        PlexRequest(.put, "/library/metadata/\(id)", query: query)
    }

    /// `manual=1`, or the server answers nothing for an unmatched item and only the current match for
    /// a matched one. PUT on this route answers 404 (measured).
    static func matchesRequest(id: String, kind: MediaKind, title: String, year: Int?) -> PlexRequest {
        var query = [URLQueryItem(name: "manual", value: "1"), URLQueryItem(name: "title", value: title)]
        if let year { query.append(URLQueryItem(name: "year", value: String(year))) }
        query.append(URLQueryItem(name: "agent", value: kind == .series ? showAgent : movieAgent))
        return PlexRequest("/library/metadata/\(id)/matches", query: query)
    }

    static func applyRequest(id: String, guid: String, name: String, year: Int?) -> PlexRequest {
        var query = [URLQueryItem(name: "guid", value: guid), URLQueryItem(name: "name", value: name)]
        if let year { query.append(URLQueryItem(name: "year", value: String(year))) }
        return PlexRequest(.put, "/library/metadata/\(id)/match", query: query)
    }

    /// `force=1` takes every unlocked field from the agent again. Both keep the locks.
    static func refreshRequest(id: String, mode: MetadataRefreshMode) -> PlexRequest {
        PlexRequest(.put, "/library/metadata/\(id)/refresh",
                    query: mode == .replaceAll ? [URLQueryItem(name: "force", value: "1")] : [])
    }

    /// The guid is what apply sends, so it is the match's id and its one provider key.
    static func matches(from results: [PlexMatchDTO]) -> [MetadataMatch] {
        results.compactMap { result in
            guard let guid = result.guid, !guid.isEmpty, let name = result.name, !name.isEmpty else { return nil }
            return MetadataMatch(
                id: guid,
                name: name,
                year: result.year.flatMap { $0 > 0 ? $0 : nil },
                overview: result.summary.flatMap { $0.isEmpty ? nil : $0 },
                // An absolute `images.plex.tv` link that needs no token.
                imageURL: result.thumb.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil },
                source: nil,
                providerIDs: ["plex": guid]
            )
        }
    }
}

/// `MediaContainer` of the matches route.
nonisolated struct PlexMatchesDTO: Decodable, Sendable {
    let results: [PlexMatchDTO]

    enum CodingKeys: String, CodingKey { case results = "SearchResult" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        results = c.plexList(PlexMatchDTO.self, forKey: .results)
    }
}

/// One `SearchResult`: no score and no matched flag, only the agent's guid and what it knows.
nonisolated struct PlexMatchDTO: Decodable, Sendable {
    let guid: String?
    let name: String?
    let year: Int?
    let summary: String?
    let thumb: String?

    enum CodingKeys: String, CodingKey { case guid, name, year, summary, thumb }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guid = c.lenientString(forKey: .guid)
        name = c.lenientString(forKey: .name)
        year = c.lenientInt(forKey: .year)
        summary = c.lenientString(forKey: .summary)
        thumb = c.lenientString(forKey: .thumb)
    }
}

import Foundation

/// Reads the editor's fields out of a Jellyfin or Emby item and writes an edit back into it. The
/// item stays a `JSONValue` the whole way, because `POST /Items/{id}` clears every field the body
/// leaves out: only a round trip of the full answer keeps what Sodalite does not model.
nonisolated enum JellyfinMetadataMapping {
    typealias Object = [String: JSONValue]

    /// The provider keys the editor shows, as Jellyfin and Emby spell them.
    static let tmdbKey = "Tmdb"
    static let imdbKey = "Imdb"
    static let tvdbKey = "Tvdb"

    static func draft(from item: Object) -> MetadataDraft {
        var draft = MetadataDraft()
        draft.title = item.string("Name") ?? ""
        draft.originalTitle = item.string("OriginalTitle") ?? ""
        draft.sortTitle = item.string("ForcedSortName") ?? ""
        draft.year = item.int("ProductionYear")
        draft.releaseDate = item.string("PremiereDate").flatMap(MetadataDay.init(iso:))
        draft.overview = item.string("Overview") ?? ""
        draft.tagline = item.strings("Taglines").first ?? ""
        draft.genres = item.strings("Genres")
        draft.studios = item.objects("Studios").compactMap { $0.string("Name") }
        draft.contentRating = item.string("OfficialRating") ?? ""
        let ids = item["ProviderIds"]?.objectValue ?? [:]
        draft.tmdbID = providerID(ids, tmdbKey) ?? ""
        draft.imdbID = providerID(ids, imdbKey) ?? ""
        draft.tvdbID = providerID(ids, tvdbKey) ?? ""
        return draft
    }

    static func fields(for kind: MediaKind) -> [MetadataField] {
        switch kind {
        case .movie, .series:
            MetadataField.allCases
        case .episode:
            [.title, .sortTitle, .releaseDate, .overview, .contentRating, .tmdbID, .imdbID, .tvdbID]
        case .season:
            [.title, .sortTitle, .releaseDate, .overview]
        case .boxSet:
            [.title, .sortTitle, .overview, .genres, .tmdbID]
        default:
            [.title, .sortTitle, .overview]
        }
    }

    /// `item` with the fields that differ between `original` and `edited` replaced, and those
    /// fields locked so the next refresh keeps them. Everything else is passed through as read.
    static func applying(_ edited: MetadataDraft, over original: MetadataDraft, to item: Object) -> Object {
        let new = edited.normalized
        let changed = edited.changedFields(from: original)
        var item = item
        var providerIDs = item["ProviderIds"]?.objectValue ?? [:]
        var providerIDsChanged = false
        for field in changed {
            switch field {
            case .title: item["Name"] = .string(new.title)
            case .originalTitle: item["OriginalTitle"] = optionalString(new.originalTitle)
            case .sortTitle: item["ForcedSortName"] = optionalString(new.sortTitle)
            case .year: item["ProductionYear"] = new.year.map { .number(Double($0)) } ?? .null
            case .releaseDate:
                item["PremiereDate"] = new.releaseDate.map { .string("\($0.isoString)T00:00:00.0000000Z") } ?? .null
            case .overview: item["Overview"] = optionalString(new.overview)
            case .tagline: item["Taglines"] = .array(new.tagline.isEmpty ? [] : [.string(new.tagline)])
            case .genres: item["Genres"] = .array(new.genres.map(JSONValue.string))
            case .studios: item["Studios"] = .array(studios(new.studios, keeping: item.objects("Studios")))
            case .contentRating: item["OfficialRating"] = optionalString(new.contentRating)
            case .tmdbID: setProviderID(&providerIDs, tmdbKey, new.tmdbID); providerIDsChanged = true
            case .imdbID: setProviderID(&providerIDs, imdbKey, new.imdbID); providerIDsChanged = true
            case .tvdbID: setProviderID(&providerIDs, tvdbKey, new.tvdbID); providerIDsChanged = true
            }
        }
        if providerIDsChanged { item["ProviderIds"] = .object(providerIDs) }
        let locks = lockNames(for: changed)
        if !locks.isEmpty {
            var current = item.strings("LockedFields")
            for lock in locks where !current.contains(lock) { current.append(lock) }
            item["LockedFields"] = .array(current.map(JSONValue.string))
        }
        return item
    }

    /// Jellyfin's `MetadataField` names that keep an edited field through a refresh. Both servers
    /// know these; the year, the date and the ids have no lock of their own.
    static func lockNames(for fields: Set<MetadataField>) -> [String] {
        var names: [String] = []
        func add(_ name: String) { if !names.contains(name) { names.append(name) } }
        for field in MetadataField.allCases where fields.contains(field) {
            switch field {
            case .title, .originalTitle, .sortTitle: add("Name")
            case .overview, .tagline: add("Overview")
            case .genres: add("Genres")
            case .studios: add("Studios")
            case .contentRating: add("OfficialRating")
            case .year, .releaseDate, .tmdbID, .imdbID, .tvdbID: break
            }
        }
        return names
    }

    /// The `SearchInfo` body of a remote search.
    static func searchPayload(itemID: String, name: String, year: Int?) -> JSONValue {
        var info: Object = ["Name": .string(name), "ProviderIds": .object([:])]
        if let year { info["Year"] = .number(Double(year)) }
        return .object([
            "SearchInfo": .object(info),
            "ItemId": .string(itemID),
            // The web client searches the disabled providers too; a library that left TMDB off
            // would otherwise get no results at all.
            "IncludeDisabledProviders": .bool(true),
        ])
    }

    /// The route segment of a remote search, nil for a kind Identify does not cover.
    static func searchType(for kind: MediaKind) -> String? {
        switch kind {
        case .movie: "Movie"
        case .series: "Series"
        default: nil
        }
    }

    static func matches(from results: [JSONValue]) -> [MetadataMatch] {
        results.enumerated().compactMap { index, value in
            guard let result = value.objectValue, let name = result.string("Name"), !name.isEmpty else { return nil }
            let ids = (result["ProviderIds"]?.objectValue ?? [:]).compactMapValues(\.stringValue).filter { !$0.value.isEmpty }
            guard !ids.isEmpty else { return nil }
            let source = result.string("SearchProviderName")
            return MetadataMatch(
                // The row's position keeps two identical answers from different providers apart.
                id: "\(index)|\(source ?? "")|\(ids.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ","))",
                name: name,
                year: result.int("ProductionYear") ?? result.string("PremiereDate").flatMap(MetadataDay.init(iso:))?.year,
                overview: result.string("Overview").flatMap { $0.isEmpty ? nil : $0 },
                imageURL: result.string("ImageUrl").flatMap(URL.init(string:)).flatMap { $0.scheme == "https" || $0.scheme == "http" ? $0 : nil },
                source: source,
                providerIDs: ids
            )
        }
    }

    /// The body Apply takes: a `RemoteSearchResult`. The server reads the provider ids from it.
    static func applyPayload(_ match: MetadataMatch) -> JSONValue {
        var result: Object = [
            "Name": .string(match.name),
            "ProviderIds": .object(match.providerIDs.mapValues(JSONValue.string)),
        ]
        if let year = match.year { result["ProductionYear"] = .number(Double(year)) }
        if let source = match.source { result["SearchProviderName"] = .string(source) }
        return .object(result)
    }

    // MARK: -

    private static func optionalString(_ value: String) -> JSONValue {
        value.isEmpty ? .null : .string(value)
    }

    /// A studio that keeps its name keeps its id; a new one goes out by name, which is how the
    /// server's own editor sends it.
    private static func studios(_ names: [String], keeping existing: [Object]) -> [JSONValue] {
        names.map { name in
            if let kept = existing.first(where: { $0.string("Name")?.caseInsensitiveCompare(name) == .orderedSame }) {
                var studio = kept
                studio["Name"] = .string(name)
                return .object(studio)
            }
            return .object(["Name": .string(name)])
        }
    }

    /// Provider keys arrive in whatever case the plugin wrote them (`Tmdb`, `tmdb`).
    private static func providerID(_ ids: Object, _ key: String) -> String? {
        ids.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value.stringValue
    }

    private static func setProviderID(_ ids: inout Object, _ key: String, _ value: String) {
        let existing = ids.keys.filter { $0.caseInsensitiveCompare(key) == .orderedSame }
        for old in existing { ids[old] = nil }
        if !value.isEmpty { ids[existing.first ?? key] = .string(value) }
    }
}

extension JSONValue {
    nonisolated var objectValue: [String: JSONValue]? {
        if case .object(let object) = self { return object }
        return nil
    }

    nonisolated var stringValue: String? {
        if case .string(let string) = self { return string }
        return nil
    }
}

nonisolated private extension Dictionary where Key == String, Value == JSONValue {
    func string(_ key: String) -> String? { self[key]?.stringValue }

    func int(_ key: String) -> Int? {
        if case .number(let number) = self[key], number.rounded() == number, abs(number) < 1e9 { return Int(number) }
        return nil
    }

    func strings(_ key: String) -> [String] {
        guard case .array(let values) = self[key] else { return [] }
        return values.compactMap(\.stringValue)
    }

    func objects(_ key: String) -> [[String: JSONValue]] {
        guard case .array(let values) = self[key] else { return [] }
        return values.compactMap(\.objectValue)
    }
}

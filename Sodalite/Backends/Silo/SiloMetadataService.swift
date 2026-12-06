import Foundation

/// The metadata editor on Silo: `PATCH admin/items/{id}/metadata` for the fields, `match/search`
/// and `match/apply` for Identify, `refresh-metadata` for a fresh fetch. All four take the
/// `metadata_curation` permission (`admin-catalog-api.md`, "Item metadata edits and refresh").
@MainActor
final class SiloMetadataService: MetadataBackend {
    private let client: SiloClient

    init(client: SiloClient) {
        self.client = client
    }

    func editableMetadata(userID: String, itemID: String) async throws -> EditableMetadata {
        let item = try await client.send(SiloQueryEncoding.itemRequest(id: itemID), as: SiloCatalogItemDTO.self)
        let kind = MediaKind(silo: item.type)
        return EditableMetadata(
            itemID: itemID,
            kind: kind,
            draft: SiloMetadataMapping.draft(from: item),
            fields: SiloMetadataMapping.fields(for: kind)
        )
    }

    /// Only the changed fields go out, since Silo keeps every member a PATCH leaves out. The lock
    /// list goes out whole, so it is read fresh right before the write.
    func saveMetadata(userID: String, itemID: String, from original: MetadataDraft, to edited: MetadataDraft) async throws {
        let item = try await client.send(SiloQueryEncoding.itemRequest(id: itemID), as: SiloCatalogItemDTO.self)
        let body = SiloMetadataMapping.patch(edited, over: original, kind: MediaKind(silo: item.type),
                                             currentLocks: item.lockedFields ?? [])
        guard !body.isEmpty else { return }
        try await client.send(SiloMetadataRequests.update(id: itemID, body: body))
    }

    var offersImageReplacement: Bool { false }
    var canClearYear: Bool { false }

    func canEdit(_ kind: MediaKind) -> Bool {
        !SiloMetadataMapping.fields(for: kind).isEmpty
    }

    func canIdentify(_ kind: MediaKind) -> Bool {
        kind == .movie || kind == .series
    }

    func identifyCandidates(itemID: String, kind: MediaKind, name: String, year: Int?) async throws -> [MetadataMatch] {
        let answer = try await client.send(SiloMetadataRequests.search(id: itemID, title: name, year: year),
                                           as: SiloMatchCandidatesDTO.self)
        return SiloMetadataMapping.matches(from: answer.candidates.values)
    }

    func applyMatch(_ match: MetadataMatch, itemID: String, replacesImages: Bool) async throws -> String {
        let applied = try await client.send(SiloMetadataRequests.apply(id: itemID, providerIDs: match.providerIDs),
                                            as: SiloMatchAppliedDTO.self)
        // A `local-` item, or one whose match changed, moves to the id its new identity derives.
        return applied.contentId.isEmpty ? itemID : applied.contentId
    }

    func refreshMetadata(itemID: String, mode: MetadataRefreshMode) async throws {
        try await client.send(SiloMetadataRequests.refresh(id: itemID, mode: mode))
    }
}

/// The routes, built here so `SiloQueryEncodingTests` can check each against Silo's contract.
nonisolated enum SiloMetadataRequests {
    static func update(id: String, body: [String: JSONValue]) -> SiloRequest {
        SiloRequest(.patch, "admin/items/\(id)/metadata", body: body, scope: .profile)
    }

    /// 50 candidates: a page of the editor's list. Silo flags `truncated` past that, and a
    /// narrower title is the way on, as in its own web editor.
    static func search(id: String, title: String, year: Int?) -> SiloRequest {
        SiloRequest(.post, "admin/items/\(id)/match/search",
                    body: SiloMatchSearchBody(title: title, year: year, limit: 50), scope: .profile, timeout: 90)
    }

    /// Apply runs the whole metadata pipeline before it answers, which for a large show takes minutes.
    static func apply(id: String, providerIDs: [String: String]) -> SiloRequest {
        SiloRequest(.post, "admin/items/\(id)/match/apply",
                    body: SiloMatchApplyBody(providerIds: providerIDs), scope: .profile, timeout: 300)
    }

    /// `quick` fills from the providers and keeps what they leave out. `complete` rebuilds a movie
    /// or series from them, every unlocked field included, and keeps the locks. `reset` would also
    /// drop the locks, which undoes every edit made here, so it is not offered.
    static func refresh(id: String, mode: MetadataRefreshMode) -> SiloRequest {
        SiloRequest(.post, "admin/items/\(id)/refresh-metadata",
                    body: SiloMetadataRefreshBody(mode: mode == .replaceAll ? "complete" : "quick"), scope: .profile)
    }
}

nonisolated struct SiloMatchSearchBody: Encodable, Sendable {
    let title: String
    /// Left out when nil: Silo then searches without a year.
    let year: Int?
    let limit: Int
}

nonisolated struct SiloMatchApplyBody: Encodable, Sendable {
    let providerIds: [String: String]
}

nonisolated struct SiloMetadataRefreshBody: Encodable, Sendable {
    let mode: String
}

nonisolated struct SiloMatchCandidatesDTO: Decodable, Sendable {
    let candidates: SiloList<SiloMatchCandidateDTO>
}

nonisolated struct SiloMatchCandidateDTO: Decodable, Sendable {
    let title: String?
    let year: Int?
    let overview: String?
    let imageUrl: String?
    let providerIds: [String: String]?
    let sources: [String]?
}

nonisolated struct SiloMatchAppliedDTO: Decodable, Sendable {
    let contentId: String
}

nonisolated enum SiloMetadataMapping {
    /// Silo's lockable `MetadataField` numbers (`internal/metadata/types.go`), the ones an edit here
    /// can touch.
    enum Lock: Int {
        case name = 0
        case overview = 1
        case genres = 2
        case studios = 3
        case contentRating = 9
        case releaseDates = 13
    }

    static func draft(from item: SiloCatalogItemDTO) -> MetadataDraft {
        var draft = MetadataDraft()
        draft.title = item.title ?? ""
        draft.originalTitle = item.originalTitle ?? ""
        draft.sortTitle = item.sortTitle ?? ""
        draft.year = item.year.flatMap { $0 > 0 ? $0 : nil }
        draft.releaseDate = dateValue(of: item).flatMap(MetadataDay.init(iso:))
        draft.overview = item.overview ?? ""
        draft.tagline = item.tagline ?? ""
        draft.genres = item.genres ?? []
        draft.studios = item.studios ?? []
        draft.contentRating = item.contentRating ?? ""
        draft.tmdbID = item.tmdbId ?? ""
        draft.imdbID = item.imdbId ?? ""
        draft.tvdbID = item.tvdbId ?? ""
        return draft
    }

    /// What Silo stores per kind (`admin-catalog-api.md`): a season or an episode keeps the text
    /// fields, its own air date and the ids, and leaves genres, studios and the age rating to its show.
    static func fields(for kind: MediaKind) -> [MetadataField] {
        switch kind {
        case .movie, .series:
            MetadataField.allCases
        case .episode:
            [.title, .originalTitle, .sortTitle, .releaseDate, .overview, .tagline, .tmdbID, .imdbID, .tvdbID]
        case .season:
            [.title, .originalTitle, .releaseDate, .overview, .tagline]
        default:
            []
        }
    }

    /// The PATCH body: each changed field under Silo's name, plus the locks that keep them.
    /// Empty when nothing Silo stores changed.
    static func patch(_ edited: MetadataDraft, over original: MetadataDraft, kind: MediaKind,
                      currentLocks: [Int]) -> [String: JSONValue] {
        let new = edited.normalized
        let allowed = Set(fields(for: kind))
        var body: [String: JSONValue] = [:]
        var locks: [Lock] = []
        for field in MetadataField.allCases where allowed.contains(field) && edited.changedFields(from: original).contains(field) {
            switch field {
            case .title: body["title"] = .string(new.title); locks.append(.name)
            case .originalTitle: body["original_title"] = .string(new.originalTitle); locks.append(.name)
            case .sortTitle: body["sort_title"] = .string(new.sortTitle); locks.append(.name)
            case .year:
                // Silo reads a null year as "keep" and stores a 0, so a cleared year has no write.
                guard let year = new.year else { continue }
                body["year"] = .number(Double(year)); locks.append(.releaseDates)
            case .releaseDate:
                body[dateKey(for: kind)] = new.releaseDate.map { .string($0.isoString) } ?? .null
                locks.append(.releaseDates)
            case .overview: body["overview"] = .string(new.overview); locks.append(.overview)
            case .tagline: body["tagline"] = .string(new.tagline); locks.append(.overview)
            case .genres: body["genres"] = .array(new.genres.map(JSONValue.string)); locks.append(.genres)
            case .studios: body["studios"] = .array(new.studios.map(JSONValue.string)); locks.append(.studios)
            case .contentRating: body["content_rating"] = .string(new.contentRating); locks.append(.contentRating)
            case .tmdbID: body["tmdb_id"] = .string(new.tmdbID)
            case .imdbID: body["imdb_id"] = .string(new.imdbID)
            case .tvdbID: body["tvdb_id"] = .string(new.tvdbID)
            }
        }
        // A season or episode keeps only the name, overview and date locks; Silo drops the rest
        // silently, but there is no reason to send them.
        if kind == .season || kind == .episode {
            locks = locks.filter { $0 == .name || $0 == .overview || $0 == .releaseDates }
        }
        var merged = currentLocks
        for lock in locks where !merged.contains(lock.rawValue) { merged.append(lock.rawValue) }
        if merged != currentLocks {
            body["locked_fields"] = .array(merged.map { .number(Double($0)) })
        }
        return body
    }

    static func matches(from candidates: [SiloMatchCandidateDTO]) -> [MetadataMatch] {
        candidates.enumerated().compactMap { index, candidate in
            guard let title = candidate.title, !title.isEmpty else { return nil }
            let ids = (candidate.providerIds ?? [:]).filter { !$0.value.isEmpty }
            guard !ids.isEmpty else { return nil }
            return MetadataMatch(
                id: "\(index)|\(ids.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ","))",
                name: title,
                year: candidate.year.flatMap { $0 > 0 ? $0 : nil },
                overview: candidate.overview.flatMap { $0.isEmpty ? nil : $0 },
                // "As the metadata plugin returned it; not validated as a URI."
                imageURL: candidate.imageUrl.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" || $0.scheme == "http" ? $0 : nil },
                source: candidate.sources?.first,
                providerIDs: ids
            )
        }
    }

    /// Silo keeps three dates: a movie's release, a show's first air date, a season's or episode's
    /// air date.
    private static func dateKey(for kind: MediaKind) -> String {
        switch kind {
        case .series: "first_air_date"
        case .season, .episode: "air_date"
        default: "release_date"
        }
    }

    private static func dateValue(of item: SiloCatalogItemDTO) -> String? {
        switch MediaKind(silo: item.type) {
        case .series: item.firstAirDate
        case .season, .episode: item.airDate
        default: item.releaseDate
        }
    }
}

import Foundation

/// The fields an admin can correct on an item from the detail page. Every server stores them under
/// its own names; the backend translates. A string left empty means "none".
nonisolated struct MetadataDraft: Equatable, Sendable {
    var title = ""
    var originalTitle = ""
    /// Empty lets the server derive the sort order from the title.
    var sortTitle = ""
    var year: Int?
    var releaseDate: MetadataDay?
    var overview = ""
    var tagline = ""
    var genres: [String] = []
    var studios: [String] = []
    /// The age rating as the server spells it (`PG-13`, `FSK-12`).
    var contentRating = ""
    var tmdbID = ""
    var imdbID = ""
    var tvdbID = ""

    /// The fields whose value differs from `original`, compared the way a server stores them:
    /// surrounding spaces do not count, and neither do empty or repeated list entries.
    func changedFields(from original: MetadataDraft) -> Set<MetadataField> {
        Set(MetadataField.allCases.filter { field in
            Self.normalized(self, field) != Self.normalized(original, field)
        })
    }

    /// The draft as it goes to a server: text trimmed, lists without blanks or doubles.
    var normalized: MetadataDraft {
        var draft = self
        draft.title = title.trimmed
        draft.originalTitle = originalTitle.trimmed
        draft.sortTitle = sortTitle.trimmed
        draft.overview = overview.trimmed
        draft.tagline = tagline.trimmed
        draft.genres = Self.cleanList(genres)
        draft.studios = Self.cleanList(studios)
        draft.contentRating = contentRating.trimmed
        draft.tmdbID = tmdbID.trimmed
        draft.imdbID = imdbID.trimmed
        draft.tvdbID = tvdbID.trimmed
        return draft
    }

    private static func normalized(_ draft: MetadataDraft, _ field: MetadataField) -> String {
        let clean = draft.normalized
        switch field {
        case .title: return clean.title
        case .originalTitle: return clean.originalTitle
        case .sortTitle: return clean.sortTitle
        case .year: return clean.year.map(String.init) ?? ""
        case .releaseDate: return clean.releaseDate?.isoString ?? ""
        case .overview: return clean.overview
        case .tagline: return clean.tagline
        case .genres: return clean.genres.joined(separator: "\u{1F}")
        case .studios: return clean.studios.joined(separator: "\u{1F}")
        case .contentRating: return clean.contentRating
        case .tmdbID: return clean.tmdbID
        case .imdbID: return clean.imdbID
        case .tvdbID: return clean.tvdbID
        }
    }

    /// Order kept, blanks dropped, a name written twice (in any case) kept once.
    static func cleanList(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.map(\.trimmed).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}

/// One editable field, in the order the editor lists them.
nonisolated enum MetadataField: String, CaseIterable, Sendable, Hashable {
    case title, originalTitle, sortTitle, year, releaseDate, overview, tagline
    case genres, studios, contentRating, tmdbID, imdbID, tvdbID
}

/// A calendar day without a time or a zone. Servers store release dates that way, and a `Date`
/// would move the day for a viewer west of UTC.
nonisolated struct MetadataDay: Equatable, Sendable, Hashable {
    let year: Int
    let month: Int
    let day: Int

    /// `YYYY-MM-DD`, also the head of a longer ISO timestamp (`2010-07-16T00:00:00Z`).
    init?(iso string: String) {
        let head = string.trimmed.prefix(10)
        let parts = head.split(separator: "-", omittingEmptySubsequences: false)
        guard head.count == 10, parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...9999).contains(year), (1...12).contains(month),
              (1...Self.days(inMonth: month, year: year)).contains(day) else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    var isoString: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func days(inMonth month: Int, year: Int) -> Int {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }
}

/// What the editor opens on: the item's current values and which fields its server keeps for this
/// kind of item.
nonisolated struct EditableMetadata: Equatable, Sendable {
    let itemID: String
    let kind: MediaKind
    var draft: MetadataDraft
    /// In editor order. A field the server does not store for this kind is left out.
    let fields: [MetadataField]
}

/// One title a metadata provider offered for Identify.
nonisolated struct MetadataMatch: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let year: Int?
    let overview: String?
    /// The provider's own picture, outside the media server. It carries no credentials.
    let imageURL: URL?
    /// Who found it (`TheMovieDb`, `tmdb`), for the row's caption.
    let source: String?
    /// Lower-case provider keys (`tmdb`, `imdb`, `tvdb`) to ids. Applying the match sends these.
    let providerIDs: [String: String]
}

/// How far a refresh goes. Both keep the fields an admin locked, which every edit from here does.
nonisolated enum MetadataRefreshMode: Sendable {
    /// Fill what is missing, keep what is there.
    case missing
    /// Take every unlocked field from the providers again.
    case replaceAll
}

nonisolated private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

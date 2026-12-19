import Foundation
import Observation

/// What a finished editor tells the detail page, so it reloads the right way.
enum MetadataEditOutcome: Equatable {
    case saved
    /// Identify landed. The id is the item's id afterwards, which Silo can change.
    case matched(itemID: String)
    /// The server queued a refresh; its values arrive a little later.
    case refreshQueued
}

/// The metadata editor's state: the fields as text, Identify's search, and the refresh choice.
@MainActor
@Observable
final class MetadataEditorModel {
    enum Page: Equatable {
        case fields, identify, refresh
    }

    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    let itemID: String
    let kind: MediaKind
    /// The title the page shows, for the header while the fields load.
    let displayTitle: String
    private let backend: MetadataBackend
    private let userID: String

    var page: Page = .fields
    private(set) var phase: Phase = .loading
    private(set) var fields: [MetadataField] = []
    private var original = MetadataDraft()
    /// Every field as the viewer types it. Lists are comma separated, the year and the date plain text.
    var texts: [MetadataField: String] = [:]
    private(set) var isSaving = false
    private(set) var saveError: String?

    var searchName = ""
    /// Starts empty. A stored year that is off by one (festival run, release in another country)
    /// hides the right match, so the first search goes by name and the viewer narrows it if needed.
    var searchYear = ""
    var replacesImages = true
    private(set) var isSearching = false
    /// nil until the first search answered.
    private(set) var matches: [MetadataMatch]?
    private(set) var applyingMatchID: String?
    private(set) var identifyError: String?

    private(set) var refreshingMode: MetadataRefreshMode?
    private(set) var refreshError: String?

    init(itemID: String, kind: MediaKind, displayTitle: String, backend: MetadataBackend, userID: String) {
        self.itemID = itemID
        self.kind = kind
        self.displayTitle = displayTitle
        self.backend = backend
        self.userID = userID
    }

    var canIdentify: Bool { backend.canIdentify(kind) }
    var offersImageReplacement: Bool { backend.offersImageReplacement }

    var isBusy: Bool { isSaving || isSearching || applyingMatchID != nil || refreshingMode != nil }

    var hasChanges: Bool {
        guard case .ready = phase, case .success(let draft) = parsedDraft() else { return false }
        return !draft.changedFields(from: original).isEmpty
    }

    func load() async {
        phase = .loading
        do {
            let metadata = try await backend.editableMetadata(userID: userID, itemID: itemID)
            original = metadata.draft
            fields = metadata.fields
            texts = Self.texts(from: metadata.draft)
            searchName = metadata.draft.title.isEmpty ? displayTitle : metadata.draft.title
            phase = .ready
        } catch {
            phase = .failed(ErrorText.user(for: error))
        }
    }

    func binding(_ field: MetadataField) -> String {
        texts[field] ?? ""
    }

    func set(_ field: MetadataField, _ value: String) {
        texts[field] = value
        saveError = nil
    }

    /// Saves and answers true once the server took it. Nothing changed is a success too.
    func save() async -> Bool {
        switch parsedDraft() {
        case .failure(let problem):
            saveError = problem.message
            return false
        case .success(let draft):
            guard !draft.changedFields(from: original).isEmpty else { return true }
            isSaving = true
            defer { isSaving = false }
            do {
                try await backend.saveMetadata(userID: userID, itemID: itemID, from: original, to: draft)
                original = draft
                return true
            } catch {
                saveError = ErrorText.user(for: error)
                return false
            }
        }
    }

    /// Shows Identify and searches the name right away, so the viewer lands on results instead of a
    /// form. A second visit keeps the results it already has.
    func openIdentify() async {
        page = .identify
        guard matches == nil, !isBusy else { return }
        await search()
    }

    func search() async {
        let name = searchName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let yearText = searchYear.trimmingCharacters(in: .whitespacesAndNewlines)
        let year = Int(yearText)
        if !yearText.isEmpty && year.map(Self.isPlausibleYear) != true {
            identifyError = MetadataInputProblem.year.message
            return
        }
        isSearching = true
        identifyError = nil
        defer { isSearching = false }
        do {
            matches = try await backend.identifyCandidates(itemID: itemID, kind: kind, name: name, year: year)
        } catch {
            identifyError = ErrorText.user(for: error)
        }
    }

    /// Answers the item's id afterwards, nil when the server refused.
    func apply(_ match: MetadataMatch) async -> String? {
        applyingMatchID = match.id
        identifyError = nil
        defer { applyingMatchID = nil }
        do {
            return try await backend.applyMatch(match, itemID: itemID, replacesImages: replacesImages)
        } catch {
            identifyError = ErrorText.user(for: error)
            return nil
        }
    }

    func refresh(_ mode: MetadataRefreshMode) async -> Bool {
        refreshingMode = mode
        refreshError = nil
        defer { refreshingMode = nil }
        do {
            try await backend.refreshMetadata(itemID: itemID, mode: mode)
            return true
        } catch {
            refreshError = ErrorText.user(for: error)
            return false
        }
    }

    // MARK: - Text and draft

    static func texts(from draft: MetadataDraft) -> [MetadataField: String] {
        var texts: [MetadataField: String] = [:]
        for field in MetadataField.allCases {
            texts[field] = switch field {
            case .title: draft.title
            case .originalTitle: draft.originalTitle
            case .sortTitle: draft.sortTitle
            case .year: draft.year.map(String.init) ?? ""
            case .releaseDate: draft.releaseDate?.isoString ?? ""
            case .overview: draft.overview
            case .tagline: draft.tagline
            case .genres: listText(draft.genres)
            case .studios: listText(draft.studios)
            case .contentRating: draft.contentRating
            case .tmdbID: draft.tmdbID
            case .imdbID: draft.imdbID
            case .tvdbID: draft.tvdbID
            }
        }
        return texts
    }

    /// The texts as a draft over the original, so a field this server does not list keeps its value.
    func parsedDraft() -> Result<MetadataDraft, MetadataInputProblem> {
        Self.draft(from: texts, over: original, fields: fields, canClearYear: backend.canClearYear)
    }

    static func draft(from texts: [MetadataField: String], over original: MetadataDraft,
                      fields: [MetadataField], canClearYear: Bool = true) -> Result<MetadataDraft, MetadataInputProblem> {
        var draft = original
        for field in fields {
            let text = (texts[field] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch field {
            case .title:
                guard !text.isEmpty else { return .failure(.title) }
                draft.title = text
            case .originalTitle: draft.originalTitle = text
            case .sortTitle: draft.sortTitle = text
            case .year:
                if text.isEmpty {
                    if original.year != nil && !canClearYear { return .failure(.yearRequired) }
                    draft.year = nil
                } else if let year = Int(text), isPlausibleYear(year) {
                    draft.year = year
                } else {
                    return .failure(.year)
                }
            case .releaseDate:
                if text.isEmpty {
                    draft.releaseDate = nil
                } else if let day = MetadataDay(iso: text), text.count == 10 {
                    draft.releaseDate = day
                } else {
                    return .failure(.date)
                }
            case .overview: draft.overview = text
            case .tagline: draft.tagline = text
            // A name with a comma in it ("Foo Films, Inc.") would split on the way back, so a list
            // whose text nobody touched keeps its entries as they were.
            case .genres: draft.genres = text == listText(original.genres) ? original.genres : list(text)
            case .studios: draft.studios = text == listText(original.studios) ? original.studios : list(text)
            case .contentRating: draft.contentRating = text
            case .tmdbID: draft.tmdbID = text
            case .imdbID: draft.imdbID = text
            case .tvdbID: draft.tvdbID = text
            }
        }
        return .success(draft)
    }

    private static func listText(_ list: [String]) -> String {
        list.joined(separator: ", ")
    }

    private static func list(_ text: String) -> [String] {
        MetadataDraft.cleanList(text.split(separator: ",").map(String.init))
    }

    private static func isPlausibleYear(_ year: Int) -> Bool {
        (1800...2200).contains(year)
    }
}

/// Input the editor refuses before anything goes to the server.
nonisolated enum MetadataInputProblem: LocalizedError, Equatable {
    case title, year, yearRequired, date

    var message: String {
        switch self {
        case .title: String(localized: "metadata.error.title", defaultValue: "The title can't be empty.")
        case .year: String(localized: "metadata.error.year", defaultValue: "Enter the year as four digits.")
        case .yearRequired: String(localized: "metadata.error.yearRequired",
                                   defaultValue: "This server can't remove a year. Enter one instead.")
        case .date: String(localized: "metadata.error.date", defaultValue: "Enter the date as YYYY-MM-DD.")
        }
    }

    var errorDescription: String? { message }
}

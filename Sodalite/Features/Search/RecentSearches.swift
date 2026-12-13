import Foundation

/// The last terms a profile searched for, newest first. A term is kept once a result was opened from
/// it, not on every keystroke, so half-typed words never land here. Device-local and per profile:
/// a search history is nobody else's business, so it neither syncs nor crosses profiles.
struct RecentSearches {
    static let limit = 8

    let defaults: UserDefaults
    let scope: String

    init(scope: String, defaults: UserDefaults = .standard) {
        self.scope = scope
        self.defaults = defaults
    }

    private var key: String { "search.recent.\(scope)" }

    var terms: [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    /// Moves an existing term to the front instead of listing it twice (case and accents ignored).
    func record(_ raw: String) {
        let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.count >= 2 else { return }
        var list = terms.filter { $0.compare(term, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame }
        list.insert(term, at: 0)
        defaults.set(Array(list.prefix(Self.limit)), forKey: key)
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }
}

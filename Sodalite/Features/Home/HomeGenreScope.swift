import Foundation

/// Which server genres the Genres row on Home turns into tiles, per profile scope like the rows.
enum HomeGenreScope: String, CaseIterable {
    /// The 18 main TMDB genres (`GenreFilter.aliases`), so "TV Movie" or "Reality" stay off the row.
    case standard
    /// Every genre the server lists, so a library's own genre such as "Weihnachten" gets a tile.
    case all

    static let `default`: HomeGenreScope = .standard

    private static func key(scope: String) -> String { "homeGenreScope.\(scope)" }

    static func stored(scope: String) -> HomeGenreScope {
        rawStored(scope: scope).flatMap(HomeGenreScope.init(rawValue:)) ?? .default
    }

    static func setStored(_ value: HomeGenreScope, scope: String) {
        UserDefaults.standard.set(value.rawValue, forKey: key(scope: scope))
    }

    /// The raw value for cloud sync: nil while the profile never chose, so the default stays a default.
    static func rawStored(scope: String) -> String? {
        UserDefaults.standard.string(forKey: key(scope: scope))
    }

    var localizedLabel: String {
        switch self {
        case .standard: String(localized: "home.customize.genreScope.standard", defaultValue: "Standard")
        case .all: String(localized: "home.customize.genreScope.all", defaultValue: "All")
        }
    }
}

import Foundation

/// Where Favorites is offered. Plex has none (`BackendCapabilities.favorites`), and each place that
/// would show favorites asks here, so Jellyfin and Silo keep everything they had. A list of
/// sources (Home, a combined grid) offers them while any of its servers does.
enum FavoritesAvailability {
    /// The heart on a detail page and in a card's menu.
    static func offersAction(_ capabilities: BackendCapabilities) -> Bool { capabilities.favorites }

    static func offers(_ sources: [HomeSource]) -> Bool { sources.offersFavorites }

    /// The bar without the Favorites tab where it has nothing to list.
    static func tabs<Tab: Equatable>(_ tabs: [Tab], favorites favoritesTab: Tab, offered: Bool) -> [Tab] {
        offered ? tabs : tabs.filter { $0 != favoritesTab }
    }

    /// A tab that was selected when its server stopped offering it falls back to Home.
    static func selection<Tab: Equatable>(_ selected: Tab, favorites favoritesTab: Tab, home: Tab, offered: Bool) -> Tab {
        !offered && selected == favoritesTab ? home : selected
    }

    /// The banner's mode as it runs: a stored Favorites pick is the default mode where it has no
    /// titles to show. The stored value stays, so a server with favorites brings it back.
    static func effective(_ mode: HomeHeroMode, offered: Bool) -> HomeHeroMode {
        offered || mode != .favorites ? mode : .default
    }

    /// The banner picker's choices.
    static func heroModes(offered: Bool) -> [HomeHeroMode] {
        HomeHeroMode.allCases.filter { offered || $0 != .favorites }
    }

    /// The filter menu's state choices.
    static func stateFilters(offered: Bool) -> [LibraryStateFilter] {
        LibraryStateFilter.allCases.filter { offered || $0 != .favorites }
    }
}

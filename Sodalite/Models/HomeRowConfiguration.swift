import SwiftUI

enum HomeRowType: String, Codable, Sendable, CaseIterable, Identifiable {
    // Declaration order = default display order for fresh installs / Reset (defaultConfig uses allCases.enumerated()); existing users keep their saved order.
    case continueWatching
    case nextUp
    /// Announced episodes of the shows the profile is caught up on (Sodalite#198). Off by default:
    /// it needs a metadata plugin that lists unaired episodes, or Seerr.
    case upcoming
    case myMedia
    case favorites
    case favoriteEpisodes
    /// The Favorites row split by kind, off by default. Favorites itself keeps movies, shows and
    /// collections together.
    case favoriteMovies
    case favoriteShows
    case latestMovies
    case latestShows
    /// Ordered by release/air date, unlike every Latest row above (those order by DateCreated).
    case recentlyReleasedMovies
    case recentlyReleasedShows
    /// The connected Trakt account's watchlist. Renders nothing without a Trakt connection.
    case traktWatchlist
    /// One row per personal Trakt list.
    case traktLists
    case discoverProviders
    case collections
    case playlists
    case genres
    case recentlyAdded
    case topRatedMovies
    case topRatedShows
    case allMovies
    case allSeries
    /// Dynamic per-library "Latest in <library>" row; never from `allCases`, only instantiated by reconciliation (fills libraryID/libraryName/collectionType).
    case libraryLatest
    /// One of the server's own Home rows (recommendations and the like). Like `.libraryLatest` a
    /// template: only reconciliation instantiates it, once a server lists the section.
    case serverSection

    var id: String { rawValue }

    /// The rows that list the viewer's favorites, which a server without favorites cannot fill.
    var isFavoritesRow: Bool {
        self == .favorites || self == .favoriteEpisodes || self == .favoriteMovies || self == .favoriteShows
    }

    /// Cases that exist only as instances reconciliation makes, never from `allCases`.
    var isInstantiatedPerEntry: Bool { self == .libraryLatest || self == .serverSection }

    var defaultEnabled: Bool {
        switch self {
        // collections/playlists included: a server without either renders nothing (HomeViewModel
        // drops empty rows), so the default costs users who have none exactly one query each and
        // saves the rest a trip through Customize Home (mikepaggi, Sodalite#73).
        case .continueWatching, .nextUp, .myMedia, .favorites, .favoriteEpisodes, .latestMovies,
             .latestShows, .discoverProviders, .genres, .collections, .playlists,
             .traktWatchlist, .traktLists:
            true
        default:
            false
        }
    }

    var cardStyle: MediaCardStyle {
        switch self {
        case .continueWatching, .nextUp, .upcoming, .favoriteEpisodes:
            .landscape
        default:
            .poster
        }
    }

    var usesBackdrop: Bool {
        switch self {
        case .continueWatching, .nextUp, .favoriteEpisodes:
            true
        default:
            false
        }
    }

    /// Genres show tag cards rather than media items.
    var isTagRow: Bool {
        switch self {
        case .genres:
            true
        default:
            false
        }
    }

    /// Row not sourced from Jellyfin (today only Discover/Jellyseerr): hardcoded provider list, pushes a Seerr-backed grid, not FilteredGridView.
    var isDiscoverProviderRow: Bool { self == .discoverProviders }

    /// Built from the Trakt snapshot by `TraktHomeRows`, never by the Jellyfin fan-out.
    var isTraktRow: Bool { self == .traktWatchlist || self == .traktLists }

    var localizedTitle: LocalizedStringKey {
        switch self {
        case .continueWatching: "home.continueWatching"
        case .nextUp: "home.nextUp"
        case .upcoming: "home.upcoming"
        case .latestMovies: "home.latestMovies"
        case .latestShows: "home.latestShows"
        case .recentlyReleasedMovies: "home.recentlyReleasedMovies"
        case .recentlyReleasedShows: "home.recentlyReleasedShows"
        case .allMovies: "home.allMovies"
        case .allSeries: "home.allSeries"
        case .favorites: "home.favorites"
        case .favoriteEpisodes: "home.favoriteEpisodes"
        case .favoriteMovies: "home.favoriteMovies"
        case .favoriteShows: "home.favoriteShows"
        case .topRatedMovies: "home.topRatedMovies"
        case .topRatedShows: "home.topRatedShows"
        case .recentlyAdded: "home.recentlyAdded"
        case .genres: "home.genres"
        case .collections: "home.collections"
        case .playlists: "home.playlists"
        case .discoverProviders: "home.discoverProviders"
        case .traktWatchlist: "home.traktWatchlist"
        case .traktLists: "home.traktLists"
        case .myMedia: "home.myMedia"
        case .libraryLatest: "home.latestMovies"
        case .serverSection: "home.customize.serverSections"
        }
    }

    var systemImage: String {
        switch self {
        case .continueWatching: "play.circle"
        case .nextUp: "forward"
        case .upcoming: "calendar.badge.plus"
        case .latestMovies: "film"
        case .latestShows: "tv"
        case .recentlyReleasedMovies: "calendar"
        case .recentlyReleasedShows: "calendar.badge.clock"
        case .allMovies: "film.stack"
        case .allSeries: "rectangle.stack"
        case .favorites: "heart.fill"
        case .favoriteEpisodes: "heart.rectangle"
        case .favoriteMovies: "heart.circle"
        case .favoriteShows: "heart.text.square"
        case .topRatedMovies: "star.fill"
        case .topRatedShows: "star.fill"
        case .recentlyAdded: "clock"
        case .genres: "tag"
        case .collections: "rectangle.stack.fill"
        case .playlists: "list.and.film"
        case .discoverProviders: "tv.badge.wifi"
        case .traktWatchlist: "bookmark"
        case .traktLists: "list.bullet.rectangle"
        case .myMedia: "rectangle.grid.2x2"
        case .libraryLatest: "film"
        case .serverSection: "sparkles"
        }
    }
}

struct HomeRowConfig: Codable, Sendable, Identifiable, Equatable {
    let type: HomeRowType
    var isEnabled: Bool
    var sortOrder: Int
    /// `.libraryLatest` only: scopes the Latest query and gives the row a stable identity across launches/server switches.
    var libraryID: String?
    var libraryName: String?
    /// `.libraryLatest` only: the library's raw collection type as the server sends it. Stored as is,
    /// so a saved layout reads back unchanged; compare through `libraryType`.
    var collectionType: String?
    /// The user's own heading for the row, set in Customize Home. nil keeps the built-in title.
    var customTitle: String? = nil
    /// `.serverSection` only: the server's section id, its title as the server last sent it, and
    /// the server that offered it. A server's rows are never merged with another's.
    var serverSectionID: String? = nil
    var serverSectionTitle: String? = nil
    var serverSectionOwner: String? = nil

    nonisolated var libraryType: LibraryType {
        collectionType.flatMap(LibraryType.init(jellyfinCollectionType:)) ?? .unknown
    }

    /// Every row but the Trakt lists, which are several rows that each carry their list's own name.
    var isRenamable: Bool { type != .traktLists }

    /// Trimmed and capped; an empty entry means "back to the built-in title".
    static func sanitizedTitle(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(maxCustomTitleLength))
    }

    static let maxCustomTitleLength = 60

    /// Customize-list icon; `.libraryLatest` derives from collectionType so TV libraries don't get the "film" fallback (Sodalite#15).
    var systemImage: String {
        if type == .libraryLatest, libraryType == .tvshows {
            return "tv"
        }
        if type == .libraryLatest, libraryType == .boxsets {
            return HomeRowType.collections.systemImage
        }
        return type.systemImage
    }

    /// `.libraryLatest` rows share an enum rawValue, so id folds in libraryID to stay unique/stable.
    var id: String {
        if type == .libraryLatest, let libraryID {
            return "libraryLatest:\(libraryID)"
        }
        if type == .serverSection, let serverSectionID, let serverSectionOwner {
            return Self.serverSectionRowID(owner: serverSectionOwner, section: serverSectionID)
        }
        return type.rawValue
    }

    static func serverSectionRowID(owner: String, section: String) -> String {
        "serverSection:\(owner):\(section)"
    }

    static func defaultConfig() -> [HomeRowConfig] {
        // The per-entry cases are templates; excluded here, added by reconciliation once libraries and sections are known.
        HomeRowType.allCases
            .filter { !$0.isInstantiatedPerEntry }
            .enumerated()
            .map { index, type in
                HomeRowConfig(type: type, isEnabled: type.defaultEnabled, sortOrder: index)
            }
    }
}

extension HomeRowConfig {
    /// Library types that get their own per-library row. A `boxsets` library's row is not a Latest
    /// row but the library's own folders in the server's order: a server that groups its collections
    /// into several such libraries (one per shelf) means each to be a shelf of its own, and the
    /// aggregated Collections row would pour all of them into one.
    static let perLibraryLatestTypes: Set<LibraryType> = [.movies, .tvshows, .boxsets]

    /// The aggregated row a per-library row splits its library out of.
    static func aggregatedLatestRow(for type: LibraryType) -> HomeRowType? {
        switch type {
        case .movies: .latestMovies
        case .tvshows: .latestShows
        case .boxsets: .collections
        default: nil
        }
    }

    /// Merge `stored` with server `libraries`: existing rows keep enabled/sortOrder, add a `.libraryLatest` per movies/tvshows lib (refresh name/type), drop vanished ones. On a saved layout a new per-library row arrives switched off, so nothing on an existing Home moves.
    ///
    /// Every movie and show library gets a row of its own, also the only one of its type: that is
    /// how a library the server builds from a catalog list gets a shelf, with Show All behind it
    /// (Discord, 2026-12-06). A collection library gets one only where there are several, since a
    /// single one is exactly the aggregated Collections row. A collection row that loses that
    /// reason is retired, and if the user had it on, Collections is switched on in its place.
    ///
    /// `isFreshInstall` (nothing stored for the scope yet) lays the result out with
    /// `applyingDefaultLayout`, the same rule Reset applies, so the two still land on one page.
    /// `shownOnServer` is what the server's own Home shows (`ServerHomeLatest`); only that layout
    /// reads it.
    static func reconciled(
        stored: [HomeRowConfig],
        libraries: [MediaLibrary],
        serverSections: [String: [ServerSection]] = [:],
        shownOnServer: [String: Bool] = [:],
        isFreshInstall: Bool = false
    ) -> [HomeRowConfig] {
        let latestLibs = libraries.filter {
            perLibraryLatestTypes.contains($0.type)
        }
        let liveIDs = Set(latestLibs.map(\.id))
        let collectionLibraryCount = latestLibs.filter { $0.type == .boxsets }.count
        let splitLibs = latestLibs.filter { $0.type != .boxsets || collectionLibraryCount > 1 }
        let splitIDs = Set(splitLibs.map(\.id))
        let hadCollectionRows = stored.contains { $0.type == .libraryLatest && $0.libraryType == .boxsets }

        var retiredEnabledTypes: Set<LibraryType> = []
        var result = stored.filter { config in
            guard config.type == .libraryLatest else { return true }
            guard let libraryID = config.libraryID else { return false }
            if splitIDs.contains(libraryID) { return true }
            // Retired for redundancy, not because the library vanished: hand the state over. A row
            // whose library is gone takes its content with it, so it hands over nothing.
            if liveIDs.contains(libraryID), config.isEnabled, config.collectionType != nil {
                retiredEnabledTypes.insert(config.libraryType)
            }
            return false
        }

        // Refresh name/collectionType on surviving dynamic rows.
        for i in result.indices where result[i].type == .libraryLatest {
            if let lib = splitLibs.first(where: { $0.id == result[i].libraryID }) {
                result[i].libraryName = lib.name
                result[i].collectionType = lib.collectionType
            }
        }

        // Append rows for libraries not yet represented, disabled by default (opt-in via Customize).
        var nextOrder = (result.map(\.sortOrder).max() ?? -1) + 1
        // Track appended ids: duplicate library ids would yield colliding composite ids and break SwiftUI Identifiable/ForEach.
        var knownIDs = Set(result.compactMap { $0.type == .libraryLatest ? $0.libraryID : nil })
        for lib in splitLibs where !knownIDs.contains(lib.id) {
            result.append(
                HomeRowConfig(
                    type: .libraryLatest,
                    isEnabled: false,
                    sortOrder: nextOrder,
                    libraryID: lib.id,
                    libraryName: lib.name,
                    collectionType: lib.collectionType
                )
            )
            knownIDs.insert(lib.id)
            nextOrder += 1
        }

        // A row type added in a later app version is missing from every persisted config, and this
        // is the only path that sees stored configs, so append it with its default state instead of
        // making the user hit Reset. Existing rows keep their saved isEnabled/sortOrder, which keeps
        // the pass idempotent.
        let presentTypes = Set(result.map(\.type))
        for type in HomeRowType.allCases
        where !type.isInstantiatedPerEntry && !presentTypes.contains(type) {
            result.append(HomeRowConfig(type: type, isEnabled: type.defaultEnabled, sortOrder: nextOrder))
            nextOrder += 1
        }

        result = reconcileServerSections(result, offered: serverSections)

        // After the append above, so the aggregated row is guaranteed to be there to switch on.
        for libraryType in retiredEnabledTypes {
            guard let rowType = aggregatedLatestRow(for: libraryType),
                  let index = result.firstIndex(where: { $0.type == rowType })
            else { continue }
            result[index].isEnabled = true
        }

        if isFreshInstall { return applyingDefaultLayout(result, shownOnServer: shownOnServer) }
        // Collection shelves arrive split even on a saved layout, the first time they appear, while
        // the user has Collections on: the one aggregated row is the layout the server did NOT ask
        // for, and finding the fix behind Reset is not a reasonable ask. Latest rows stay opt-in.
        let collectionsOn = result.contains { $0.type == .collections && $0.isEnabled }
        if !hadCollectionRows, collectionsOn,
           result.contains(where: { $0.type == .libraryLatest && $0.libraryType == .boxsets }) {
            return applyingDefaultLayout(result, only: [.boxsets])
        }
        return result
    }

    /// A server that answered is the truth about its own sections: new ones arrive off, renamed
    /// ones follow the server, gone ones leave. A server that is not in `offered` was not asked, so
    /// its rows stay as they were.
    private static func reconcileServerSections(
        _ rows: [HomeRowConfig], offered: [String: [ServerSection]]
    ) -> [HomeRowConfig] {
        guard !offered.isEmpty else { return rows }
        var result = rows.filter { row in
            guard row.type == .serverSection, let owner = row.serverSectionOwner,
                  let sections = offered[owner] else { return true }
            return sections.contains { $0.id == row.serverSectionID }
        }
        for index in result.indices where result[index].type == .serverSection {
            if let owner = result[index].serverSectionOwner,
               let section = offered[owner]?.first(where: { $0.id == result[index].serverSectionID }) {
                result[index].serverSectionTitle = section.title
            }
        }
        var nextOrder = (result.map(\.sortOrder).max() ?? -1) + 1
        let known = Set(result.map(\.id))
        for owner in offered.keys.sorted() {
            for section in offered[owner] ?? [] {
                let id = serverSectionRowID(owner: owner, section: section.id)
                guard !known.contains(id) else { continue }
                result.append(HomeRowConfig(
                    type: .serverSection, isEnabled: false, sortOrder: nextOrder,
                    serverSectionID: section.id, serverSectionTitle: section.title, serverSectionOwner: owner
                ))
                nextOrder += 1
            }
        }
        return result
    }

    /// Where the per-library rows of a type stand and which are on, for a fresh install, Reset and
    /// "Match server". A saved layout never gets it behind its back.
    ///
    /// Where the server says which libraries its own Home shows (`shownOnServer`, Jellyfin's and
    /// Emby's "Display on home screen"), exactly those rows go on and the aggregated row goes off,
    /// also for a single library. Otherwise a type with several libraries gets every row on, and a
    /// single library keeps the aggregated row: mixing a second library into one shelf is what hid
    /// a TMDB Trending library inside Latest Movies (Discord, 2026-10-16). Collection libraries
    /// never follow the server, which shows no Latest row for them, and a server that shows none
    /// of a type's libraries does not count either, so a reset never leaves a type without a row.
    /// The rows stand where the aggregated row stood.
    ///
    /// `serverOnly` is the "Match server" button: it touches only the types the server answered
    /// for, and only their switches, so the order the user set stays.
    static func applyingDefaultLayout(
        _ configs: [HomeRowConfig],
        shownOnServer: [String: Bool] = [:],
        only types: Set<LibraryType>? = nil,
        serverOnly: Bool = false
    ) -> [HomeRowConfig] {
        let perLibrary = configs.filter { $0.type == .libraryLatest }
        // Grouped by the stored string, not the enum: two unknown collection types stay apart, as
        // they always did. Only the three types with an aggregated row ever split anyway.
        let groups = Dictionary(grouping: perLibrary) { $0.collectionType ?? "" }

        var ordered = configs.sorted { $0.sortOrder < $1.sortOrder }
        var changed = false
        for (collectionType, rows) in groups.sorted(by: { $0.key < $1.key }) {
            guard let libraryType = LibraryType(jellyfinCollectionType: collectionType),
                  types?.contains(libraryType) ?? true,
                  let aggregate = aggregatedLatestRow(for: libraryType) else { continue }
            let serverPick = serverPick(rows, libraryType: libraryType, shownOnServer: shownOnServer)
            if serverOnly {
                guard let serverPick else { continue }
                for index in ordered.indices {
                    if ordered[index].type == aggregate {
                        ordered[index].isEnabled = false
                    } else if ordered[index].type == .libraryLatest,
                              ordered[index].collectionType == collectionType,
                              let shown = ordered[index].libraryID.flatMap({ serverPick[$0] }) {
                        ordered[index].isEnabled = shown
                    }
                }
                continue
            }
            guard serverPick != nil || rows.count > 1 else { continue }

            let isTypeRow = { (config: HomeRowConfig) in
                config.type == .libraryLatest && config.collectionType == collectionType
            }
            var split = ordered.filter(isTypeRow)
            ordered.removeAll(where: isTypeRow)
            guard let anchor = ordered.firstIndex(where: { $0.type == aggregate }) else {
                ordered.append(contentsOf: split)
                continue
            }
            ordered[anchor].isEnabled = false
            for index in split.indices {
                split[index].isEnabled = serverPick?[split[index].libraryID ?? ""] ?? true
            }
            ordered.insert(contentsOf: split, at: anchor + 1)
            changed = true
        }
        if serverOnly {
            // Switches only: hand back the input order with its sortOrders untouched.
            let byID = Dictionary(ordered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return configs.map { byID[$0.id] ?? $0 }
        }
        guard changed else { return configs }
        for index in ordered.indices { ordered[index].sortOrder = index }
        return ordered
    }

    /// The server's word on each row of one type, or nil when it did not give one for all of them
    /// or shows none of them.
    private static func serverPick(
        _ rows: [HomeRowConfig], libraryType: LibraryType, shownOnServer: [String: Bool]
    ) -> [String: Bool]? {
        guard libraryType != .boxsets else { return nil }
        var pick: [String: Bool] = [:]
        for row in rows {
            guard let id = row.libraryID, let shown = shownOnServer[id] else { return nil }
            pick[id] = shown
        }
        return pick.values.contains(true) ? pick : nil
    }

    /// "Match server" in Customize: the server's own Home choice laid over a saved layout. Rows of
    /// a type the server said nothing about stay as they are.
    static func matchingServerHome(_ configs: [HomeRowConfig], shownOnServer: [String: Bool]) -> [HomeRowConfig] {
        applyingDefaultLayout(configs, shownOnServer: shownOnServer, serverOnly: true)
    }

    /// Whether "Match server" would change anything, so the button never shows to do nothing.
    static func canMatchServerHome(_ configs: [HomeRowConfig], shownOnServer: [String: Bool]) -> Bool {
        matchingServerHome(configs, shownOnServer: shownOnServer) != configs
    }

    /// Reset static rows to default order/enabled state and keep the discovered `.libraryLatest` rows, laid out by `applyingDefaultLayout` exactly as a fresh install lays them out.
    static func resetToDefault(current: [HomeRowConfig], shownOnServer: [String: Bool] = [:]) -> [HomeRowConfig] {
        var result = defaultConfig()
        var order = result.count
        for config in current where config.type == .libraryLatest {
            result.append(
                HomeRowConfig(
                    type: .libraryLatest,
                    isEnabled: false,
                    sortOrder: order,
                    libraryID: config.libraryID,
                    libraryName: config.libraryName,
                    collectionType: config.collectionType
                )
            )
            order += 1
        }
        for config in current where config.type == .serverSection {
            var kept = config
            kept.isEnabled = false
            kept.sortOrder = order
            kept.customTitle = nil
            result.append(kept)
            order += 1
        }
        return applyingDefaultLayout(result, shownOnServer: shownOnServer)
    }
}

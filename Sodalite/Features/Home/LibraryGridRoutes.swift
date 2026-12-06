import SwiftUI

/// Where a My Media tile and the favorites list open, for Home's rows and for the Favorites and My
/// Media tabs (Sodalite#270). One place, so a tile opens the same grid with the same cache slot and
/// the same remembered sort from either.
struct LibraryGridRoutes {
    /// The profile's servers, active first, as `DependencyContainer.homeSources` lists them.
    let sources: [HomeSource]
    /// The active server and profile; nil before a session exists, and then a single server's grids
    /// stay uncached rather than caching under a guess.
    let cacheIdentity: CacheIdentity?
    /// The profile scope sort choices are filed under; nil before a session exists.
    let sortScope: String?

    var combinedSources: [HomeSource]? { sources.count > 1 ? sources : nil }

    /// The combined slot when servers are combined, so a grid and Home's precompute agree on one.
    var feedIdentity: CacheIdentity? {
        sources.count > 1
            ? HomeViewModel.combinedIdentity(for: sources, userID: cacheIdentity?.userID ?? "")
            : cacheIdentity
    }

    func tileScope(_ key: String) -> FilterCacheScope? {
        feedIdentity.map { FilterCacheScope(key: key, identity: $0) }
    }

    /// A library of a combined secondary caches under that server's identity. The empty fallback is
    /// the one Home's library tiles always had.
    func gridIdentity(forLibrary library: MediaLibrary) -> CacheIdentity {
        guard let owner = library.serverID,
              let source = sources.first(where: { $0.serverID == owner }), !source.isActive
        else { return cacheIdentity ?? CacheIdentity(serverID: "", userID: "") }
        return CacheIdentity(serverID: source.serverID, userID: source.userID)
    }

    /// The secondary a library belongs to; nil for the active server's.
    func secondaryServerID(owning serverID: String?) -> String? {
        sources.first(where: { $0.serverID == serverID && !$0.isActive })?.serverID
    }

    /// Every movie or every series on every combined server, alphabetical. The grid behind both the
    /// rows' Show All and My Media's "All" tiles (Sodalite#240), so the two share one cache slot and
    /// one remembered sort.
    func allItems(_ type: MediaKind) -> FilterDestination {
        let rowType: HomeRowType = type == .movie ? .allMovies : .allSeries
        return FilterDestination(
            title: String(localized: type == .movie ? "home.allMovies" : "home.allSeries"),
            query: MediaQuery(
                kinds: [type],
                sort: [.title],
                direction: .ascending,
                page: .first(50),
                fields: .row
            ),
            cacheScope: tileScope(FilterCacheKey.Home.row(rowType.rawValue)),
            sortScope: sortScope.map { LibrarySortScope.homeRow(rowType.rawValue, scope: $0) },
            sources: combinedSources
        )
    }

    /// The grid a My Media tile opens. `libraries` is the profile's browsable list, which decides
    /// whether a collection library is scoped by its id.
    func library(_ library: MediaLibrary, among libraries: [MediaLibrary]) -> FilterDestination {
        if let type = MyMediaLibraries.aggregateType(library) { return allItems(type) }
        let grouping = HomeRowConfig.collectionGrouping(scope: sortScope ?? "")
        let query = MyMediaLibraries.gridQuery(
            for: library, grouping: grouping,
            scopesCollections: MyMediaLibraries.scopesCollections(library, among: libraries)
        )
        return FilterDestination(
            title: library.name,
            query: query,
            cacheScope: FilterCacheScope(
                key: FilterCacheKey.Home.library(id: library.id, grouping: grouping),
                identity: gridIdentity(forLibrary: library)
            ),
            sortScope: sortScope.map { LibrarySortScope.library(id: library.id, scope: $0) },
            hidesAudioPlaylists: MyMediaLibraries.hidesAudioPlaylists(library.type),
            serverID: secondaryServerID(owning: library.serverID)
        )
    }

    /// The Favorites tab: the Favorites row's whole list, under the row's Show All cache slot and
    /// sort, so the tab and the row's grid open the same.
    func favorites() -> FilterDestination {
        let grid = HomeShowAll.favoritesGrid
        let rowID = HomeRowType.favorites.rawValue
        return FilterDestination(
            title: String(localized: "home.favorites"),
            query: grid.query,
            cacheScope: tileScope(FilterCacheKey.Home.row(rowID)),
            sortScope: sortScope.map { LibrarySortScope.homeRow(rowID, scope: $0) },
            defaultSort: grid.defaultSort,
            sources: combinedSources
        )
    }
}

extension FilteredGridView {
    /// Every field of a destination, in one place: the three places that open one spelled the init
    /// out by hand and had already started to drop fields.
    init(destination: FilterDestination, isTabRoot: Bool = false, reloadsOn: Notification.Name? = nil) {
        self.init(
            title: destination.title,
            query: destination.query,
            smartProviderID: destination.smartProviderID,
            smartProviderRegion: destination.smartProviderRegion,
            cacheScope: destination.cacheScope,
            sortScope: destination.sortScope,
            defaultSort: destination.defaultSort,
            hidesAudioPlaylists: destination.hidesAudioPlaylists,
            hidesVirtualItems: destination.hidesVirtualItems,
            sources: destination.sources,
            isTabRoot: isTabRoot,
            reloadsOn: reloadsOn
        )
    }
}

/// A destination's grid on the server it belongs to: a My Media tile from a combined Home's
/// secondary browses that server (Sodalite#85).
struct FilterDestinationGrid: View {
    let destination: FilterDestination

    @Environment(\.dependencies) private var dependencies

    var body: some View {
        FilteredGridView(destination: destination)
            .environment(\.serverSession, destination.serverID.map { dependencies.sessionRegistry.session(forServerID: $0) })
    }
}

import SwiftUI

/// Sodalite#270. The Favorites row's whole list as a tab: the grid the row's Show All opens, at the
/// root of its own stack. A favorite added or removed anywhere reloads it in place, because a tab page
/// is kept once it was opened and would otherwise show the list from its first visit.
struct FavoritesTabView: View {
    @Environment(\.dependencies) private var dependencies
    @Environment(\.appState) private var appState

    var body: some View {
        let destination = LibraryGridRoutes.active(dependencies: dependencies, appState: appState).favorites()
        ThemeNavigationStack {
            FilteredGridView(
                title: destination.title,
                query: destination.query,
                cacheScope: destination.cacheScope,
                sortScope: destination.sortScope,
                defaultSort: destination.defaultSort,
                sources: destination.sources,
                isTabRoot: true,
                reloadsOn: .homeFavoritesDidChange
            )
            .reservesShellChrome()
        }
    }
}

extension LibraryGridRoutes {
    /// The routes for the active profile, for a tab that has no Home view model to ask.
    static func active(dependencies: DependencyContainer, appState: AppState) -> LibraryGridRoutes {
        let userID = appState.activeUser?.id ?? ""
        return LibraryGridRoutes(
            sources: userID.isEmpty ? [] : dependencies.homeSources(activeUserID: userID),
            cacheIdentity: appState.cacheIdentity ?? CacheIdentity(serverID: "", userID: userID),
            sortScope: appState.profileKey?.storageScope
        )
    }
}

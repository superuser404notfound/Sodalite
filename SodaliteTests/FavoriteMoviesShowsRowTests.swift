import Testing
@testable import Sodalite

/// Favorite Movies and Favorite Shows split the Favorites row by kind (Discord, 2026-12-12). They are
/// opt-in, so a saved layout gets them switched off and the Favorites row stays as it was.
@MainActor
struct FavoriteMoviesShowsRowTests {
    @Test func rowsAreOffByDefaultAndListedInTheDefaultLayout() {
        for type in [HomeRowType.favoriteMovies, .favoriteShows] {
            #expect(!type.defaultEnabled)
            #expect(type.isFavoritesRow)
            #expect(type.cardStyle == .poster)
            #expect(HomeRowConfig.defaultConfig().contains { $0.type == type && !$0.isEnabled })
        }
    }

    @Test func aSavedLayoutGetsThemSwitchedOff() {
        let saved = [
            HomeRowConfig(type: .favorites, isEnabled: true, sortOrder: 0),
            HomeRowConfig(type: .continueWatching, isEnabled: true, sortOrder: 1),
        ]
        let result = HomeRowConfig.reconciled(stored: saved, libraries: [])
        #expect(result.first { $0.type == .favorites }?.isEnabled == true)
        #expect(result.first { $0.type == .favoriteMovies }?.isEnabled == false)
        #expect(result.first { $0.type == .favoriteShows }?.isEnabled == false)
    }

    @Test func eachFavoritesRowHasItsOwnIcon() {
        let icons = [HomeRowType.favorites, .favoriteEpisodes, .favoriteMovies, .favoriteShows].map(\.systemImage)
        #expect(Set(icons).count == icons.count)
    }

    @Test func mergedRowsSortByNameLikeFavorites() {
        for type in [HomeRowType.favoriteMovies, .favoriteShows] {
            #expect(HomeMerger.order(for: type, mergedContinueWatching: false) == .sortNameAscending)
            #expect(HomeMerger.limit(for: type, mergedContinueWatching: false) == 30)
        }
    }
}

import Foundation
import Testing
@testable import Sodalite

/// The viewer's writes on a Plex server, and what a backend without favorites takes off the screen.
@Suite("Plex user state")
@MainActor
struct PlexUserStateTests {
    private func backend(played: Bool = false) -> (PlexBackend, PlexTVStub) {
        let stub = PlexTVStub { sent in
            if sent.path == "/library/metadata/5" {
                let item: [String: Any] = ["ratingKey": "5", "type": "episode", "title": "Five", "viewCount": played ? 2 : 0]
                return PlexTVStub.Answer(body: PlexTestData.json(["MediaContainer": ["Metadata": [item]]]))
            }
            return PlexTVStub.Answer()
        }
        let client = PlexClient(httpClient: stub, deviceID: "device-1")
        client.baseURL = URL(string: "http://10.0.0.5:32400")
        client.accessToken = "server-token"
        return (PlexBackend(client: client, serverID: PlexTestData.serverOne), stub)
    }

    private func value(_ name: String, in sent: PlexTVStub.Sent) -> String? {
        sent.query.first { $0.name == name }?.value
    }

    @Test func scrobbleSendsLibraryIdentifier() async throws {
        let (backend, stub) = backend()
        try await backend.items.setPlayed(userID: "u", itemID: "5", isPlayed: true)
        try await backend.items.setPlayed(userID: "u", itemID: "5", isPlayed: false)
        let sent = stub.sent
        #expect(sent.map(\.route) == ["GET /:/scrobble", "GET /:/unscrobble"])
        for request in sent {
            #expect(value("key", in: request) == "5")
            #expect(value("identifier", in: request) == "com.plexapp.plugins.library")
            #expect(request.token == "server-token")
        }
    }

    @Test func ratingNilClears() async throws {
        let (backend, stub) = backend()
        for rating in [7.5, 8, 0, 0.4, 12, nil] as [Double?] {
            try await backend.items.setRating(userID: "u", itemID: "5", rating: rating)
        }
        let sent = stub.sent
        #expect(sent.allSatisfy { $0.route == "PUT /:/rate" })
        // Whole points, 0 and nil both clear, and the top is 10.
        #expect(sent.map { value("rating", in: $0) } == ["8", "8", "-1", "-1", "10", "-1"])
        #expect(sent.allSatisfy { value("identifier", in: $0) == "com.plexapp.plugins.library" })
    }

    @Test func clearingAnUnplayedPositionIsOneUnscrobble() async throws {
        let (backend, stub) = backend(played: false)
        try await backend.items.clearPlaybackPosition(userID: "u", itemID: "5")
        #expect(stub.sent.map(\.route) == ["GET /library/metadata/5", "GET /:/unscrobble"])
    }

    @Test func clearingAPlayedPositionPutsTheMarkBack() async throws {
        let (backend, stub) = backend(played: true)
        try await backend.items.clearPlaybackPosition(userID: "u", itemID: "5")
        #expect(stub.sent.map(\.route) == ["GET /library/metadata/5", "GET /:/unscrobble", "GET /:/scrobble"])
    }

    @Test func aFailedScrobbleAfterTheUnscrobbleIsRetriedOnce() async throws {
        let failures = Counter()
        let stub = PlexTVStub { sent in
            if sent.path == "/library/metadata/5" {
                let item: [String: Any] = ["ratingKey": "5", "type": "episode", "title": "Five", "viewCount": 1]
                return PlexTVStub.Answer(body: PlexTestData.json(["MediaContainer": ["Metadata": [item]]]))
            }
            if sent.path == "/:/scrobble", failures.next() == 0 { return PlexTVStub.Answer(status: 500) }
            return PlexTVStub.Answer()
        }
        let client = PlexClient(httpClient: stub, deviceID: "device-1")
        client.baseURL = URL(string: "http://10.0.0.5:32400")
        client.accessToken = "server-token"
        let backend = PlexBackend(client: client, serverID: PlexTestData.serverOne)
        try await backend.items.clearPlaybackPosition(userID: "u", itemID: "5")
        #expect(stub.sent.map(\.route) == ["GET /library/metadata/5", "GET /:/unscrobble", "GET /:/scrobble", "GET /:/scrobble"])
    }

    nonisolated final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func next() -> Int { lock.withLock { defer { count += 1 }; return count } }
    }

    @Test func favoritesAreOnlyOfferedWhereTheBackendKeepsThem() {
        #expect(PlexCapabilities.value.favorites == false)
        #expect(JellyfinCapabilities.for(.jellyfin).favorites)
        #expect(JellyfinCapabilities.for(.emby).favorites)
        #expect(SiloCapabilities.value.favorites)
    }

    private func source(_ id: String, favorites: Bool) -> HomeSource {
        HomeSource(serverID: id, serverName: id, userID: "u", libraryService: HomeSourceRowTests.RecordingLibrary(),
                   isActive: id == "a", offersFavorites: favorites)
    }

    @Test func favoritesRowsFollowTheSources() {
        #expect([source("a", favorites: false)].offersFavorites == false)
        #expect([source("a", favorites: false), source("b", favorites: true)].offersFavorites)
        #expect([source("a", favorites: true)].offersFavorites)
        #expect([HomeSource]().offersFavorites)
    }

    @Test func favoriteActionHiddenWithoutCapability() {
        let configs = [
            HomeRowConfig(type: .favorites, isEnabled: true, sortOrder: 0),
            HomeRowConfig(type: .favoriteEpisodes, isEnabled: true, sortOrder: 1),
            HomeRowConfig(type: .allMovies, isEnabled: true, sortOrder: 2),
            HomeRowConfig(type: .favoriteMovies, isEnabled: true, sortOrder: 3),
            HomeRowConfig(type: .favoriteShows, isEnabled: true, sortOrder: 4),
        ]
        func plan(_ sources: [HomeSource]) -> [String] {
            let model = HomeViewModel(
                libraryService: HomeSourceRowTests.RecordingLibrary(),
                imageService: ArtworkService(baseURLProvider: { URL(string: "http://a.lan") }),
                userID: "u", serverID: "a-\(UUID().uuidString)", sources: sources)
            return model.plannedRows(from: configs).map(\.id)
        }
        #expect(plan([source("a", favorites: true)]) == ["favorites", "favoriteEpisodes", "allMovies", "favoriteMovies", "favoriteShows"])
        #expect(plan([source("a", favorites: false)]) == ["allMovies"])
    }

    // MARK: Where Favorites shows

    @Test func theActionFollowsTheCapability() {
        #expect(FavoritesAvailability.offersAction(JellyfinCapabilities.for(.jellyfin)))
        #expect(FavoritesAvailability.offersAction(JellyfinCapabilities.for(.emby)))
        #expect(FavoritesAvailability.offersAction(SiloCapabilities.value))
        #expect(!FavoritesAvailability.offersAction(PlexCapabilities.value))
    }

    @Test func theFavoritesTabLeavesTheBarWithoutFavorites() {
        let bar: [AppTab] = [.home, .favorites, .search]
        #expect(FavoritesAvailability.tabs(bar, favorites: .favorites, offered: true) == bar)
        #expect(FavoritesAvailability.tabs(bar, favorites: .favorites, offered: false) == [.home, .search])
    }

    @Test func aSelectedFavoritesTabFallsBackToHome() {
        func pick(_ tab: ShellTab, offered: Bool) -> ShellTab {
            FavoritesAvailability.selection(tab, favorites: .favorites, home: .home, offered: offered)
        }
        #expect(pick(.favorites, offered: false) == .home)
        #expect(pick(.favorites, offered: true) == .favorites)
        #expect(pick(.search, offered: false) == .search)
    }

    @Test func aStoredFavoritesBannerRunsAsTheDefaultWithoutFavorites() {
        #expect(FavoritesAvailability.effective(.favorites, offered: false) == .default)
        #expect(FavoritesAvailability.effective(.favorites, offered: true) == .favorites)
        #expect(FavoritesAvailability.effective(.discover, offered: false) == .discover)
        #expect(!FavoritesAvailability.heroModes(offered: false).contains(.favorites))
        #expect(FavoritesAvailability.heroModes(offered: true) == HomeHeroMode.allCases)

        func mode(_ sources: [HomeSource]) -> HomeHeroMode {
            let model = HomeViewModel(
                libraryService: HomeSourceRowTests.RecordingLibrary(),
                imageService: ArtworkService(baseURLProvider: { URL(string: "http://a.lan") }),
                userID: "u", serverID: "hero-\(UUID().uuidString)", sources: sources)
            HomeHeroMode.setStored(.favorites, scope: model.homeScope)
            return model.currentHeroSelection.mode
        }
        #expect(mode([source("a", favorites: false)]) == .recentlyAdded)
        #expect(mode([source("a", favorites: true)]) == .favorites)
    }

    @Test func theFilterMenuDropsFavoritesWithoutThem() {
        #expect(FavoritesAvailability.stateFilters(offered: true) == LibraryStateFilter.allCases)
        #expect(FavoritesAvailability.stateFilters(offered: false) == [.continueWatching])
    }
}

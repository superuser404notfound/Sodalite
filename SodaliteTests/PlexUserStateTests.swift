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
        try await backend.items.setRating(userID: "u", itemID: "5", rating: 7.5)
        try await backend.items.setRating(userID: "u", itemID: "5", rating: 8)
        try await backend.items.setRating(userID: "u", itemID: "5", rating: nil)
        let sent = stub.sent
        #expect(sent.allSatisfy { $0.route == "PUT /:/rate" })
        #expect(sent.map { value("rating", in: $0) } == ["7.5", "8", "-1"])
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
        ]
        func plan(_ sources: [HomeSource]) -> [String] {
            let model = HomeViewModel(
                libraryService: HomeSourceRowTests.RecordingLibrary(),
                imageService: ArtworkService(baseURLProvider: { URL(string: "http://a.lan") }),
                userID: "u", serverID: "a-\(UUID().uuidString)", sources: sources)
            return model.plannedRows(from: configs).map(\.id)
        }
        #expect(plan([source("a", favorites: true)]) == ["favorites", "favoriteEpisodes", "allMovies"])
        #expect(plan([source("a", favorites: false)]) == ["allMovies"])
    }
}

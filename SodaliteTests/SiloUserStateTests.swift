import Foundation
import Testing
@testable import Sodalite

/// The viewer's own writes on Silo: favorite, watched, rating, resume position, and dropping a
/// show from Next Up.
@Suite("Silo user state", .serialized)
@MainActor
struct SiloUserStateTests {
    typealias RecordingHTTP = SiloCatalogServiceTests.RecordingHTTP

    private func backend() -> (SiloBackend, RecordingHTTP) {
        let http = RecordingHTTP { _ in (204, "") }
        let client = SiloClient(httpClient: http, deviceID: "device-1")
        client.baseURL = URL(string: "https://silo.example.com")!
        client.accessToken = "access"
        client.profileID = "p1"
        return (SiloBackend(client: client, serverID: "s"), http)
    }

    @Test func favoriteAndWatchedGoToTheirRoutes() async throws {
        let (backend, http) = backend()
        try await backend.items.setFavorite(userID: "p1", itemID: "movie:heat-1995", isFavorite: true)
        try await backend.items.setFavorite(userID: "p1", itemID: "movie:heat-1995", isFavorite: false)
        try await backend.items.setPlayed(userID: "p1", itemID: "series:x", isPlayed: true)
        try await backend.items.setPlayed(userID: "p1", itemID: "series:x", isPlayed: false)
        try await backend.items.clearPlaybackPosition(userID: "p1", itemID: "episode-1")
        #expect(http.sent.map { "\($0.method) \($0.path)" } == [
            "PUT /api/v2/favorites/movie:heat-1995",
            "DELETE /api/v2/favorites/movie:heat-1995",
            "POST /api/v2/watched/series:x",
            "DELETE /api/v2/watched/series:x",
            "DELETE /api/v2/progress/episode-1/position",
        ])
        #expect(http.sent.allSatisfy { $0.body == nil && $0.query.isEmpty })
    }

    /// Silo takes whole stars 1 to 10; the Domain's 0 to 10 rounds, a tiny rating is still one, and
    /// nothing or zero clears it.
    @Test func ratingRoundsAndClamps() async throws {
        let (backend, http) = backend()
        for rating in [7.4, 0.3, 0, nil, 10.6, 9.5] as [Double?] {
            try await backend.items.setRating(userID: "p1", itemID: "movie:heat-1995", rating: rating)
        }
        #expect(http.sent.map(\.method) == ["PUT", "PUT", "DELETE", "DELETE", "PUT", "PUT"])
        #expect(http.sent.allSatisfy { $0.path == "/api/v2/ratings/movie:heat-1995" })
        #expect(http.sent.map { $0.body?["rating"] as? String } == ["7", "1", nil, nil, "10", "10"])
    }

    @Test func dropShowDismissesNextUp() async throws {
        let (backend, http) = backend()
        try await backend.library.setSeriesDropped(seriesID: "series:severance", dropped: true)
        try await backend.library.setSeriesDropped(seriesID: "series:severance", dropped: false)
        #expect(http.sent.map { "\($0.method) \($0.path)" } == [
            "PUT /api/v2/home/dismissals/next_up/series:severance",
            "DELETE /api/v2/home/dismissals/next_up/series:severance",
        ])
        #expect(http.sent.first?.body?["series_id"] as? String == "series:severance")
        #expect(http.sent.last?.body == nil)
    }

    /// Jellyfin has no server-side drop; the list stays on the device and nothing goes out.
    @Test func jellyfinDropSendsNothing() async throws {
        let recorder = ReportBodyRecorder()
        let client = JellyfinClient(httpClient: recorder)
        client.baseURL = URL(string: "https://jf.example.com")!
        let backend = JellyfinBackend(client: client)
        try await backend.library.setSeriesDropped(seriesID: "abc", dropped: true)
        try await backend.library.setSeriesDropped(seriesID: "abc", dropped: false)
        #expect(recorder.sent.isEmpty)
    }

    /// Home's library service for the active session forwards the drop instead of taking the
    /// protocol's do-nothing default.
    @Test func activeLibraryForwardsTheDrop() async throws {
        let (backend, http) = backend()
        let active = ActiveLibraryBackend { backend.library }
        try await active.setSeriesDropped(seriesID: "series:severance", dropped: true)
        #expect(http.sent.map(\.path) == ["/api/v2/home/dismissals/next_up/series:severance"])
    }

    /// Silo undrops on a watch only with its PostgreSQL store (`dropped-shows.md`), so playing a
    /// dropped show again sends the undo too. Once, and only for a show that was dropped.
    @Test func rewatchingADroppedShowUndropsOnSilo() async throws {
        let (backend, http) = backend()
        let scope = "test-drop-\(UUID().uuidString)"
        let episode = MediaItem(id: "ep-1", name: "Episode 1", kind: .episode, seriesName: "Severance",
                                seriesId: "series:severance", serverID: "silo-1")
        DroppedSeriesStore.drop(episode, fallbackServerID: "silo-1", scope: scope)

        await SeriesDropSync.watchedAgain(seriesID: "series:severance", serverID: "silo-1", scope: scope) { _ in backend.library }?.value
        #expect(http.sent.map { "\($0.method) \($0.path)" } == ["DELETE /api/v2/home/dismissals/next_up/series:severance"])
        #expect(DroppedSeriesStore.load(scope: scope).isEmpty)

        // The next episode of the same session finds nothing to restore and sends nothing.
        await SeriesDropSync.watchedAgain(seriesID: "series:severance", serverID: "silo-1", scope: scope) { _ in backend.library }?.value
        #expect(http.sent.count == 1)

        // Jellyfin keeps its list on the device only.
        let recorder = ReportBodyRecorder()
        let client = JellyfinClient(httpClient: recorder)
        client.baseURL = URL(string: "https://jf.example.com")!
        let jellyfin = JellyfinBackend(client: client)
        DroppedSeriesStore.drop(episode, fallbackServerID: "silo-1", scope: scope)
        await SeriesDropSync.watchedAgain(seriesID: "series:severance", serverID: "silo-1", scope: scope) { _ in jellyfin.library }?.value
        #expect(recorder.sent.isEmpty)
        #expect(DroppedSeriesStore.load(scope: scope).isEmpty)
    }
}

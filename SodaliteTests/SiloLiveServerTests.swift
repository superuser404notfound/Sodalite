import Foundation
import Testing
@testable import Sodalite

nonisolated struct SiloLiveConfig: Sendable {
    let url: URL
    let user: String
    let password: String

    static var current: SiloLiveConfig? {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["SODALITE_SILO_URL"], let url = URL(string: raw),
              let user = env["SODALITE_SILO_USER"] else { return nil }
        return SiloLiveConfig(url: url, user: user, password: env["SODALITE_SILO_PASSWORD"] ?? "")
    }
}

/// The real services against a real Silo's Jellyfin port (Sodalite#51). Off unless a server is
/// named, so CI and a plain test run skip it. Needs a Silo with at least one movie that has a studio,
/// one series with episodes, and an account:
///
///     TEST_RUNNER_SODALITE_SILO_URL=http://127.0.0.1:8096 \
///     TEST_RUNNER_SODALITE_SILO_USER=admin TEST_RUNNER_SODALITE_SILO_PASSWORD=… \
///     xcodebuild test … -only-testing:SodaliteTests/SiloLiveServerTests
///
/// It writes to that server: it marks episodes played and unplayed and sets a resume position.
@Suite("Silo live server", .serialized, .enabled(if: SiloLiveConfig.current != nil))
@MainActor
struct SiloLiveServerTests {
    static var config: SiloLiveConfig? { SiloLiveConfig.current }

    private func signedIn() async throws -> (client: JellyfinClient, userID: String) {
        let config = try #require(Self.config)
        let client = JellyfinClient()
        client.baseURL = config.url
        client.serverKind = .silo
        let auth = try await JellyfinAuthService(client: client).login(username: config.user, password: config.password)
        client.accessToken = auth.accessToken
        return (client, auth.user.id)
    }

    @Test("discovery recognises the server as Silo")
    func discovery() async throws {
        let config = try #require(Self.config)
        guard case .success(_, let info) = await ServerDiscoveryService().discoverServer(input: config.url.absoluteString) else {
            Issue.record("discovery failed"); return
        }
        #expect(info.kind == .silo)
    }

    @Test("a studio tile lists that studio's titles only")
    func studioTile() async throws {
        let (client, userID) = try await signedIn()
        let library = JellyfinLibraryService(client: client)
        var all = ItemQuery(fields: "Studios")
        all.includeItemTypes = [.movie]
        let movies = try await library.getItems(userID: userID, query: all).items
        let named = movies.compactMap { movie in movie.studios?.first.map(\.name) }
        let studio = try #require(named.first)
        var tile = all
        tile.studioNames = [studio]
        let filtered = try await library.getItems(userID: userID, query: tile).items
        #expect(!filtered.isEmpty)
        #expect(filtered.allSatisfy { StudioFilterCheck.matches($0, studioNames: [studio]) })
        #expect(filtered.count < movies.count || movies.allSatisfy { StudioFilterCheck.matches($0, studioNames: [studio]) })

        tile.studioNames = ["No Such Studio \(UUID().uuidString)"]
        #expect(try await library.getItems(userID: userID, query: tile).items.isEmpty)
    }

    @Test("watched lists come back newest play first, the series page resumes the episode in progress")
    func watchedOrderAndSeriesNextUp() async throws {
        let (client, userID) = try await signedIn()
        let library = JellyfinLibraryService(client: client)
        let items = JellyfinItemService(client: client)
        var query = ItemQuery(fields: "")
        query.includeItemTypes = [.episode]
        query.sortBy = "SortName"
        let all = try await library.getItems(userID: userID, query: query).items
        let series = try #require(all.first?.seriesId)
        let episodes = all.filter { $0.seriesId == series }
        #expect(episodes.count >= 3)
        for episode in episodes {
            try await client.request(endpoint: JellyfinEndpoint.unmarkPlayed(userID: userID, itemID: episode.id))
        }
        // Played in an order that differs from the order they were added.
        try await client.request(endpoint: JellyfinEndpoint.markPlayed(userID: userID, itemID: episodes[1].id))
        try await Task.sleep(for: .milliseconds(1100))
        try await client.request(endpoint: JellyfinEndpoint.markPlayed(userID: userID, itemID: episodes[0].id))

        var recent = ItemQuery(fields: "")
        recent.includeItemTypes = [.episode]
        recent.filters = ["IsPlayed"]
        recent.sortBy = "DatePlayed"
        recent.sortOrder = "Descending"
        recent.limit = 2
        let watched = try await library.getItems(userID: userID, query: recent).items
        #expect(watched.map(\.id) == [episodes[0].id, episodes[1].id])

        try await items.updateUserData(itemID: episodes[2].id, userID: userID, positionTicks: 300_000_000, played: false, lastPlayed: .now)
        let page = try await library.getNextUp(userID: userID, seriesID: series, limit: 1).items
        #expect(page.first?.id == episodes[2].id)

        for episode in episodes {
            try await client.request(endpoint: JellyfinEndpoint.unmarkPlayed(userID: userID, itemID: episode.id))
        }
    }

    @Test("the filter menu carries Silo's support and studio ids")
    func facets() async throws {
        let (client, userID) = try await signedIn()
        let library = JellyfinLibraryService(client: client)
        let movies = try #require(try await library.getLibraries(userID: userID).first { $0.collectionType == "movies" })
        let facets = try await library.getFilterFacets(
            userID: userID, scope: FacetScope(parentID: movies.id, includeItemTypes: [.movie]))
        #expect(facets.support == .silo)
        #expect(!facets.studioIDs.isEmpty)
    }

    @Test("a text subtitle loads as a sidecar after PlaybackInfo, skip markers arrive")
    func playbackExtras() async throws {
        let (client, userID) = try await signedIn()
        var query = ItemQuery(fields: "")
        query.includeItemTypes = [.movie]
        let movie = try #require(try await JellyfinLibraryService(client: client).getItems(userID: userID, query: query).items.first)
        let playback = JellyfinPlaybackService(client: client)
        let info = try await playback.getPlaybackInfo(itemID: movie.id, userID: userID, profile: DirectPlayProfile.current())
        let source = try #require(info.mediaSources.first)
        if let subtitle = source.mediaStreams?.first(where: { $0.type == .subtitle && !PlayerViewModel.isBitmapSubtitle($0) }) {
            let url = try #require(playback.buildSubtitleURL(
                itemID: movie.id, mediaSourceID: source.id, streamIndex: subtitle.index, format: subtitle.codec ?? "srt"))
            let (data, response) = try await URLSession.shared.data(from: url)
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
            #expect(!data.isEmpty)
        }

        var episodes = ItemQuery(fields: "")
        episodes.includeItemTypes = [.episode]
        let episode = try #require(try await JellyfinLibraryService(client: client).getItems(userID: userID, query: episodes).items.first)
        let segments = try await playback.getEpisodeSegments(itemID: episode.id)
        if let intro = segments.intro { #expect(intro.endTicks > intro.startTicks) }
    }
}

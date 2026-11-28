import Foundation
import Testing
@testable import Sodalite

nonisolated struct EmbyLiveConfig: Sendable {
    let url: URL
    let user: String
    let password: String

    static var current: EmbyLiveConfig? {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["SODALITE_EMBY_URL"], let url = URL(string: raw),
              let user = env["SODALITE_EMBY_USER"] else { return nil }
        return EmbyLiveConfig(url: url, user: user, password: env["SODALITE_EMBY_PASSWORD"] ?? "")
    }
}

/// The real services against a real Emby (Sodalite#51). Off unless a server is named, so CI and a
/// plain test run skip it. To run it against a local Emby with at least one movie, one series and
/// an admin account:
///
///     TEST_RUNNER_SODALITE_EMBY_URL=http://127.0.0.1:8096 \
///     TEST_RUNNER_SODALITE_EMBY_USER=admin TEST_RUNNER_SODALITE_EMBY_PASSWORD=… \
///     xcodebuild test … -only-testing:SodaliteTests/EmbyLiveServerTests
///
/// It writes to that server: it marks an episode played, sets and clears a resume position, and
/// sends playback reports.
@Suite("Emby live server", .serialized, .enabled(if: EmbyLiveConfig.current != nil))
@MainActor
struct EmbyLiveServerTests {
    static var config: EmbyLiveConfig? { EmbyLiveConfig.current }

    private func signedIn() async throws -> (client: JellyfinClient, userID: String) {
        let config = try #require(Self.config)
        let client = JellyfinClient()
        client.baseURL = config.url
        client.serverKind = .emby
        let auth = try await JellyfinAuthService(client: client).login(username: config.user, password: config.password)
        client.accessToken = auth.accessToken
        return (client, auth.user.id)
    }

    @Test("discovery recognises the server as Emby")
    func discovery() async throws {
        let config = try #require(Self.config)
        guard case .success(_, let info) = await ServerDiscoveryService().discoverServer(input: config.url.absoluteString) else {
            Issue.record("discovery failed"); return
        }
        #expect(info.kind == .emby)
    }

    @Test("the profile resolves without /Users/Me, and an unknown id counts as gone")
    func users() async throws {
        let (client, userID) = try await signedIn()
        let auth = JellyfinAuthService(client: client)
        #expect(try await auth.getCurrentUser(userID: userID).id == userID)
        let present = try await auth.getAllUserIDs(candidateIDs: [userID, "0123456789abcdef0123456789abcdef"])
        #expect(present == [userID])
    }

    @Test("list rows carry the year and the date Emby holds back unasked")
    func listRows() async throws {
        let (client, userID) = try await signedIn()
        var query = ItemQuery(fields: JellyfinEndpoint.homeRowFields)
        query.includeItemTypes = [.movie]
        let movies = try await JellyfinLibraryService(client: client).getItems(userID: userID, query: query).items
        #expect(!movies.isEmpty)
        #expect(movies.contains { $0.productionYear != nil })
        #expect(movies.allSatisfy { $0.dateCreated != nil })
    }

    @Test("Next Up lists the next episode of a series just watched, Resume what is in progress")
    func nextUpAndResume() async throws {
        let (client, userID) = try await signedIn()
        let library = JellyfinLibraryService(client: client)
        let items = JellyfinItemService(client: client)
        var query = ItemQuery(fields: "")
        query.includeItemTypes = [.episode]
        query.sortBy = "SortName"
        let all = try await library.getItems(userID: userID, query: query).items
        let first = try #require(all.first)
        let series = try #require(first.seriesId)
        let episodes = all.filter { $0.seriesId == series }
        let second = try #require(episodes.dropFirst().first)
        // Emby's per-series answer follows the latest activity in the series, so start clean.
        for episode in episodes {
            try await client.request(endpoint: JellyfinEndpoint.unmarkPlayed(userID: userID, itemID: episode.id))
            try await items.clearPlaybackPosition(userID: userID, itemID: episode.id)
        }
        try await client.request(endpoint: JellyfinEndpoint.markPlayed(userID: userID, itemID: first.id))

        let nextUp = try await library.getNextUp(userID: userID, seriesID: nil, limit: 10, rewatching: false).items
        #expect(nextUp.contains { $0.id == second.id })

        try await items.updateUserData(itemID: second.id, userID: userID, positionTicks: 250_000_000, played: false, lastPlayed: .now)
        let resume = try await library.getResumeItems(userID: userID, mediaType: "Video", limit: 20).items
        #expect(resume.contains { $0.id == second.id })
        #expect(resume.allSatisfy { ($0.userData?.playbackPositionTicks ?? 0) > 0 })
        let afterResume = try await library.getNextUp(userID: userID, seriesID: nil, limit: 10, rewatching: false).items
        #expect(!afterResume.contains { $0.id == second.id })

        try await items.clearPlaybackPosition(userID: userID, itemID: second.id)
    }

    @Test("a position write keeps played and favorite")
    func userDataWrite() async throws {
        let (client, userID) = try await signedIn()
        var query = ItemQuery(fields: "")
        query.includeItemTypes = [.movie]
        let movie = try #require(try await JellyfinLibraryService(client: client).getItems(userID: userID, query: query).items.first)
        try await client.request(endpoint: JellyfinEndpoint.markFavorite(userID: userID, itemID: movie.id))
        let items = JellyfinItemService(client: client)
        try await items.updateUserData(itemID: movie.id, userID: userID, positionTicks: 300_000_000, played: false, lastPlayed: .now)
        let data = try await items.userData(itemID: movie.id, userID: userID)
        #expect(data.isFavorite == true)
        #expect(data.playbackPositionTicks == 300_000_000)
        try await items.clearPlaybackPosition(userID: userID, itemID: movie.id)
        #expect(try await items.userData(itemID: movie.id, userID: userID).isFavorite == true)
        try await client.request(endpoint: JellyfinEndpoint.unmarkFavorite(userID: userID, itemID: movie.id))
    }

    @Test("the filter menu fills from Emby's facet routes")
    func facets() async throws {
        let (client, userID) = try await signedIn()
        let libraries = try await JellyfinLibraryService(client: client).getLibraries(userID: userID)
        let movies = try #require(libraries.first { $0.collectionType == "movies" })
        let facets = try await JellyfinLibraryService(client: client).getFilterFacets(
            userID: userID, scope: FacetScope(parentID: movies.id, includeItemTypes: [.movie]))
        #expect(!facets.audioLanguages.isEmpty)
        #expect(!facets.years.isEmpty)
    }

    @Test("PlaybackInfo with Sodalite's device profile offers direct play, reports go through")
    func playback() async throws {
        let (client, userID) = try await signedIn()
        var query = ItemQuery(fields: "")
        query.includeItemTypes = [.movie]
        let movie = try #require(try await JellyfinLibraryService(client: client).getItems(userID: userID, query: query).items.first)
        let playback = JellyfinPlaybackService(client: client)
        let info = try await playback.getPlaybackInfo(itemID: movie.id, userID: userID, profile: DirectPlayProfile.current())
        let source = try #require(info.mediaSources.first)
        #expect(source.supportsDirectPlay == true || source.transcodingUrl != nil)

        let url = try #require(playback.buildStreamURL(itemID: movie.id, mediaSourceID: source.id, container: source.container, isStatic: true))
        var request = URLRequest(url: url)
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } == true)
        #expect(!data.isEmpty)

        // No play session on purpose: this is the path music and the offline handback take.
        try await playback.reportPlaybackStart(PlaybackStartReport(
            itemId: movie.id, mediaSourceId: source.id, playSessionId: nil, positionTicks: 0,
            canSeek: true, playMethod: .directPlay, audioStreamIndex: nil, subtitleStreamIndex: nil))
        try await playback.reportPlaybackProgress(PlaybackProgressReport(
            itemId: movie.id, mediaSourceId: source.id, playSessionId: nil, positionTicks: 100_000_000,
            isPaused: false, canSeek: true, playMethod: .directPlay, audioStreamIndex: nil, subtitleStreamIndex: nil))
        try await playback.reportPlaybackStopped(PlaybackStopReport(
            itemId: movie.id, mediaSourceId: source.id, playSessionId: nil, positionTicks: 100_000_000, liveStreamId: nil))
        try await JellyfinItemService(client: client).clearPlaybackPosition(userID: userID, itemID: movie.id)
    }

    @Test("a request for skip segments answers, with or without markers")
    func segments() async throws {
        let (client, userID) = try await signedIn()
        var query = ItemQuery(fields: "")
        query.includeItemTypes = [.episode]
        let episode = try #require(try await JellyfinLibraryService(client: client).getItems(userID: userID, query: query).items.first)
        let segments = try await JellyfinPlaybackService(client: client).getEpisodeSegments(itemID: episode.id)
        if let intro = segments.intro { #expect(intro.endTicks > intro.startTicks) }
    }
}

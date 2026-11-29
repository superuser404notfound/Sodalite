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
        var query = MediaQuery(fields: .row)
        query.kinds = [.movie]
        let movies = try await JellyfinLibraryService(client: client).getItems(userID: userID, query: query).items
        #expect(!movies.isEmpty)
        #expect(movies.contains { $0.productionYear != nil })
        #expect(movies.allSatisfy { $0.added != nil })
    }

    @Test("Next Up lists the next episode of a series just watched, Resume what is in progress")
    func nextUpAndResume() async throws {
        let (client, userID) = try await signedIn()
        let library = JellyfinLibraryService(client: client)
        let items = JellyfinItemService(client: client)
        var query = MediaQuery(fields: .minimal)
        query.kinds = [.episode]
        query.sort = [.title]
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

        try await items.updateUserData(itemID: second.id, userID: userID, position: Duration(jellyfinTicks: 250_000_000), played: false, lastPlayed: .now)
        let resume = try await library.getResumeItems(userID: userID, mediaType: "Video", limit: 20).items
        #expect(resume.contains { $0.id == second.id })
        #expect(resume.allSatisfy { ($0.userState?.position ?? .zero) > .zero })
        let afterResume = try await library.getNextUp(userID: userID, seriesID: nil, limit: 10, rewatching: false).items
        #expect(!afterResume.contains { $0.id == second.id })

        try await items.clearPlaybackPosition(userID: userID, itemID: second.id)
    }

    @Test("a position write keeps played and favorite")
    func userDataWrite() async throws {
        let (client, userID) = try await signedIn()
        var query = MediaQuery(fields: .minimal)
        query.kinds = [.movie]
        let movie = try #require(try await JellyfinLibraryService(client: client).getItems(userID: userID, query: query).items.first)
        try await client.request(endpoint: JellyfinEndpoint.markFavorite(userID: userID, itemID: movie.id))
        let items = JellyfinItemService(client: client)
        try await items.updateUserData(itemID: movie.id, userID: userID, position: Duration(jellyfinTicks: 300_000_000), played: false, lastPlayed: .now)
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
            userID: userID, query: MediaQuery(parent: movies.id, kinds: [.movie], fields: .minimal))
        #expect(!facets.audioLanguages.isEmpty)
        #expect(!facets.years.isEmpty)
    }

    @Test("PlaybackInfo with Sodalite's device profile offers direct play, reports go through")
    func playback() async throws {
        let (client, userID) = try await signedIn()
        var query = MediaQuery(fields: .minimal)
        query.kinds = [.movie]
        let movie = try #require(try await JellyfinLibraryService(client: client).getItems(userID: userID, query: query).items.first)
        let playback = JellyfinPlaybackService(client: client)
        let info = try await playback.offer(PlaybackRequest(itemID: movie.id, userID: userID, capabilities: .aetherEngine(), purpose: .stream))
        let source = try #require(info.sources.first)
        #expect(playback.route(for: source)?.method == .directPlay || source.transcodeDelivery != nil)

        let url = try #require(playback.streamURL(itemID: movie.id, versionID: source.id, container: source.version.container, isStatic: true))
        var request = URLRequest(url: url)
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } == true)
        #expect(!data.isEmpty)

        // No play session on purpose: this is the path music and the offline handback take.
        let session = PlaybackSession(itemID: movie.id, versionID: source.id, handle: nil) { playback }
        try await session.start(at: .zero, method: .directPlay)
        try await session.progress(at: .seconds(10), isPaused: false, method: .directPlay)
        try await session.stop(at: .seconds(10), method: .directPlay, liveTuner: nil)
        try await JellyfinItemService(client: client).clearPlaybackPosition(userID: userID, itemID: movie.id)
    }

    @Test("a request for skip segments answers, with or without markers")
    func segments() async throws {
        let (client, userID) = try await signedIn()
        var query = MediaQuery(fields: .minimal)
        query.kinds = [.episode]
        let episode = try #require(try await JellyfinLibraryService(client: client).getItems(userID: userID, query: query).items.first)
        let segments = try await JellyfinPlaybackService(client: client).getEpisodeSegments(itemID: episode.id)
        if let intro = segments.intro { #expect(intro.upperBound > intro.lowerBound) }
    }

    // Measured on Emby 4.10.2. Items carry no Trickplay field even when the detail asks for it, and
    // the tile route answers 404. Emby's own scrub thumbnails are a BIF file
    // (`/Videos/{id}/index.bif`), which the app does not read. Hence `serverTrickplay` off.
    @Test("Emby has no Jellyfin trickplay, the detail carries none and the tile route is missing")
    func embyTrickplayAnswer() async throws {
        let (client, userID) = try await signedIn()
        var query = MediaQuery(fields: .minimal)
        query.kinds = [.episode]
        let episode = try #require(try await JellyfinLibraryService(client: client).getItems(userID: userID, query: query).items.first)
        let detail = try await JellyfinItemService(client: client).getItemDetail(userID: userID, itemID: episode.id)
        #expect(detail.trickplay?.values.allSatisfy(\.isEmpty) ?? true)

        let url = try #require(JellyfinPlaybackService(client: client).trickplayTileURL(itemID: episode.id, width: 320, tileIndex: 0))
        let (_, response) = try await URLSession.shared.data(from: url)
        #expect((response as? HTTPURLResponse)?.statusCode == 404)
        #expect(JellyfinCapabilities.for(.emby).serverTrickplay == false)
    }

    // Measured on Emby 4.10.2, `MarkerType` knows Chapter, IntroStart, IntroEnd and CreditsStart, and
    // nothing for a recap or a commercial. Credits feed the next-episode card, not a skip button, so
    // the only skip kind is the intro. The local server's "Test Show S01E01" carries all three markers.
    @Test("Emby's markers are intro and credits only, so the skip kinds are the intro alone")
    func embySegmentKinds() async throws {
        let (client, userID) = try await signedIn()
        var query = MediaQuery(fields: .minimal)
        query.kinds = [.episode]
        let episodes = try await JellyfinLibraryService(client: client).getItems(userID: userID, query: query).items
        var kinds: Set<String> = []
        var marked: (id: String, types: [String])?
        for episode in episodes {
            let response = try await client.request(
                endpoint: JellyfinEndpoint.embyItemChapters(itemID: episode.id),
                responseType: JellyfinItemsResponseDTO.self
            )
            let types = (response.items.first?.chapters ?? []).compactMap(\.markerType)
            kinds.formUnion(types)
            if marked == nil, types.contains("IntroStart") { marked = (episode.id, types) }
        }
        #expect(kinds.isSubset(of: ["Chapter", "IntroStart", "IntroEnd", "CreditsStart"]))

        let item = try #require(marked, "the server needs an episode with intro markers")
        let segments = try await JellyfinPlaybackService(client: client).getEpisodeSegments(itemID: item.id)
        #expect(segments.intro != nil)
        #expect(segments.recap == nil)
        #expect(segments.commercials.isEmpty)
        if item.types.contains("CreditsStart") { #expect(segments.credits != nil) }
        #expect(JellyfinCapabilities.for(.emby).skipSegments == [.intro])
    }
}

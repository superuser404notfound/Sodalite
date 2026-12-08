import Foundation
import Testing
@testable import Sodalite

/// The import against plex.tv and the local test server. Run with
///
///     TEST_RUNNER_SODALITE_PLEX_URL=http://127.0.0.1:32400
///     TEST_RUNNER_SODALITE_PLEX_TOKEN=… (account A, owns the test server)
///     TEST_RUNNER_SODALITE_PLEX_HOME_PIN=… (the Home user Kids' PIN)
///
/// Skipped without them. A fresh install identity per run, like `PlexAccountLiveTests`; no wrong PIN
/// is ever sent, so Kids never locks.
nonisolated enum PlexLiveServer {
    static var url: URL? {
        ProcessInfo.processInfo.environment["SODALITE_PLEX_URL"].flatMap { $0.isEmpty ? nil : URL(string: $0) }
    }
}

@Suite("Plex live server", .serialized,
       .enabled(if: PlexAccountLiveConfig.current != nil && PlexLiveServer.url != nil))
@MainActor
struct PlexLiveServerTests {

    private static let serverID = "c5b5b46d3741cb6dfd0e5aafcbbd95003b2fac6b"
    private static let ownerAccountID = "910126640"
    private static let kidsID = "910148789"

    private let config = PlexAccountLiveConfig.current!

    private func importedContainer() async throws -> DependencyContainer {
        let deviceID = "sodalite-live-" + UUID().uuidString
        let keyStore = PlexTestKeyStore()
        let container = DependencyContainer(keychainService: InMemoryKeychain(), httpClient: RecordingHTTPClient())
        container.plexAccountClientOverride = { PlexAccountClient(deviceID: deviceID, keyStore: keyStore) }
        let client = container.plexAccountClient()
        let token = PlexAccountToken(accountID: Self.ownerAccountID, token: config.ownerToken, expiresAt: nil)
        let servers = try await client.servers(token: token.token)
        let users = try await client.homeUsers(token: token.token)
        try await container.importPlexAccount(token: token, servers: servers, homeUsers: users)
        return container
    }

    /// `GET /library/sections` on the local server with a stored token, as the backend will send it.
    private func sectionCount(token: String) async throws -> Int {
        let url = try #require(PlexLiveServer.url).appendingPathComponent("library/sections")
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let container = object?["MediaContainer"] as? [String: Any]
        return (container?["Directory"] as? [Any])?.count ?? 0
    }

    /// The backend on the local server with the owner's token, as a session would build it.
    private func ownerBackend() -> PlexBackend {
        let client = PlexClient(deviceID: "sodalite-live-" + UUID().uuidString)
        client.baseURL = PlexLiveServer.url
        client.accessToken = config.ownerToken
        return PlexBackend(client: client, serverID: Self.serverID)
    }

    /// Every episode of the Shows library, two at a time: the totals agree, nothing repeats, and the
    /// last page ends the list.
    @Test func browsePagesToTheEnd() async throws {
        let backend = ownerBackend()
        let libraries = try await backend.library.getLibraries(userID: Self.ownerAccountID)
        #expect(libraries.map(\.type).sorted { "\($0)" < "\($1)" } == [.movies, .tvshows])
        let shows = try #require(libraries.first { $0.type == .tvshows })

        var seen: [String] = []
        var total: Int?
        var start = 0
        while true {
            let page = try await backend.library.getItems(userID: Self.ownerAccountID, query: MediaQuery(
                parent: shows.id, kinds: [.episode], sort: [.title], direction: .ascending,
                page: .offset(start: start, limit: 2), fields: .row))
            total = total ?? page.total
            #expect(page.total == total)
            seen += page.items.map(\.id)
            start += page.items.count
            if page.items.isEmpty || start >= (page.total ?? 0) { break }
        }
        #expect(total == 6)
        #expect(seen.count == 6)
        #expect(Set(seen).count == 6)

        // The rail: every title of Movies sorts under T.
        let movies = try #require(libraries.first { $0.type == .movies })
        let base = MediaQuery(parent: movies.id, kinds: [.movie], sort: [.title], direction: .ascending,
                              page: .first(200), fields: .row)
        let count = try #require(AlphabetIndex.countQuery(for: "U", base: base, descending: false))
        #expect(try await backend.library.getItems(userID: Self.ownerAccountID, query: count).total == 2)
    }

    /// Movie 1's detail carries its file, its tracks by stream id and its chapters.
    @Test func detailCarriesStreams() async throws {
        let backend = ownerBackend()
        let movie = try await backend.items.getItemDetail(userID: Self.ownerAccountID, itemID: "1")
        #expect(movie.kind == .movie)
        #expect(movie.runtime != nil)
        let version = try #require(movie.versions?.first)
        let tracks = try #require(version.tracks)
        #expect(tracks.contains { $0.kind == .video })
        #expect(tracks.filter { $0.kind == .audio }.map(\.language) == ["eng", "deu"])
        #expect(tracks.contains { $0.kind == .subtitle && $0.language == "eng" })
        #expect(movie.chapters?.isEmpty == false)

        let show = try await backend.items.getItemDetail(userID: Self.ownerAccountID, itemID: "3")
        #expect(show.externalIDs.tmdb == "95837")
        let seasons = try await backend.items.getSeasons(seriesID: "3", userID: Self.ownerAccountID)
        #expect(seasons.items.count == 2)
        let poster = try #require(movie.artwork.primary)
        let artwork = try #require(backend.artworkURL(poster, maxWidth: 300, maxHeight: nil))
        let (data, response) = try await URLSession.shared.data(from: artwork)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(data.count > 1000)
    }

    @Test func importSeesOwnedServer() async throws {
        let container = try await importedContainer()
        let record = try #require(container.listKnownServers().first { $0.id == Self.serverID })
        #expect(record.backend == .plex)
        #expect(record.owned == true)
        #expect(record.plexConnections?.isEmpty == false)

        let owner = try #require(container.listRememberedUsers(serverID: Self.serverID).first { $0.id == Self.ownerAccountID })
        #expect(owner.accountID == "plex:\(Self.ownerAccountID)")
        #expect(try await sectionCount(token: owner.token) == 2)

        // Kids has a Home PIN: listed, locked, no token until entered.
        let kids = try #require(container.listRememberedUsers(serverID: Self.serverID).first { $0.id == Self.kidsID })
        #expect(kids.asksServerPIN)
        #expect(kids.token.isEmpty)
    }

    /// Kids entered with the right PIN gets its own server token, which sees only what was shared
    /// with Kids (Movies).
    @Test(.enabled(if: PlexAccountLiveConfig.current?.homePIN != nil))
    func kidsEnteredWithPINSeesOnlyItsShare() async throws {
        let container = try await importedContainer()
        let server = try #require(container.listKnownServers().first { $0.id == Self.serverID })
        let pin = try #require(config.homePIN)
        #expect(await container.unlockPlexProfile(Self.kidsID, server: server, pin: pin) == .unlocked)
        let kids = try #require(container.listRememberedUsers(serverID: Self.serverID).first { $0.id == Self.kidsID })
        #expect(!kids.token.isEmpty)
        #expect(try await sectionCount(token: kids.token) == 1)
    }

    // MARK: User state

    private func userState(_ backend: PlexBackend, _ id: String) async throws -> (offset: Int?, count: Int?, rating: Double?) {
        let data = try await backend.client.sendData(PlexRequest("/library/metadata/\(id)"))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let container = object?["MediaContainer"] as? [String: Any]
        let item = (container?["Metadata"] as? [[String: Any]])?.first
        return (item?["viewOffset"] as? Int, item?["viewCount"] as? Int, item?["userRating"] as? Double)
    }

    /// Played, unplayed and the rating on an unwatched episode, put back at the end.
    @Test func playedAndRatingRoundTrip() async throws {
        let backend = ownerBackend()
        let id = "6"
        try await backend.items.setPlayed(userID: Self.ownerAccountID, itemID: id, isPlayed: true)
        #expect(try await userState(backend, id).count == 1)
        try await backend.items.setPlayed(userID: Self.ownerAccountID, itemID: id, isPlayed: false)
        #expect(try await userState(backend, id).count == nil)
        try await backend.items.setRating(userID: Self.ownerAccountID, itemID: id, rating: 8)
        #expect(try await userState(backend, id).rating == 8)
        try await backend.items.setRating(userID: Self.ownerAccountID, itemID: id, rating: nil)
        #expect(try await userState(backend, id).rating == nil)
    }

    /// Movie 1 resumes at 65 s (the server ignores a progress write under 60 s): clearing drops the
    /// offset, and a watched episode keeps its mark. Both are put back.
    @Test func clearPositionResetsViewOffset() async throws {
        let backend = ownerBackend()
        let movie = "1", watched = "5"
        func progress(_ id: String, ms: Int) async throws {
            try await backend.client.send(PlexRequest(.put, "/:/progress", query: [
                URLQueryItem(name: "key", value: id), URLQueryItem(name: "identifier", value: PlexUserStateEncoding.identifier),
                URLQueryItem(name: "time", value: String(ms)), URLQueryItem(name: "state", value: "stopped"),
            ]))
        }
        try await progress(movie, ms: 65_000)
        try await progress(watched, ms: 70_000)
        #expect(try await userState(backend, movie).offset == 65_000)
        #expect(try await userState(backend, watched).offset == 70_000)

        try await backend.items.clearPlaybackPosition(userID: Self.ownerAccountID, itemID: movie)
        try await backend.items.clearPlaybackPosition(userID: Self.ownerAccountID, itemID: watched)
        #expect(try await userState(backend, movie).offset == nil)
        let episode = try await userState(backend, watched)
        #expect(episode.offset == nil)
        #expect((episode.count ?? 0) > 0)

        try await progress(movie, ms: 65_000)
    }

    // MARK: Playback

    /// Movie 2 (clean): the offer, the part's file answering a range on the direct-play URL, a start,
    /// progress at 40 s and past the 60 s the server needs before it keeps a resume point, the stop.
    /// The movie then shows in Continue Watching at the stop's position, and is cleared again.
    @Test func directPlayReportsProgress() async throws {
        let backend = ownerBackend()
        let movie = "2"
        #expect(try await userState(backend, movie).offset == nil, "movie 2 must start clean")

        let offer = try await backend.playback.offer(PlaybackRequest(
            itemID: movie, userID: Self.ownerAccountID, capabilities: .aetherEngine(), purpose: .stream))
        let source = try #require(offer.sources.first)
        let route = try await backend.playback.openRoute(for: source, options: RouteOpenOptions(
            startPosition: nil, audioTrack: nil, subtitleTrack: nil, quality: .original))
        #expect(route.method == .directPlay)
        var range = URLRequest(url: route.url)
        range.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        let (bytes, response) = try await URLSession.shared.data(for: range)
        #expect((response as? HTTPURLResponse)?.statusCode == 206)
        #expect(bytes.count == 1024)

        let session = PlaybackSession(itemID: movie, versionID: source.id, handle: route.session) { backend.playback }
            .pinned(to: backend.playback)
        do {
            try await session.start(at: .zero, method: route.method)
            try await session.progress(at: .seconds(40), isPaused: false, method: route.method)
            try await session.progress(at: .seconds(70), isPaused: false, method: route.method)
            try await session.stop(at: .seconds(72), method: route.method, liveTuner: nil)
            #expect(try await userState(backend, movie).offset == 72_000)
            let resume = try await backend.library.getResumeItems(userID: Self.ownerAccountID, mediaType: "Video", limit: 20)
            #expect(resume.items.contains { $0.id == movie && $0.userState?.position == .seconds(72) })
        } catch {
            try? await backend.items.clearPlaybackPosition(userID: Self.ownerAccountID, itemID: movie)
            throw error
        }
        try await backend.items.clearPlaybackPosition(userID: Self.ownerAccountID, itemID: movie)
        let after = try await userState(backend, movie)
        #expect(after.offset == nil)
        #expect(after.count == nil)
    }
}

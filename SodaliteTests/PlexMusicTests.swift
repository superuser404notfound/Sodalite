import Foundation
import Testing
@testable import Sodalite

/// Music on a Plex server: albums from every `artist` section, an album's tracks by disc and track,
/// a track played from its part's file, and its reports as `:/timeline` with `type=music` under the
/// profile the track started under.
@Suite("Plex music", .serialized)
@MainActor
struct PlexMusicTests {
    private static let lan = URL(string: "http://10.0.0.5:32400")!
    private static let server = PlexTestData.serverOne

    private nonisolated static func fixture(_ name: String) -> PlexTVStub.Answer {
        PlexTVStub.Answer(body: (try? ServerProbeBackendTests.fixture(name)) ?? Data())
    }

    private nonisolated static let empty = PlexTVStub.Answer(body: Data(#"{"MediaContainer":{"size":0}}"#.utf8))

    /// Movies (1), Shows (2) and Music (3), as the test server lists them.
    private nonisolated static func answers(sections: String = "plex-library-sections-music") -> @Sendable (PlexTVStub.Sent) -> PlexTVStub.Answer {
        { sent in
            switch sent.path {
            case "/library/sections": return fixture(sections)
            case "/library/sections/3/all":
                let type = sent.query.first { $0.name == "type" }?.value
                return type == "10" ? fixture("plex-music-tracks") : fixture("plex-music-albums")
            case "/library/metadata/20/children": return fixture("plex-music-album-children")
            case "/library/metadata/23": return fixture("plex-music-track-detail")
            case "/:/timeline": return fixture("plex-timeline-music")
            default: return empty
            }
        }
    }

    private func backend(stub: PlexTVStub = PlexTVStub(answers())) -> (PlexBackend, PlexTVStub) {
        let client = PlexClient(httpClient: stub, deviceID: "device-1")
        client.baseURL = Self.lan
        client.accessToken = "server-token"
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        gate.record(Self.lan, identity: .matches, epoch: gate.epoch)
        client.routeGate = gate
        return (PlexBackend(client: client, serverID: Self.server), stub)
    }

    private func backend(http: any HTTPClientProtocol) -> PlexBackend {
        let client = PlexClient(httpClient: http, deviceID: "device-1")
        client.baseURL = Self.lan
        client.accessToken = "server-token"
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        gate.record(Self.lan, identity: .matches, epoch: gate.epoch)
        client.routeGate = gate
        return PlexBackend(client: client, serverID: Self.server)
    }

    private func value(_ name: String, in sent: PlexTVStub.Sent) -> String? {
        sent.query.first { $0.name == name }?.value
    }

    private func music(_ backend: PlexBackend) throws -> MusicBackend {
        try #require(backend.music)
    }

    // MARK: Library

    @Test func albumsComeFromEveryMusicSection() async throws {
        let sections = """
        {"MediaContainer": {"Directory": [
          {"key": "1", "type": "movie", "title": "Movies"},
          {"key": "3", "type": "artist", "title": "Music"},
          {"key": "7", "type": "artist", "title": "Vinyl"}]}}
        """
        let stub = PlexTVStub { sent in
            switch sent.path {
            case "/library/sections": return PlexTVStub.Answer(body: Data(sections.utf8))
            case "/library/sections/3/all": return Self.fixture("plex-music-albums")
            case "/library/sections/7/all":
                return PlexTVStub.Answer(body: Data(#"""
                {"MediaContainer": {"Metadata": [
                  {"ratingKey": "90", "type": "album", "title": "Bright Room", "parentTitle": "Echo", "parentRatingKey": "89",
                   "thumb": "/library/metadata/90/thumb/1"}]}}
                """#.utf8))
            default: return Self.empty
            }
        }
        let (backend, _) = backend(stub: stub)
        let albums = try await music(backend).getAlbums(userID: "u")

        let asked = stub.sent.filter { $0.path.hasSuffix("/all") }
        #expect(asked.map(\.path).sorted() == ["/library/sections/3/all", "/library/sections/7/all"])
        #expect(asked.allSatisfy { value("type", in: $0) == "9" })
        #expect(!stub.sent.contains { $0.path.hasPrefix("/library/sections/1") }, "a movie section is never asked")
        #expect(albums.map(\.name) == ["Bright Room", "Calibration", "First Light"])
        #expect(albums.allSatisfy { $0.kind == .musicAlbum })
        let first = try #require(albums.first { $0.id == "20" })
        #expect(first.albumArtist == "Sine Wave Ensemble")
        #expect(first.productionYear == 2019)
        #expect(first.genres == ["Electronic"])
        #expect(first.artwork.primary == PlexArtworkResolver.ref("/library/metadata/20/thumb/1796727333"))
        let primary = try #require(first.artwork.primary)
        let cover = try #require(backend.artworkURL(primary, maxWidth: 300, maxHeight: nil))
        #expect(cover.absoluteString.contains("X-Plex-Token=server-token"))
    }

    @Test func songsSortByDiscThenTrack() async throws {
        let children = #"""
        {"MediaContainer": {"Metadata": [
          {"ratingKey": "33", "type": "track", "title": "B Side", "index": 1, "parentIndex": 2,
           "parentRatingKey": "30", "parentTitle": "Double", "grandparentTitle": "Duo", "parentThumb": "/library/metadata/30/thumb/1"},
          {"ratingKey": "32", "type": "track", "title": "Second", "index": 2, "parentIndex": 1,
           "parentRatingKey": "30", "parentTitle": "Double", "grandparentTitle": "Duo"},
          {"ratingKey": "35", "type": "track", "title": "Alpha", "parentIndex": 1,
           "parentRatingKey": "30", "parentTitle": "Double", "grandparentTitle": "Duo"},
          {"ratingKey": "31", "type": "track", "title": "Opener", "index": 1, "parentIndex": 1,
           "parentRatingKey": "30", "parentTitle": "Double", "grandparentTitle": "Duo", "originalTitle": "Duo feat. Guest"}]}}
        """#
        let stub = PlexTVStub { sent in
            sent.path == "/library/metadata/30/children" ? PlexTVStub.Answer(body: Data(children.utf8)) : Self.empty
        }
        let (backend, _) = backend(stub: stub)
        let songs = try await music(backend).getSongs(userID: "u", albumID: "30")

        #expect(stub.sent.map(\.route) == ["GET /library/metadata/30/children"])
        #expect(songs.map(\.id) == ["31", "32", "35", "33"])
        #expect(songs.allSatisfy { $0.kind == .audio })
        #expect(songs.allSatisfy { $0.albumId == "30" && $0.albumArtist == "Duo" })
        #expect(songs[0].artists == ["Duo feat. Guest"])
        #expect(songs[1].artists == ["Duo"])
        #expect(songs[0].indexNumber == 1 && songs[0].parentIndexNumber == 1)
        #expect(songs[3].parentIndexNumber == 2)
        #expect(songs[3].artwork.albumPrimary == PlexArtworkResolver.ref("/library/metadata/30/thumb/1"))

        // The captured album answers in track order already.
        let (real, _) = self.backend()
        let first = try await music(real).getSongs(userID: "u", albumID: "20")
        #expect(first.map(\.name) == ["Dawn Tone", "Morning Hum", "Noon Drone"])
        #expect(first.map(\.runtime) == [.seconds(20), .seconds(20), .seconds(20)])
    }

    @Test func allSongsAreCapped() async throws {
        let (backend, stub) = backend()
        let songs = try await music(backend).getAllSongs(userID: "u", limit: 2)
        let asked = try #require(stub.sent.first { $0.path == "/library/sections/3/all" })
        #expect(value("type", in: asked) == "10")
        #expect(songs.count <= 2)
        #expect(songs.count == 2)
        #expect(songs.allSatisfy { $0.kind == .audio })
        #expect(songs.map(\.name) == songs.map(\.name).sorted { $0.localizedCompare($1) == .orderedAscending })
    }

    @Test func hasMusicLibraryReadsSectionTypes() async throws {
        let (withMusic, _) = backend()
        #expect(try await music(withMusic).hasMusicLibrary(userID: "u"))
        let (without, _) = backend(stub: PlexTVStub(Self.answers(sections: "plex-library-sections")))
        #expect(try await music(without).hasMusicLibrary(userID: "u") == false)
    }

    @Test func friendSeesNoMusicTab() async throws {
        // The friend's share lists Movies and Shows only (measured: section 3 answers 403 for B).
        let (backend, stub) = backend(stub: PlexTVStub(Self.answers(sections: "plex-library-sections")))
        #expect(try await music(backend).hasMusicLibrary(userID: "friend") == false)
        #expect(try await music(backend).getAlbums(userID: "friend").isEmpty)
        #expect(!stub.sent.contains { $0.path.hasSuffix("/all") })
    }

    @Test func musicLibrariesAreListedLikeJellyfinsViews() async throws {
        let (backend, _) = backend()
        let libraries = try await backend.library.getLibraries(userID: "u")
        #expect(libraries.map(\.type) == [.movies, .tvshows, .music])
        #expect(libraries.last?.collectionType == "music")
        // My Media leaves music out for every backend, as for Jellyfin's music view.
        #expect(MyMediaLibraries.browsable(libraries).map(\.type) == [.movies, .tvshows])
        #expect(PlexCapabilities.value.music)
    }

    // MARK: Playback

    private func trackOffer(_ backend: PlexBackend) async throws -> PlaybackOffer {
        try await backend.playback.offer(PlaybackRequest(itemID: "23", userID: "u", capabilities: nil, purpose: .music))
    }

    @Test func trackStreamsFromItsPart() async throws {
        let (backend, stub) = backend()
        let offer = try await trackOffer(backend)
        let source = try #require(offer.sources.first)
        #expect(stub.sent.map(\.route) == ["GET /library/metadata/23"], "the offer sends one detail read and nothing else")
        #expect(offer.session != nil)
        let url = try #require(backend.playback.audioStreamURL(itemID: "23", versionID: source.id,
                                                                container: source.version.container))
        #expect(url.absoluteString
                == "http://10.0.0.5:32400/library/parts/17/1796727315/file.flac?X-Plex-Token=server-token&X-Plex-Client-Identifier=device-1")

        // The address has to prove itself again (a network change): no URL, no token.
        backend.client.routeGate?.reset()
        #expect(backend.playback.audioStreamURL(itemID: "23", versionID: source.id, container: source.version.container) == nil)
    }

    /// LTM-201 on the offer side: another profile is entered while the track's detail is read.
    @Test func aProfileSwitchDuringTheOfferOpensNoSession() async throws {
        let stub = PlexHookedStub(inner: PlexTVStub(Self.answers()), path: "/library/metadata/23")
        let backend = backend(http: stub)
        stub.hook = { backend.client.accessToken = "kids-token" }
        await #expect(throws: CancellationError.self) { _ = try await trackOffer(backend) }
        #expect(backend.playbackService.ledger.newest(itemID: "23") == nil)
    }

    /// A network change while the detail is read: no session and no stream URL, so the load says it
    /// could not start instead of ending as silently superseded.
    @Test func aGateResetDuringTheOfferOpensNoSessionWithoutCancelling() async throws {
        let stub = PlexHookedStub(inner: PlexTVStub(Self.answers()), path: "/library/metadata/23")
        let backend = backend(http: stub)
        stub.hook = { backend.client.routeGate?.reset() }
        let offer = try await trackOffer(backend)
        let source = try #require(offer.sources.first)
        #expect(offer.session == nil)
        #expect(backend.playbackService.ledger.newest(itemID: "23") == nil)
        #expect(backend.playback.audioStreamURL(itemID: "23", versionID: source.id, container: source.version.container) == nil)
    }

    @Test func albumsSortBySortTitleIgnoringCaseAndAccents() async throws {
        let albums = #"""
        {"MediaContainer": {"Metadata": [
          {"ratingKey": "1", "type": "album", "title": "The Zebra", "titleSort": "Zebra"},
          {"ratingKey": "2", "type": "album", "title": "émile"},
          {"ratingKey": "3", "type": "album", "title": "Echo"},
          {"ratingKey": "4", "type": "album", "title": "apple"}]}}
        """#
        let stub = PlexTVStub { sent in
            switch sent.path {
            case "/library/sections": return Self.fixture("plex-library-sections-music")
            case "/library/sections/3/all": return PlexTVStub.Answer(body: Data(albums.utf8))
            default: return Self.empty
            }
        }
        let (backend, _) = backend(stub: stub)
        let sorted = try await music(backend).getAlbums(userID: "u")
        #expect(sorted.map(\.id) == ["4", "3", "2", "1"])
    }

    @Test func aVideoOfferStillOpensNoSession() async throws {
        let (backend, _) = backend()
        let offer = try await backend.playback.offer(PlaybackRequest(itemID: "23", userID: "u", capabilities: nil, purpose: .stream))
        #expect(offer.session == nil)
    }

    @Test func musicReportIsATimelineOfTypeMusic() async throws {
        let (backend, stub) = backend()
        let offer = try await trackOffer(backend)
        let source = try #require(offer.sources.first)
        let handle = try #require(offer.session)
        let session = PlaybackSession(itemID: "23", versionID: source.id, handle: handle) { backend.playback }
        try await session.start(at: .zero, method: .directPlay)
        try await session.progress(at: .milliseconds(5_500), isPaused: false, method: .directPlay)
        try await session.stop(at: .seconds(12), method: .directPlay, liveTuner: nil)

        let reports = stub.sent.filter { $0.path == "/:/timeline" }
        #expect(reports.map { value("state", in: $0) } == ["playing", "playing", "stopped"])
        #expect(reports.map { value("time", in: $0) } == ["0", "5500", "12000"])
        #expect(reports.allSatisfy { value("type", in: $0) == "music" })
        #expect(reports.allSatisfy { value("ratingKey", in: $0) == "23" && value("duration", in: $0) == "20000" })
        #expect(reports.allSatisfy { $0.headers["X-Plex-Session-Identifier"] == handle.rawValue })
        #expect(!stub.sent.contains { $0.path.contains("/transcode/") }, "a track needs no transcoder and never pings")
    }

    @Test func musicReportStaysOnItsProfile() async throws {
        let (backend, stub) = backend()
        let offer = try await trackOffer(backend)
        let source = try #require(offer.sources.first)
        let session = PlaybackSession(itemID: "23", versionID: source.id, handle: offer.session) { backend.playback }
        try await session.start(at: .zero, method: .directPlay)

        // Another profile of the server is entered while the track plays.
        backend.client.accessToken = "kids-token"
        try? await session.stop(at: .seconds(12), method: .directPlay, liveTuner: nil)

        let reports = stub.sent.filter { $0.path == "/:/timeline" }
        #expect(!reports.isEmpty)
        #expect(reports.allSatisfy { $0.token == "server-token" }, "never under the profile entered later")
    }

    @Test func videoTimelineCarriesNoMusicType() {
        let request = PlexPlaybackEncoding.timelineRequest(itemID: "1", state: .playing, time: 0, duration: 1000,
                                                           playbackTime: 0, sessionID: "s")
        #expect(!request.query.contains { $0.name == "type" })
    }
}

/// Calls `hook` on the main actor before answering `path`, so a test can switch the client's
/// profile or reset its gate while that request is out.
nonisolated final class PlexHookedStub: HTTPClientProtocol, @unchecked Sendable {
    let inner: PlexTVStub
    let path: String
    nonisolated(unsafe) var hook: (@MainActor @Sendable () -> Void)?

    init(inner: PlexTVStub, path: String) {
        self.inner = inner
        self.path = path
    }

    func request<T: Decodable>(
        baseURL: URL, endpoint: APIEndpoint, headers: [String: String], responseType: T.Type
    ) async throws -> T { throw APIError.invalidResponse }

    func request(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws {}

    func requestData(
        baseURL: URL, endpoint: APIEndpoint, headers: [String: String]
    ) async throws -> (Data, HTTPURLResponse) {
        if endpoint.path == path, let hook { await MainActor.run { hook() } }
        return try await inner.requestData(baseURL: baseURL, endpoint: endpoint, headers: headers)
    }
}

/// The owner's music on the local test server: two albums, six tracks, a track's file, and a play
/// that counts, put back with `:/unscrobble` on the artist (measured: that clears the track, the
/// album and the artist), plus the history row it wrote.
@Suite("Plex music live", .serialized,
       .enabled(if: PlexAccountLiveConfig.current != nil && PlexLiveServer.url != nil))
@MainActor
struct PlexMusicLiveTests {
    private static let serverID = "c5b5b46d3741cb6dfd0e5aafcbbd95003b2fac6b"
    private static let ownerAccountID = "910126640"
    private let config = PlexAccountLiveConfig.current!

    private func ownerBackend() -> PlexBackend {
        let client = PlexClient(deviceID: "sodalite-live-" + UUID().uuidString)
        client.baseURL = PlexLiveServer.url
        client.accessToken = config.ownerToken
        return PlexBackend(client: client, serverID: Self.serverID)
    }

    private func metadata(_ backend: PlexBackend, _ path: String) async throws -> [[String: Any]] {
        let data = try await backend.client.sendData(PlexRequest(path))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let container = object?["MediaContainer"] as? [String: Any]
        return container?["Metadata"] as? [[String: Any]] ?? []
    }

    private func state(_ backend: PlexBackend, _ id: String) async throws -> (count: Int?, offset: Int?) {
        let item = try await metadata(backend, "/library/metadata/\(id)").first
        return (item?["viewCount"] as? Int, item?["viewOffset"] as? Int)
    }

    @Test func liveMusicAlbumsAndTracks() async throws {
        let backend = ownerBackend()
        let music = try #require(backend.music)
        #expect(try await music.hasMusicLibrary(userID: Self.ownerAccountID))
        let albums = try await music.getAlbums(userID: Self.ownerAccountID)
        #expect(albums.map(\.name) == ["Calibration", "First Light"])
        var tracks: [MediaItem] = []
        for album in albums { tracks += try await music.getSongs(userID: Self.ownerAccountID, albumID: album.id) }
        #expect(tracks.count == 6)
        #expect(tracks.allSatisfy { $0.kind == .audio && $0.albumArtist != nil })
        #expect(try await music.getAllSongs(userID: Self.ownerAccountID, limit: 100).count == 6)

        let track = try #require(tracks.first)
        let offer = try await backend.playback.offer(PlaybackRequest(
            itemID: track.id, userID: Self.ownerAccountID, capabilities: nil, purpose: .music))
        let source = try #require(offer.sources.first)
        let url = try #require(backend.playback.audioStreamURL(itemID: track.id, versionID: source.id,
                                                                container: source.version.container))
        var request = URLRequest(url: url)
        request.setValue("bytes=0-99", forHTTPHeaderField: "Range")
        let (_, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        #expect(status == 200 || status == 206)
    }

    @Test func liveMusicPlayRestoresPlayState() async throws {
        let backend = ownerBackend()
        let track = "21", album = "20", artist = "19"
        // Never unscrobble a state this test did not make.
        try #require(try await state(backend, track).count == nil, "track 21 must start unplayed")

        let offer = try await backend.playback.offer(PlaybackRequest(
            itemID: track, userID: Self.ownerAccountID, capabilities: nil, purpose: .music))
        let source = try #require(offer.sources.first)
        let reporter = backend.playbackService.boundReporter()
        let session = PlaybackSession(itemID: track, versionID: source.id, handle: offer.session) { reporter }

        do {
            try await session.start(at: .seconds(5), method: .directPlay)
            try await session.stop(at: .seconds(12), method: .directPlay, liveTuner: nil)
            // A stop at 12 s of 20 s counts the track, and with it the album and the artist (measured).
            #expect(try await state(backend, track).count == 1)
            #expect(try await state(backend, album).count == 1)
        } catch {
            Issue.record("report failed: \(error)")
        }

        try await backend.client.send(PlexUserStateEncoding.playedRequest(itemID: artist, isPlayed: false))
        for id in try await historyRows(backend, itemID: track) {
            try await backend.client.send(PlexRequest(.delete, "/status/sessions/history/\(id)"))
        }
        let restored = try await state(backend, track)
        #expect(restored.count == nil)
        #expect(restored.offset == nil)
        #expect(try await state(backend, album).count == nil)
        #expect(try await state(backend, artist).count == nil)
        #expect(try await historyRows(backend, itemID: track).isEmpty)
    }

    private func historyRows(_ backend: PlexBackend, itemID: String) async throws -> [String] {
        let data = try await backend.client.sendData(PlexRequest("/status/sessions/history/all", query: [
            URLQueryItem(name: "metadataItemID", value: itemID),
        ]))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let rows = (object?["MediaContainer"] as? [String: Any])?["Metadata"] as? [[String: Any]] ?? []
        return rows.compactMap { row in
            guard (row["ratingKey"] as? String) == itemID else { return nil }
            if let id = row["historyKey"] as? String { return id.split(separator: "/").last.map(String.init) }
            return nil
        }
    }
}

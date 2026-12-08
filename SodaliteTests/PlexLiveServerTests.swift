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
        #expect(libraries.map(\.type).sorted { "\($0)" < "\($1)" } == [.movies, .music, .tvshows])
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
        // Movies, Shows and Music.
        #expect(try await sectionCount(token: owner.token) == 3)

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

    // MARK: Transcode

    /// The part's selected stream ids, as the owner reads them: (audio, subtitle or nil).
    private func selectedStreams(part: Int = 1, item: String = "1") async throws -> (audio: Int?, subtitle: Int?) {
        let url = try #require(PlexLiveServer.url).appendingPathComponent("library/metadata/\(item)")
        let (data, _) = try await get(url)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let metadata = ((object?["MediaContainer"] as? [String: Any])?["Metadata"] as? [[String: Any]])?.first
        let parts = (metadata?["Media"] as? [[String: Any]])?.first?["Part"] as? [[String: Any]] ?? []
        let streams = parts.first { ($0["id"] as? Int) == part }?["Stream"] as? [[String: Any]] ?? []
        func selected(_ type: Int) -> Int? {
            streams.first { ($0["streamType"] as? Int) == type && ($0["selected"] as? Bool) == true }?["id"] as? Int
        }
        return (selected(2), selected(3))
    }

    /// Runs `body`, then puts the owner's selection on part 1 back, whatever `body` did.
    private func restoringSelection(_ playback: PlexPlaybackService,
                                    _ body: () async throws -> Void) async throws {
        let original = try await selectedStreams()
        var failure: Error?
        do { try await body() } catch { failure = error }
        try await playback.persistStreamChoice(partID: "1", audioStreamID: original.audio ?? 2,
                                               subtitleStreamID: original.subtitle ?? 0)
        let restored = try await selectedStreams()
        #expect(restored.audio == (original.audio ?? 2))
        #expect(restored.subtitle == original.subtitle)
        if let failure { throw failure }
    }

    /// Write a choice, read it back from the part's `selected` flags, put the original back.
    @Test func liveStreamChoiceRoundTrip() async throws {
        let playback = ownerPlayback(noMKV: true)
        try await restoringSelection(playback) {
            let otherAudio = try await selectedStreams().audio == 3 ? 2 : 3
            try await playback.persistStreamChoice(partID: "1", audioStreamID: otherAudio, subtitleStreamID: 4)
            let written = try await selectedStreams()
            #expect(written.audio == otherAudio)
            #expect(written.subtitle == 4)
        }
    }

    /// An embedded subtitle under a transcode (R21): the open stores it and the transcoder burns it.
    /// There is no file for it, `/library/streams/4` is 501.
    @Test func liveEmbeddedSubtitleIsBurned() async throws {
        let playback = ownerPlayback(noMKV: true)
        try await restoringSelection(playback) {
            let offer = try await playback.offer(PlaybackRequest(
                itemID: "1", userID: Self.ownerAccountID, capabilities: .aetherEngine(), purpose: .stream))
            let source = try #require(offer.sources.first)
            let route = try await playback.openRoute(for: source, options: RouteOpenOptions(
                startPosition: nil, audioTrack: 2, subtitleTrack: 3, quality: .original))
            let handle = try #require(route.session)
            let picked = try? await selectedStreams()
            let segments = try? await segmentCount(master: route.url)
            let decision = try? await subtitleDecision(session: handle.rawValue)
            try? await playback.stopTranscode(handle)
            let (audio, subtitle) = try #require(picked)
            #expect(audio == 3)
            #expect(subtitle == 4)
            #expect((segments ?? 0) >= 1)
            #expect(decision == "burn")
            #expect(route.method == .transcode, "a burn encodes the video")

            let (_, embeddedStatus) = try await get(try #require(PlexLiveServer.url).appendingPathComponent("library/streams/4.srt"))
            #expect(embeddedStatus == 501)
        }
    }

    /// The server's OpenSubtitles agent answers on the local PMS. A download adds a real stream to
    /// movie 1, which the test deletes again (`DELETE /library/streams/{id}`).
    @Test func liveSubtitleSearchAndDownload() async throws {
        let playback = ownerPlayback(noMKV: false)
        let found = try await playback.searchRemoteSubtitles(itemID: "1", versionID: "1", language: "eng")
        let candidate = try #require(found.first)
        #expect(candidate.provider == "OpenSubtitles")
        #expect(candidate.language == "eng")
        _ = try await playback.offer(PlaybackRequest(
            itemID: "1", userID: Self.ownerAccountID, capabilities: .aetherEngine(), purpose: .stream))
        let track = try await playback.downloadRemoteSubtitle(itemID: "1", versionID: "1", candidate: candidate)
        let added = try #require(track)
        #expect(added.isExternal == true)
        #expect(added.index >= PlexExternalSubtitleIndex.base)
        #expect(added.language == "eng")
        // The checks above never throw, so the cleanup always runs, and the next test reads the
        // movie without this stream.
        let id = try #require(PlexExternalSubtitleIndex.streamID(forIndex: added.index))
        var request = URLRequest(url: try #require(PlexLiveServer.url).appendingPathComponent("library/streams/\(id)"))
        request.httpMethod = "DELETE"
        request.setValue(config.ownerToken, forHTTPHeaderField: "X-Plex-Token")
        let (_, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
    }

    /// The running transcoder session's `subtitleDecision`.
    private func subtitleDecision(session: String) async throws -> String? {
        let url = try #require(PlexLiveServer.url).appendingPathComponent("transcode/sessions")
        let (data, _) = try await get(url)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let sessions = (object?["MediaContainer"] as? [String: Any])?["TranscodeSession"] as? [[String: Any]] ?? []
        return sessions.first { ($0["key"] as? String) == session }?["subtitleDecision"] as? String
    }

    /// A playback service on the owner's client, with an engine that cannot open Matroska when
    /// `noMKV` is set, so the test movies (mkv) need the transcoder.
    private func ownerPlayback(noMKV: Bool, http: HTTPClientProtocol? = nil) -> PlexPlaybackService {
        let client = PlexClient(httpClient: http ?? HTTPClient(), deviceID: "sodalite-live-" + UUID().uuidString)
        client.baseURL = PlexLiveServer.url
        client.accessToken = config.ownerToken
        var capabilities = PlaybackCapabilities.aetherEngine()
        if noMKV { capabilities.videoContainers.removeAll { $0 == "mkv" || $0 == "matroska" } }
        let items = PlexItemService(catalog: PlexCatalog(client: client, serverID: Self.serverID))
        return PlexPlaybackService(client: client, items: items, engineCapabilities: { capabilities })
    }

    private func get(_ url: URL) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        request.setValue(config.ownerToken, forHTTPHeaderField: "X-Plex-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// The transcoder sessions the server runs right now, by their `key` (our session id).
    private func transcodeSessionKeys() async throws -> [String] {
        let url = try #require(PlexLiveServer.url).appendingPathComponent("transcode/sessions")
        let (data, _) = try await get(url)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let sessions = (object?["MediaContainer"] as? [String: Any])?["TranscodeSession"] as? [[String: Any]] ?? []
        return sessions.compactMap { $0["key"] as? String }
    }

    /// The master names one variant playlist; that one lists the segments.
    private func segmentCount(master url: URL) async throws -> Int {
        let (masterData, masterStatus) = try await get(url)
        #expect(masterStatus == 200)
        let master = String(decoding: masterData, as: UTF8.self)
        #expect(master.hasPrefix("#EXTM3U"))
        let variant = try #require(master.split(whereSeparator: \.isNewline).last { !$0.hasPrefix("#") })
        let variantURL = try #require(URL(string: String(variant), relativeTo: url)?.absoluteURL)
        let (data, status) = try await get(variantURL)
        #expect(status == 200)
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }.count
    }

    @Test func liveTranscodeStartsAndStops() async throws {
        let decisions = DecisionRecorder(HTTPClient())
        let playback = ownerPlayback(noMKV: true, http: decisions)
        let offer = try await playback.offer(PlaybackRequest(
            itemID: "1", userID: Self.ownerAccountID, capabilities: .aetherEngine(), purpose: .stream))
        let source = try #require(offer.sources.first)
        #expect(source.recipe.method == .transcode)
        #expect(playback.route(for: source) == nil)

        let route = try await playback.openRoute(for: source, options: RouteOpenOptions(
            startPosition: .seconds(30), audioTrack: nil, subtitleTrack: nil, quality: .original))
        let handle = try #require(route.session)
        #expect(route.servesHLSPlaylist)
        #expect(route.method == .directStream || route.method == .transcode)
        // 1000 "Direct play OK" when the server copies the streams, 1001 when it converts.
        #expect([1000, 1001].contains((try? decisions.generalDecisionCode()) ?? 0))
        do {
            #expect(try await segmentCount(master: route.url) >= 1)
            #expect(try await transcodeSessionKeys().contains(handle.rawValue))
        } catch {
            try? await playback.stopTranscode(handle)
            throw error
        }
        try await playback.stopTranscode(handle)
        // The server drops the session a moment after it answers the stop.
        var running = true
        for _ in 0..<50 {
            running = try await transcodeSessionKeys().contains(handle.rawValue)
            if !running { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(!running)
        let (status, _) = try await get(try #require(PlexLiveServer.url).appendingPathComponent("status/sessions"))
        #expect(!String(decoding: status, as: UTF8.self).contains(handle.rawValue))
    }

    /// A rung on a file the engine plays as it is still goes through the transcoder, and the offer
    /// at that rung says so. The test movie is 1.2 Mbit/s, under the lowest rung, so the server
    /// copies it (measured: a direct stream, decision 1000).
    @Test func liveRungCopiesThroughTheTranscoder() async throws {
        let decisions = DecisionRecorder(HTTPClient())
        let playback = ownerPlayback(noMKV: false, http: decisions)
        let offer = try await playback.offer(PlaybackRequest(
            itemID: "1", userID: Self.ownerAccountID,
            capabilities: .aetherEngine(maxStreamingBitrate: StreamingQuality.mbps2.maxStreamingBitrate), purpose: .stream))
        let source = try #require(offer.sources.first)
        #expect(source.recipe.method == .transcode)
        #expect(playback.route(for: source) == nil)
        let route = try await playback.openRoute(for: source, options: RouteOpenOptions(
            startPosition: nil, audioTrack: nil, subtitleTrack: nil, quality: .mbps2))
        let handle = try #require(route.session)
        let segments = try? await segmentCount(master: route.url)
        let code = (try? decisions.generalDecisionCode()) ?? nil
        try await playback.stopTranscode(handle)
        #expect(route.url.path().hasSuffix("/transcode/universal/start.m3u8"))
        #expect(route.method == .directStream)
        #expect((segments ?? 0) >= 1)
        #expect([1000, 1001].contains(code ?? 0))
    }

    /// Needs preview thumbnails on the test server (`GenerateBIFBehavior=asap`, then `PUT
    /// /library/metadata/1/index`), which the detail announces as `indexes="sd"` on the part.
    @Test func liveTrickplayFrameIsJPEG() async throws {
        let playback = ownerPlayback(noMKV: false)
        _ = try await playback.offer(PlaybackRequest(
            itemID: "1", userID: Self.ownerAccountID, capabilities: .aetherEngine(), purpose: .stream))
        let url = try #require(playback.trickplayTileURL(itemID: "1", width: 320, tileIndex: 3))
        let (data, response) = try await URLSession.shared.data(from: url)
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 200)
        #expect(http.value(forHTTPHeaderField: "Content-Type") == "image/jpeg")
        #expect(data.prefix(2) == Data([0xFF, 0xD8]))
    }

    /// The owner queues the original, the server says available, the file answers a range, and the
    /// queue item goes again: nothing stays behind on the server.
    @Test func liveOriginalDownloadServesTheFile() async throws {
        let plex = ownerBackend()
        let downloads = PlexDownloadBackend(plex: plex, userID: Self.ownerAccountID)
        #expect(await downloads.downloadAvailability() == .offered)
        let movie = try await plex.items.getItemDetail(userID: Self.ownerAccountID, itemID: "2")
        let version = try #require(movie.versions?.first)
        let entry = try await downloads.register(item: movie, quality: .original, versionID: version.id)
        do {
            var status = entry.status
            for _ in 0..<60 where status != .ready {
                try await Task.sleep(for: .milliseconds(500))
                status = try #require(try await downloads.entry(id: entry.id)).status
            }
            #expect(status == .ready)
            let package = try await downloads.package(id: entry.id, base: version)
            #expect(package.source.container == "mkv")
            #expect(package.fileSize == version.size)

            var request = try #require(await downloads.freshFileRequest(id: entry.id))
            #expect(request.url?.query == nil)
            request.setValue("bytes=0-99", forHTTPHeaderField: "Range")
            let (data, response) = try await URLSession.shared.data(for: request)
            #expect((response as? HTTPURLResponse)?.statusCode == 206)
            #expect(data.count == 100)
        } catch {
            await downloads.unregister(id: entry.id)
            throw error
        }
        let token = try #require(plex.client.accessToken)
        #expect(await PlexDownloadBackend.removeQueueItem(id: entry.id, plex: plex, token: token))
        // Gone already: a second removal reads the server's 404 as done.
        #expect(await PlexDownloadBackend.removeQueueItem(id: entry.id, plex: plex, token: token))
        #expect(try await downloads.entry(id: entry.id) == nil)
        #expect(try await downloads.entries().allSatisfy { $0.id != entry.id })
    }

    /// A low rung: the server writes an MP4 first (through `processing`), then serves it with ranges.
    /// The item goes again on every path, also when an expectation throws.
    @Test func liveRungDownloadIsTranscodedByTheServer() async throws {
        let plex = ownerBackend()
        let downloads = PlexDownloadBackend(plex: plex, userID: Self.ownerAccountID)
        let movie = try await plex.items.getItemDetail(userID: Self.ownerAccountID, itemID: "1")
        let version = try #require(movie.versions?.first)
        let entry = try await downloads.register(item: movie, quality: .mbps2, versionID: version.id)
        do {
            var status = entry.status
            for _ in 0..<120 where status != .ready && status != .failed {
                try await Task.sleep(for: .milliseconds(500))
                status = try #require(try await downloads.entry(id: entry.id)).status
            }
            #expect(status == .ready)
            let package = try await downloads.package(id: entry.id, base: version)
            #expect(package.source.container == "mp4")
            var request = try #require(await downloads.freshFileRequest(id: entry.id))
            request.setValue("bytes=0-99", forHTTPHeaderField: "Range")
            let (data, response) = try await URLSession.shared.data(for: request)
            #expect((response as? HTTPURLResponse)?.statusCode == 206)
            #expect(data.count == 100)
        } catch {
            await downloads.unregister(id: entry.id)
            throw error
        }
        await downloads.unregister(id: entry.id)
        #expect(try await downloads.entry(id: entry.id) == nil)
    }

    /// The friend's share has downloads off: the root says so, and the queue refuses.
    @Test func liveFriendMayNotDownload() async throws {
        let friendToken = try #require(config.friendToken)
        let account = PlexAccountClient(deviceID: "sodalite-live-" + UUID().uuidString, keyStore: PlexTestKeyStore())
        let shared = try #require(try await account.servers(token: friendToken).first { $0.clientIdentifier == Self.serverID })
        let client = PlexClient(deviceID: "sodalite-live-" + UUID().uuidString)
        client.baseURL = PlexLiveServer.url
        client.accessToken = try #require(shared.accessToken)
        let plex = PlexBackend(client: client, serverID: Self.serverID)
        let downloads = PlexDownloadBackend(plex: plex, userID: "friend")
        #expect(await downloads.downloadAvailability() == .notAllowed)
        #expect(plex.downloadAvailability == .notAllowed)
        await #expect(throws: DownloadEnqueueError.notAllowed) {
            _ = try await downloads.register(item: MediaItem(id: "2", name: "Test Movie Two", kind: .movie),
                                             quality: .original, versionID: nil)
        }
    }
}

/// The real HTTP client, keeping the last answer of the transcoder's decision so a live test can
/// read its code.
nonisolated final class DecisionRecorder: HTTPClientProtocol, @unchecked Sendable {
    private let inner: HTTPClientProtocol
    private let lock = NSLock()
    private var decision: Data?

    init(_ inner: HTTPClientProtocol) { self.inner = inner }

    func generalDecisionCode() throws -> Int? {
        let data = try #require(lock.withLock { decision })
        return try JSONDecoder().decode(PlexContainer<PlexDecisionDTO>.self, from: data).mediaContainer.generalDecisionCode
    }

    func request<T: Decodable>(
        baseURL: URL, endpoint: APIEndpoint, headers: [String: String], responseType: T.Type
    ) async throws -> T {
        try await inner.request(baseURL: baseURL, endpoint: endpoint, headers: headers, responseType: responseType)
    }

    func request(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws {
        try await inner.request(baseURL: baseURL, endpoint: endpoint, headers: headers)
    }

    func requestData(
        baseURL: URL, endpoint: APIEndpoint, headers: [String: String]
    ) async throws -> (Data, HTTPURLResponse) {
        let answer = try await inner.requestData(baseURL: baseURL, endpoint: endpoint, headers: headers)
        if endpoint.path == PlexTranscode.decisionPath { lock.withLock { decision = answer.0 } }
        return answer
    }
}

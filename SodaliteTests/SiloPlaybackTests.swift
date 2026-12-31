import AetherEngine
import Combine
import CoreGraphics
import Foundation
import Testing
@testable import Sodalite

/// Silo playback over protocol v3: the watch read that is the offer, the start that opens the
/// session, the sequenced reports, markers and seek previews. Answers are the local Silo's, recorded
/// with the test account (`st` and signatures replaced); `trickplay.json` is built from the contract
/// because that server has no previews.
@Suite("Silo playback", .serialized)
@MainActor
struct SiloPlaybackTests {
    nonisolated struct Sent: Sendable {
        let baseURL: URL
        let method: String
        let path: String
        let query: [URLQueryItem]
        let headers: [String: String]
        let body: Data?

        var json: [String: Any] {
            body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }
    }

    /// Answers by method and path; records every request. An answer of nil fails the request the way
    /// a dead link does.
    nonisolated final class Wire: HTTPClientProtocol, @unchecked Sendable {
        private let lock = NSLock()
        private var _sent: [Sent] = []
        private var _responseHeaders: [String: String] = [:]
        private let answer: @Sendable (String, String, Int) -> (Int, String)?

        init(_ answer: @escaping @Sendable (_ method: String, _ path: String, _ attempt: Int) -> (Int, String)?) {
            self.answer = answer
        }

        /// Headers every answer carries (an `ETag`).
        var responseHeaders: [String: String] {
            get { lock.withLock { _responseHeaders } }
            set { lock.withLock { _responseHeaders = newValue } }
        }

        var sent: [Sent] { lock.withLock { _sent } }
        func sent(_ method: String, _ path: String) -> [Sent] { sent.filter { $0.method == method && $0.path == path } }

        func requestData(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
            let attempt: Int = lock.withLock {
                _sent.append(Sent(baseURL: baseURL, method: endpoint.method.rawValue, path: endpoint.path, query: endpoint.queryItems ?? [],
                                  headers: headers, body: endpoint.encodedBody))
                return _sent.filter { $0.method == endpoint.method.rawValue && $0.path == endpoint.path }.count
            }
            guard let (status, text) = answer(endpoint.method.rawValue, endpoint.path, attempt) else {
                throw APIError.serverUnreachable
            }
            let response = HTTPURLResponse(url: baseURL.appendingPathComponent(endpoint.path), statusCode: status,
                                           httpVersion: nil, headerFields: responseHeaders)!
            return (Data(text.utf8), response)
        }

        func request<T: Decodable>(baseURL: URL, endpoint: APIEndpoint, headers: [String: String], responseType: T.Type) async throws -> T {
            fatalError("Silo sends through requestData")
        }

        func request(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws {
            fatalError("Silo sends through requestData")
        }
    }

    nonisolated static func fixture(_ name: String) -> String {
        String(decoding: try! SiloItemMappingTests.data(name), as: UTF8.self)
    }

    nonisolated static let movieID = "local-69a27fd6f32d551dee8cf9dc9e25"
    nonisolated static let episodeID = "154053035474091171"
    nonisolated static let sessionID = "5c5c8370-c57d-4dd9-9ddb-c7f5f498328d"
    nonisolated static let profileA = "b38d3867-53c3-4bbc-aa29-1dba1f49be3f"
    nonisolated static let installation = "b726c6c0-24cd-4ab6-a86f-e0d86f947809"

    /// The local Silo as recorded: one movie, one episode, a start that plays the original file.
    nonisolated static func recorded(start: String = "playback-start-direct")
        -> @Sendable (String, String, Int) -> (Int, String)? {
        { method, path, _ in
            switch (method, path) {
            case ("GET", "/api/v2/watch/\(movieID)"): (200, fixture("watch-movie"))
            case ("GET", "/api/v2/watch/\(episodeID)"): (200, fixture("watch-episode"))
            case ("GET", "/api/v2/playback/capabilities"): (200, fixture("playback-capabilities"))
            case ("POST", "/api/v2/playback/start"): (201, fixture(start))
            case ("POST", "/api/v2/playback/\(sessionID)/progress"): (200, fixture("progress-applied"))
            case ("DELETE", "/api/v2/playback/\(sessionID)"): (200, fixture("stop-stopped"))
            case ("GET", "/api/v2/markers/items/\(episodeID)"): (200, fixture("markers"))
            // The captured manifest expired on 2026-12-01 04:14 UTC, and an expired one hands out no
            // sheet, so it is served as if fresh.
            case ("GET", "/api/v2/watch/\(movieID)/trickplay"): (200, fixture("trickplay").replacingOccurrences(
                of: #""expires_at": "2026-12-01T04:14:00Z""#, with: #""expires_at": "2099-01-01T00:00:00Z""#))
            default: (404, #"{"type":"https://siloserver.org/docs/api/v2/problems/not_found","status":404}"#)
            }
        }
    }

    private func backend(_ answer: @escaping @Sendable (String, String, Int) -> (Int, String)?)
        -> (SiloBackend, SiloPlaybackService, Wire) {
        let wire = Wire(answer)
        let client = SiloClient(httpClient: wire, deviceID: "device-1")
        client.baseURL = URL(string: "https://silo.example.com")!
        client.accessToken = "access"
        client.profileID = Self.profileA
        let backend = SiloBackend(client: client, serverID: "s")
        return (backend, try! #require(backend.playback as? SiloPlaybackService), wire)
    }

    private static let options = RouteOpenOptions(startPosition: .seconds(12), audioTrack: nil, subtitleTrack: nil,
                                                  quality: .original)

    private func movieSource(_ playback: SiloPlaybackService) async throws -> OfferedSource {
        let offer = try await playback.offer(PlaybackRequest(itemID: Self.movieID, userID: Self.profileA,
                                                             capabilities: .aetherEngine(), purpose: .stream))
        return try #require(offer.sources.first)
    }

    private func startBody(_ wire: Wire) throws -> [String: Any] {
        try #require(wire.sent("POST", "/api/v2/playback/start").last).json
    }

    // MARK: Offer

    /// Review Focus 3: the offer is the watch read, nothing else. No session opens for it, and the
    /// warm's sync route stays nil, so a prefetch or a next-episode warm never starts a Silo session.
    @Test func siloOfferSendsNoStart() async throws {
        let (_, playback, wire) = backend(Self.recorded())
        let source = try await movieSource(playback)
        #expect(wire.sent.map { "\($0.method) \($0.path)" } == ["GET /api/v2/watch/\(Self.movieID)", "GET /api/v2/subtitles/1"])
        #expect(source.id == "1")
        #expect(source.version.container == "mkv")
        #expect(source.version.bitrate == 1_188_000)
        #expect(playback.route(for: source) == nil)
        await PlaybackStreamSelection.warm(source, using: playback, preloads: true, vodSegmentDuration: nil)
        #expect(wire.sent.count == 2)
        #expect(wire.sent("POST", "/api/v2/playback/start").isEmpty)
    }

    /// Audio tracks in a watch answer carry no index; their number is the place among the audio
    /// tracks, and the start names a track by that number.
    @Test func audioTrackIDUsesOrdinal() async throws {
        let (_, playback, wire) = backend(Self.recorded())
        let source = try await movieSource(playback)
        let audio = (source.tracks ?? []).filter { $0.kind == .audio }
        #expect(audio.map(\.index) == [0, 1])
        #expect(audio.map(\.language) == ["en", "de"])
        #expect(audio.first?.isDefault == true)
        let subtitles = (source.tracks ?? []).filter { $0.kind == .subtitle }
        #expect(subtitles.map(\.index) == [3])
        let video = try #require((source.tracks ?? []).first { $0.kind == .video })
        #expect(video.dynamicRange == .sdr)
        #expect(video.width == 1280)
        #expect(Set((source.tracks ?? []).map(\.index)).count == source.tracks?.count, "track ids stay unique")

        var options = Self.options
        options.audioTrack = 1
        _ = try await playback.openRoute(for: source, options: options)
        let body = try startBody(wire)
        #expect(body["audio_track_id"] as? String == "file:1:audio:1")
        #expect(body["audio_track_index"] == nil)
    }

    // MARK: Start

    @Test func startBodyCarriesHlsContainersAsMeasured() async throws {
        let (_, playback, wire) = backend(Self.recorded())
        let source = try await movieSource(playback)
        _ = try await playback.openRoute(for: source, options: Self.options)

        let body = try startBody(wire)
        #expect(body["protocol_version"] as? Int == 3)
        #expect(body["installation_id"] as? String == Self.installation)
        #expect(body["file_id"] as? String == "1")
        #expect(body["profile_id"] as? String == Self.profileA)
        let attempt = try #require(body["playback_attempt_id"] as? String)
        #expect(attempt == attempt.lowercased())
        #expect(UUID(uuidString: attempt) != nil)
        #expect(body["quality_preference"] as? String == "original")
        #expect(body["subtitle_fidelity_preference"] as? String == "compatible")
        #expect(body["allow_alternate_versions"] as? Bool == false)
        #expect(body["start_position"] as? Double == 12)
        #expect(body["subtitle_track_id"] == nil)
        let features = Set(try #require(body["client_features"] as? [String]))
        #expect(features.isSuperset(of: ["sequenced_progress_v1", "marker_segments_v1", "trickplay_v1",
                                         "paused_timeout_v1", "subrip_sidecar_v1"]))

        let context = try #require(body["client_playback_context"] as? [String: Any])
        let deliveries = try #require(context["deliveries"] as? [String: Any])
        let hls = try #require(deliveries["hls"] as? [String: Any])
        #expect(hls["containers"] as? [String] == ["hls", "mpegts", "fmp4", "mp4"])
        let original = try #require(deliveries["original_http"] as? [String: Any])
        let engine = PlaybackCapabilities.aetherEngine()
        #expect(original["containers"] as? [String] == engine.videoContainers)
        #expect(original["video_codecs"] as? [String] == engine.videoCodecs)
        #expect(original["audio_decode_codecs"] as? [String] == engine.audioCodecs)
        // A forward-only remux has no byte ranges, and the engine cannot reopen one at a position.
        #expect(deliveries["progressive"] == nil)

        let capabilities = try #require(body["client_capabilities"] as? [String: Any])
        #expect(capabilities["codecs_video"] as? [String] == engine.videoCodecs)
        #expect(capabilities["containers"] as? [String] == engine.videoContainers)

        // Every request carries the device headers and the profile it was opened under.
        let sent = try #require(wire.sent("POST", "/api/v2/playback/start").last)
        #expect(sent.headers["X-Profile-Id"] == Self.profileA)
        #expect(sent.headers["Authorization"] == "Bearer access")
    }

    /// Silo validates strictly at every level (`additionalProperties: false`), so a nested key the
    /// contract does not declare costs the whole start a 422.
    @Test func startBodyDeclaresOnlyContractKeys() async throws {
        let (_, playback, wire) = backend(Self.recorded())
        var options = Self.options
        options.quality = .mbps4
        options.audioTrack = 0
        _ = try await playback.openRoute(for: try await movieSource(playback), options: options)
        let body = try startBody(wire)
        #expect(body["quality_preference"] as? String == "auto")
        #expect(body["bandwidth_cap_kbps"] as? Int == 4000)

        let schema = try SiloPlaybackContract.declared()
        for (path, keys) in SiloPlaybackContract.keyPaths(body, root: "PlaybackStartBody") {
            let declared = try #require(schema[path], "\(path) is not in openapi-schemas.json")
            #expect(keys.isSubset(of: declared.properties), "\(path) sends \(keys.subtracting(declared.properties))")
            #expect(Set(declared.required).isSubset(of: keys), "\(path) misses \(Set(declared.required).subtracting(keys))")
        }
    }

    @Test func deliveryMapsToPlayMethod() async throws {
        #expect(SiloMediaMapping.playMethod(delivery: "original_http") == .directPlay)
        #expect(SiloMediaMapping.playMethod(delivery: "server_remux_progressive") == .directStream)
        #expect(SiloMediaMapping.playMethod(delivery: "server_remux_hls") == .directStream)
        #expect(SiloMediaMapping.playMethod(delivery: "server_transcode_hls") == .transcode)

        for (fixture, method, path) in [
            ("playback-start-direct", PlayMethod.directPlay, "/api/v2/stream/\(Self.sessionID)"),
            ("playback-start-hls", .directStream, "/api/v2/playback/transcode/767c5192-bb65-40bb-9b85-36a023d684fa/master.m3u8"),
            ("playback-start-transcode", .transcode, "/api/v2/playback/transcode/b0d60625-0e85-435e-8955-fe1a79a8f5fd/master.m3u8"),
        ] {
            let (_, playback, _) = backend(Self.recorded(start: fixture))
            let route = try await playback.openRoute(for: try await movieSource(playback), options: Self.options)
            #expect(route.method == method)
            #expect(route.url.path == path)
            #expect(route.url.host == "silo.example.com")
            #expect(URLComponents(url: route.url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "st" }?.value == "ST_PLACEHOLDER")
            #expect(route.session != nil)
        }
    }

    /// A Silo behind a path keeps the path in front of the stream URL.
    @Test func streamURLKeepsTheBasePath() async throws {
        let (_, playback, _) = backend(Self.recorded())
        playback.client.baseURL = URL(string: "https://example.com/silo/")!
        let route = try await playback.openRoute(for: try await movieSource(playback), options: Self.options)
        #expect(route.url.path == "/silo/api/v2/stream/\(Self.sessionID)")
    }

    /// §5: a copy remux started mid-file shows the file from its resolved origin on.
    @Test func remuxPlanCarriesItsTimeline() async throws {
        let midFile = Self.fixture("playback-start-hls")
            .replacingOccurrences(of: #""timeline_offset_seconds": 0"#, with: #""timeline_offset_seconds": 594.5"#)
        let (_, playback, _) = backend { method, path, attempt in
            if path == "/api/v2/playback/start" { return (201, midFile) }
            return Self.recorded()(method, path, attempt)
        }
        let route = try await playback.openRoute(for: try await movieSource(playback), options: Self.options)
        let timeline = try #require(route.timeline)
        #expect(timeline.origin == .milliseconds(594_500))
        #expect(timeline.isGrowing)
        #expect(timeline.itemDuration == .seconds(90))
        #expect(route.subtitlesAsSidecars)

        let (_, direct, _) = backend(Self.recorded())
        let plain = try await direct.openRoute(for: try await movieSource(direct), options: Self.options)
        #expect(plain.timeline == nil)
        #expect(!plain.subtitlesAsSidecars)
    }

    @Test func streamTimelineMath() {
        let timeline = StreamTimeline(origin: .seconds(600), isGrowing: true, itemDuration: .seconds(5400))
        #expect(timeline.plan(seekTo: 700, producedSeconds: 900) == .seek(itemSeconds: 700))
        #expect(timeline.plan(seekTo: 950, producedSeconds: 900) == .reopen(itemSeconds: 950))
        #expect(timeline.plan(seekTo: 500, producedSeconds: 900) == .reopen(itemSeconds: 500))
        let whole = StreamTimeline(origin: .seconds(600), isGrowing: false, itemDuration: nil)
        #expect(whole.plan(seekTo: 4000, producedSeconds: 0) == .seek(itemSeconds: 4000))
        // The engine gets the origin and starts at the item second asked for.
        #expect(PlayerViewModel.loadTimelineOrigin(timeline) == 600)
        #expect(PlayerViewModel.loadTimelineOrigin(nil) == nil)
        #expect(PlayerViewModel.reportedPosition(playbackTime: 640, resume: .zero) == .seconds(640))
    }

    /// The seek plan on the item axis, with the origin Silo f87aae6a measured for a resume at 40 s.
    @Test func remuxSeekPlanOnTheItemAxis() {
        let timeline = StreamTimeline(origin: .milliseconds(31250), isGrowing: true, itemDuration: .seconds(90))
        #expect(timeline.plan(seekTo: 40, producedSeconds: 0) == .reopen(itemSeconds: 40), "still growing")
        #expect(timeline.plan(seekTo: 40, producedSeconds: 90) == .seek(itemSeconds: 40))
        #expect(timeline.plan(seekTo: 20, producedSeconds: 90) == .reopen(itemSeconds: 20))
        #expect(timeline.plan(seekTo: 31.21, producedSeconds: 90) == .seek(itemSeconds: 31.21), "the engine lands it on the origin")
        #expect(timeline.plan(seekTo: 31.19, producedSeconds: 90) == .reopen(itemSeconds: 31.19))
        #expect(timeline.plan(seekTo: 89.5, producedSeconds: 90) == .reopen(itemSeconds: 89.5))
        let finished = StreamTimeline(origin: .milliseconds(31250), isGrowing: false, itemDuration: .seconds(90))
        #expect(finished.plan(seekTo: 89.5, producedSeconds: 90) == .seek(itemSeconds: 89.5))
    }

    /// A remux that grows from zero has no origin to hand the engine, so its load stays as before.
    @Test func zeroOffsetPassesNoOrigin() {
        let growing = StreamTimeline(origin: .zero, isGrowing: true, itemDuration: .seconds(90))
        #expect(PlayerViewModel.loadTimelineOrigin(growing) == nil)
    }

    private static let pathToken = "eyJhbGciOiJFZERTQSJ9.eyJzaWQiOiI1In0.c2ln"

    nonisolated private static func start(_ fixture: String, streamURL: String)
        -> @Sendable (String, String, Int) -> (Int, String)? {
        let body = self.fixture(fixture).replacingOccurrences(
            of: #""url": "/api/v2/(stream|playback/transcode)/[^"]*ST_PLACEHOLDER""#,
            with: #""url": "\#(streamURL)""#, options: .regularExpression)
        return { method, path, attempt in
            path == "/api/v2/playback/start" ? (201, body) : recorded()(method, path, attempt)
        }
    }

    /// Sodalite#298: a proxy node serves the stream under its own address, with the token in the path.
    /// The sidecars stay on the server and take the token from there.
    @Test func proxyStreamIsFollowedAndSidecarsStayOnTheServer() async throws {
        let link = "http://node.example.net:8090/stream/direct/\(Self.pathToken)"
        let (_, playback, _) = backend(Self.start("playback-start-direct", streamURL: link))
        let source = try await movieSource(playback)
        let route = try await playback.openRoute(for: source, options: Self.options)
        #expect(route.url.absoluteString == link)
        #expect(playback.streamURL(itemID: Self.movieID, versionID: "1", container: nil, isStatic: true)?.absoluteString == link)

        let track = try #require(source.tracks?.first { $0.kind == .subtitle })
        let sidecar = try #require(playback.subtitleURL(itemID: Self.movieID, versionID: "1", track: track, format: "srt"))
        #expect(sidecar.host == "silo.example.com")
        #expect(URLComponents(url: sidecar, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "st" }?.value == Self.pathToken)
        #expect(!LogRedaction.redact(link).contains(Self.pathToken))
    }

    /// Silo's own HLS links carry the token as a path segment since December 2026.
    @Test func tokenInAnHLSPathAuthorizesTheSidecars() async throws {
        let link = "/api/v2/playback/transcode/\(Self.sessionID)/st/\(Self.pathToken)/master.m3u8"
        let (_, playback, _) = backend(Self.start("playback-start-hls", streamURL: link))
        let source = try await movieSource(playback)
        let route = try await playback.openRoute(for: source, options: Self.options)
        #expect(route.url.absoluteString == "https://silo.example.com" + link)
        let track = try #require(source.tracks?.first { $0.kind == .subtitle })
        let sidecar = try #require(playback.subtitleURL(itemID: Self.movieID, versionID: "1", track: track, format: "srt"))
        #expect(sidecar.query()?.contains("st=\(Self.pathToken)") == true)
    }

    @Test func aStreamLinkThatIsNoHTTPAddressIsRefused() async throws {
        let (_, playback, wire) = backend(Self.start("playback-start-direct", streamURL: "file:///etc/hosts"))
        let source = try await movieSource(playback)
        await #expect(throws: RouteOpenError.noRoute) {
            _ = try await playback.openRoute(for: source, options: Self.options)
        }
        // The session the refused route came with is released.
        #expect(wire.sent("DELETE", "/api/v2/playback/\(Self.sessionID)").count == 1)
    }

    /// The stream token is added to a sidecar link, so one that leaves the server is refused.
    @Test func aSidecarElsewhereIsRefused() async throws {
        let foreign = Self.fixture("playback-start-direct").replacingOccurrences(
            of: #"("url": ")(/api/v2/stream/[^"]*/subtitles/)"#, with: "$1https://node.example.net$2", options: .regularExpression)
        let (_, playback, _) = backend { method, path, attempt in
            path == "/api/v2/playback/start" ? (201, foreign) : Self.recorded()(method, path, attempt)
        }
        let source = try await movieSource(playback)
        _ = try await playback.openRoute(for: source, options: Self.options)
        let track = try #require(source.tracks?.first { $0.kind == .subtitle })
        #expect(playback.subtitleURL(itemID: Self.movieID, versionID: "1", track: track, format: "srt") == nil)
    }

    @Test func adaptationUnavailableSurfacesServerMessage() async throws {
        let (_, playback, wire) = backend(Self.recorded(start: "playback-start-refused"))
        let source = try await movieSource(playback)
        do {
            _ = try await playback.openRoute(for: source, options: Self.options)
            Issue.record("a refused plan opened a route")
        } catch {
            #expect(ErrorText.user(for: error) == "The HLS delivery cannot decode the planned transcode recipe.")
            #expect(!(error is RouteOpenError))
        }
        // Nothing opened, so nothing is stopped or reported.
        #expect(wire.sent.filter { $0.method == "DELETE" }.isEmpty)
    }

    /// The start was the report: a start report sends nothing.
    @Test func reportStartSendsNothing() async throws {
        let (_, playback, wire) = backend(Self.recorded())
        let route = try await playback.openRoute(for: try await movieSource(playback), options: Self.options)
        let before = wire.sent.count
        let session = PlaybackSession(itemID: Self.movieID, versionID: "1", handle: route.session) { playback }
        try await session.start(at: .seconds(12), method: route.method)
        #expect(wire.sent.count == before)
    }

    /// The server's installation changed under a kept capability answer: read it again once.
    @Test func installationChangedReadsCapabilitiesAgain() async throws {
        let (_, playback, wire) = backend { method, path, attempt in
            if method == "POST", path == "/api/v2/playback/start", attempt == 1 {
                return (409, #"{"type":"https://siloserver.org/docs/api/v2/problems/installation_changed","status":409}"#)
            }
            return Self.recorded()(method, path, attempt)
        }
        _ = try await playback.openRoute(for: try await movieSource(playback), options: Self.options)
        #expect(wire.sent("GET", "/api/v2/playback/capabilities").count == 2)
        let starts = wire.sent("POST", "/api/v2/playback/start").map { $0.json["playback_attempt_id"] as? String }
        #expect(starts.count == 2)
        #expect(starts[0] != starts[1], "a new attempt, not a replay of the refused one")
    }

    // MARK: Reports

    @Test func progressSequenceIncreasesAcrossPinnedCopies() async throws {
        let (_, playback, wire) = backend(Self.recorded())
        let route = try await playback.openRoute(for: try await movieSource(playback), options: Self.options)
        let session = PlaybackSession(itemID: Self.movieID, versionID: "1", handle: route.session) { playback }
        let first = session.pinned(to: playback.boundReporter())
        let second = session.pinned(to: playback.boundReporter())

        try await first.progress(at: .seconds(20), isPaused: false, method: route.method)
        try await second.progress(at: .seconds(30), isPaused: true, method: route.method)
        try await session.progress(at: .seconds(31), isPaused: true, method: route.method)
        try await first.stop(at: .milliseconds(32_500), method: route.method, liveTuner: nil)

        let progress = wire.sent("POST", "/api/v2/playback/\(Self.sessionID)/progress").map(\.json)
        #expect(progress.compactMap { $0["sequence"] as? Int } == [1, 2, 3])
        #expect(progress.compactMap { $0["position"] as? Double } == [20, 30, 31])
        #expect(progress.compactMap { $0["is_paused"] as? Bool } == [false, true, true])
        #expect(progress.allSatisfy { $0["installation_id"] as? String == Self.installation })
        let stop = try #require(wire.sent("DELETE", "/api/v2/playback/\(Self.sessionID)").first).json
        #expect(stop["sequence"] as? Int == 4)
        #expect(stop["position"] as? Double == 32.5)
    }

    @Test func stopIDIsReusedOnRetry() async throws {
        let (_, playback, wire) = backend { method, path, attempt in
            if method == "DELETE", attempt == 1 { return nil }
            return Self.recorded()(method, path, attempt)
        }
        let route = try await playback.openRoute(for: try await movieSource(playback), options: Self.options)
        let session = PlaybackSession(itemID: Self.movieID, versionID: "1", handle: route.session) { playback }
        await #expect(throws: (any Error).self) {
            try await session.stop(at: .seconds(40), method: route.method, liveTuner: nil)
        }
        try await session.stop(at: .seconds(40), method: route.method, liveTuner: nil)

        let stops = wire.sent("DELETE", "/api/v2/playback/\(Self.sessionID)").map { $0.json["stop_id"] as? String }
        #expect(stops.count == 2)
        let stopID = try #require(stops[0])
        #expect(stops[1] == stopID)
        #expect(stopID == stopID.lowercased())
        #expect(UUID(uuidString: stopID) != nil)

        // A stopped session has nothing left to release.
        try await playback.stopTranscode(try #require(route.session))
        #expect(wire.sent("DELETE", "/api/v2/playback/\(Self.sessionID)").count == 2)
    }

    /// A session nobody stopped (a route opened but never played, one a reload replaced) is ended
    /// without a final sample, so the resume point the reports wrote stays.
    @Test func releaseStopsAnUnstoppedSessionWithoutASample() async throws {
        let (_, playback, wire) = backend(Self.recorded())
        let route = try await playback.openRoute(for: try await movieSource(playback), options: Self.options)
        try await playback.stopTranscode(try #require(route.session))
        try await playback.stopTranscode(try #require(route.session))
        let stops = wire.sent("DELETE", "/api/v2/playback/\(Self.sessionID)").map(\.json)
        #expect(stops.count == 1)
        #expect(stops.first?["stop_id"] != nil)
        #expect(stops.first?["position"] == nil)
        #expect(stops.first?["sequence"] == nil)
    }

    @Test func progressConflictTakesANewNumberNext() async throws {
        let (_, playback, wire) = backend { method, path, attempt in
            if path.hasSuffix("/progress"), attempt == 1 {
                return (409, #"{"type":"https://siloserver.org/docs/api/v2/problems/progress_conflict","status":409}"#)
            }
            return Self.recorded()(method, path, attempt)
        }
        let route = try await playback.openRoute(for: try await movieSource(playback), options: Self.options)
        let session = PlaybackSession(itemID: Self.movieID, versionID: "1", handle: route.session) { playback }
        try await session.progress(at: .seconds(20), isPaused: false, method: route.method)
        try await session.progress(at: .seconds(30), isPaused: false, method: route.method)
        let sequences = wire.sent("POST", "/api/v2/playback/\(Self.sessionID)/progress").compactMap { $0.json["sequence"] as? Int }
        #expect(sequences == [1, 2])
    }

    @Test func endedSessionAnswersReadAsDomainErrors() async throws {
        for (status, code, expected) in [
            (410, "playback_session_paused_timeout", PlaybackSessionEnded.expired),
            (404, "not_found", .lost),
            (410, "playback_session_ended", .ended(message: "An administrator ended this session.")),
        ] {
            let (_, playback, _) = backend { method, path, attempt in
                if path.hasSuffix("/progress") {
                    return (status, #"{"type":"https://siloserver.org/docs/api/v2/problems/\#(code)","status":\#(status),"detail":"An administrator ended this session."}"#)
                }
                return Self.recorded()(method, path, attempt)
            }
            let route = try await playback.openRoute(for: try await movieSource(playback), options: Self.options)
            let session = PlaybackSession(itemID: Self.movieID, versionID: "1", handle: route.session) { playback }
            await #expect(throws: expected) {
                try await session.progress(at: .seconds(20), isPaused: true, method: route.method)
            }
        }
    }

    /// LTM-201 on Silo: one account token serves every profile, so the profile is what a report is
    /// bound to. A reporter taken under profile A keeps sending A's reports with A's headers after the
    /// client moved to B; a reporter taken under B never sends A's.
    @Test func reportsStayWithTheProfileTheyStartedUnder() async throws {
        let (_, playback, wire) = backend(Self.recorded())
        let route = try await playback.openRoute(for: try await movieSource(playback), options: Self.options)
        let session = PlaybackSession(itemID: Self.movieID, versionID: "1", handle: route.session) { playback }
        let underA = session.pinned(to: playback.boundReporter())

        playback.client.profileID = "profile-b"
        playback.client.profileToken = "pin-token-b"
        let underB = session.pinned(to: playback.boundReporter())
        await #expect(throws: (any Error).self) {
            try await underB.progress(at: .seconds(20), isPaused: false, method: route.method)
        }
        await #expect(throws: (any Error).self) {
            try await session.progress(at: .seconds(21), isPaused: false, method: route.method)
        }
        #expect(wire.sent("POST", "/api/v2/playback/\(Self.sessionID)/progress").isEmpty)

        try await underA.stop(at: .seconds(22), method: route.method, liveTuner: nil)
        let stop = try #require(wire.sent("DELETE", "/api/v2/playback/\(Self.sessionID)").first)
        #expect(stop.headers["X-Profile-Id"] == Self.profileA)
        #expect(stop.headers["X-Profile-Token"] == nil)
    }

    /// A reporter taken under one session keeps its address and account token: a switch of the
    /// client to another server and account does not redirect its stop (final review F4).
    @Test func reportsKeepTheAddressAndTokenTheyStartedUnder() async throws {
        let (_, playback, wire) = backend(Self.recorded())
        let route = try await playback.openRoute(for: try await movieSource(playback), options: Self.options)
        let session = PlaybackSession(itemID: Self.movieID, versionID: "1", handle: route.session) { playback }
        let underA = session.pinned(to: playback.boundReporter())

        playback.client.baseURL = URL(string: "https://other-silo.example.com")!
        playback.client.accessToken = "access-other"
        try await underA.stop(at: .seconds(22), method: route.method, liveTuner: nil)

        let stop = try #require(wire.sent("DELETE", "/api/v2/playback/\(Self.sessionID)").first)
        #expect(stop.baseURL == URL(string: "https://silo.example.com")!)
        #expect(stop.headers["Authorization"] == "Bearer access")
        #expect(stop.headers["X-Profile-Id"] == Self.profileA)
    }

    /// Silo renews one account token in place. A reporter taken before the renewal sends the new one.
    @Test func reportsFollowAnInPlaceRefresh() async throws {
        let (_, playback, wire) = backend { method, path, attempt in
            switch (method, path) {
            case ("GET", "/api/v2/account/me") where attempt == 1: (401, #"{"status":401}"#)
            case ("GET", "/api/v2/account/me"): (200, #"{"id":"2","username":"u"}"#)
            case ("POST", "/api/v2/auth/refresh"): (200, #"{"access_token":"access-2","refresh_token":"refresh-2","expires_in":28800}"#)
            default: Self.recorded()(method, path, attempt)
            }
        }
        playback.client.refreshToken = "refresh-1"
        let route = try await playback.openRoute(for: try await movieSource(playback), options: Self.options)
        let session = PlaybackSession(itemID: Self.movieID, versionID: "1", handle: route.session) { playback }
        let reporter = session.pinned(to: playback.boundReporter())

        try await playback.client.send(SiloRequest("account/me", scope: .account))
        #expect(playback.client.accessToken == "access-2")
        try await reporter.stop(at: .seconds(22), method: route.method, liveTuner: nil)

        let stop = try #require(wire.sent("DELETE", "/api/v2/playback/\(Self.sessionID)").first)
        #expect(stop.headers["Authorization"] == "Bearer access-2")
        #expect(wire.sent("POST", "/api/v2/auth/refresh").count == 1)
    }

    @Test func siloLiveSessionGetsABoundReporter() throws {
        let container = DependencyContainer(
            keychainService: InMemoryKeychain(),
            httpClient: RecordingHTTPClient(),
            defaults: UserDefaults(suiteName: "silo-bound-\(UUID().uuidString)")!
        )
        let server = JellyfinServer(id: "silo-1", name: "Silo", internalURL: nil,
                                    externalURL: URL(string: "https://silo.example.com"), backend: .silo)
        try container.addServer(server)
        container.pointLive(at: server, url: server.url, token: "access")
        let silo = try #require(container.liveBackend as? SiloBackend)
        silo.client.profileID = Self.profileA

        #expect(container.boundPlaybackService() is SiloPlaybackReporter)
        #expect(container.sessionBoundReportService(for: container.jellyfinPlaybackService) is SiloPlaybackReporter)
    }

    // MARK: Subtitles, markers, previews

    /// Silo publishes the sidecar's URL without `st`; the plan's stream token authorizes it (measured:
    /// 401 without, 200 with).
    @Test func subtitleURLCarriesTheStreamToken() async throws {
        let (_, playback, _) = backend(Self.recorded())
        let source = try await movieSource(playback)
        let track = try #require(source.tracks?.first { $0.kind == .subtitle })
        #expect(playback.subtitleURL(itemID: Self.movieID, versionID: "1", track: track, format: "srt") == nil,
                "no session, no sidecar")
        _ = try await playback.openRoute(for: source, options: Self.options)
        let url = try #require(playback.subtitleURL(itemID: Self.movieID, versionID: "1", track: track, format: "srt"))
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.path == "/api/v2/stream/\(Self.sessionID)/subtitles/0.vtt")
        #expect(parts.queryItems?.first { $0.name == "embedded_stream_index" }?.value == "3")
        #expect(parts.queryItems?.first { $0.name == "st" }?.value == "ST_PLACEHOLDER")
        // The scrub stills read the original file of a direct-play session.
        #expect(playback.streamURL(itemID: Self.movieID, versionID: "1", container: "mkv", isStatic: true)?.path
                == "/api/v2/stream/\(Self.sessionID)")
    }

    @Test func markersMapToSkipSegments() async throws {
        let (_, playback, wire) = backend(Self.recorded())
        // Without a watch answer at hand, the marker route.
        let segments = try await playback.getEpisodeSegments(itemID: Self.episodeID)
        #expect(segments.intro == .seconds(5)..<(.seconds(20)))
        #expect(segments.credits == .seconds(70)..<(.seconds(90)))
        #expect(segments.recap == nil)
        #expect(segments.commercials.isEmpty)
        #expect(wire.sent.map(\.path) == ["/api/v2/markers/items/\(Self.episodeID)"])

        // After the offer read the watch answer, its markers stand in.
        _ = try await playback.offer(PlaybackRequest(itemID: Self.episodeID, userID: Self.profileA,
                                                     capabilities: nil, purpose: .stream))
        let fromWatch = try await playback.getEpisodeSegments(itemID: Self.episodeID)
        #expect(fromWatch == segments)  // markers, watch and the stored list; no marker read for the answer
        #expect(wire.sent.count == 3)

        let watch = try SiloItemMappingTests.decode(SiloWatchDTO.self, "watch-episode")
        let markers = try SiloItemMappingTests.decode(SiloFileMarkersDTO.self, "markers")
        #expect(SiloMediaMapping.segments(watch.versions?.values.first?.markerSegments?.values ?? []) == segments)
        #expect(SiloMediaMapping.segments(markers.markerSegments?.values ?? []) == segments)
    }

    /// Thumbnail i sits on sheet `i / (cols*rows)`, column `i % cols`, row `(i % (cols*rows)) / cols`.
    @Test func trickplayTileMath() async throws {
        let manifest = try SiloItemMappingTests.decode(SiloTrickplayDTO.self, "trickplay")
        let rendition = try #require(SiloMediaMapping.rendition(manifest))
        #expect(rendition.width == 300)
        #expect(rendition.height == 169)
        #expect(rendition.tileWidth == 10)
        #expect(rendition.tileHeight == 8)
        #expect(rendition.thumbnailCount == 95)
        #expect(rendition.interval == .seconds(10))

        let tiles = try #require(TrickplayTileSet(trickplay: ["1": [rendition]], mediaSourceID: "1", targetWidth: 320))
        #expect(tiles.tileCount == 2)
        let last = try #require(tiles.tile(forSeconds: 795))
        #expect(last.tileIndex == 0)
        #expect(last.crop == CGRect(x: 9 * 300, y: 7 * 169, width: 300, height: 169))
        let first = try #require(tiles.tile(forSeconds: 805))
        #expect(first.tileIndex == 1)
        #expect(first.crop.origin == .zero)

        // The detail the player enriches from carries the manifest, and the tiles are its sheets.
        let (backend, playback, _) = backend { method, path, attempt in
            if path == "/api/v2/catalog/items/\(Self.movieID)" { return (200, Self.fixture("silo-movie-detail")) }
            if path == "/api/v2/watch/\(Self.movieID)" {
                return (200, Self.fixture("watch-movie").replacingOccurrences(
                    of: #""trickplay_available": false"#, with: #""trickplay_available": true"#))
            }
            return Self.recorded()(method, path, attempt)
        }
        let detail = try await backend.items.getItemDetail(userID: Self.profileA, itemID: Self.movieID)
        #expect(detail.trickplay?["1"] == [rendition])
        #expect(detail.chapters?.map(\.name) == ["Intro", "Main"])
        #expect(detail.chapters?.map(\.start) == [.zero, .seconds(20)])
        #expect(detail.versions?.first { $0.id == "1" }?.tracks?.contains { $0.kind == .audio } == true)
        let sheet = try #require(playback.trickplayTileURL(itemID: Self.movieID, width: 300, tileIndex: 1))
        #expect(sheet.path == "/api/v2/artwork/trickplay/1/r1/1.jpg")
        #expect(sheet.host == "silo.example.com")
        #expect(playback.trickplayTileURL(itemID: Self.movieID, width: 300, tileIndex: 2) == nil)
    }
}

/// The nested start body checked against Silo's schemas, one level at a time.
enum SiloPlaybackContract {
    nonisolated struct Schema: Decodable {
        let properties: Set<String>
        let required: [String]
    }

    static func declared() throws -> [String: Schema] {
        try JSONDecoder().decode([String: Schema].self, from: SiloItemMappingTests.data("openapi-schemas"))
    }

    /// The keys sent at every object of the body, by the dotted path of schema names Silo checks
    /// them against. `deliveries` is a map, so its values are checked as `DeliveryCapabilityV3`.
    static func keyPaths(_ object: [String: Any], root: String) -> [String: Set<String>] {
        var out: [String: Set<String>] = [root: Set(object.keys)]
        for (key, value) in object {
            guard let child = SiloPlaybackContract.child[root + "." + key] else { continue }
            if key == "deliveries", let map = value as? [String: Any] {
                for case let delivery as [String: Any] in map.values {
                    out.merge(keyPaths(delivery, root: child)) { $0.union($1) }
                }
            } else if let nested = value as? [String: Any] {
                out.merge(keyPaths(nested, root: child)) { $0.union($1) }
            }
        }
        return out
    }

    static let child: [String: String] = [
        "PlaybackStartBody.client_capabilities": "ClientCodecCapabilitiesV3",
        "PlaybackStartBody.client_playback_context": "ClientPlaybackContextV3",
        "ClientCodecCapabilitiesV3.hdr_details": "HDRCapabilitiesV3",
        "ClientPlaybackContextV3.device": "DeviceContextV3",
        "ClientPlaybackContextV3.output": "OutputContextV3",
        "ClientPlaybackContextV3.deliveries": "DeliveryCapabilityV3",
        "DeliveryCapabilityV3.subtitles": "DeliverySubtitleCapabilitiesV3",
        "DeliveryCapabilityV3.hdr_details": "HDRCapabilitiesV3",
    ]
}

/// The player against a backend that opens a session per load, the way Silo does: what happens to a
/// session a reload replaces, and to one the server ended.
@Suite("Player with a session-opening backend", .serialized)
@MainActor
struct SessionOpeningPlayerTests {
    private func makeViewModel(_ backend: SessionLedgerBackend) throws -> PlayerViewModel {
        let item = try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"movie-1","Name":"Movie","Type":"Movie","RunTimeTicks":36000000000}"#.utf8))
        let preferences = PlaybackPreferences(store: UserDefaults(suiteName: "test.silo.player.\(UUID().uuidString)")!)
        let vm = PlayerViewModel(item: item, startFromBeginning: true, playbackService: backend, userID: "user",
                                 preferences: preferences)
        vm.streamingQuality = .original
        return vm
    }

    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// An outage retry, an item recovery or a second start re-enter the resolve and open a new
    /// session. The one it replaces was never handed to a close, so it is released here.
    @Test func supersededSiloSessionIsStopped() async throws {
        let backend = SessionLedgerBackend()
        let vm = try makeViewModel(backend)
        await vm.startPlayback()
        #expect(vm.playSessionID == "session-1")

        vm.resetSessionState(.sameItemReload)
        await vm.startPlayback()
        #expect(vm.playSessionID == "session-2")
        await waitFor { backend.released.contains("session-1") }
        #expect(backend.released == ["session-1"])

        vm.stopPlayback()
        await waitFor { backend.released.contains("session-2") }
        #expect(backend.released == ["session-1", "session-2"])
    }

    /// A teardown while the start is on the wire: the route that comes back is never loaded, and its
    /// session is released instead of left for the server's idle expiry.
    @Test func sessionOpenedDuringTeardownIsReleased() async throws {
        let backend = SessionLedgerBackend()
        backend.holdsOpen = true
        let vm = try makeViewModel(backend)
        let start = Task { await vm.startPlayback() }
        await waitFor { backend.opens.count == 1 }
        vm.stopPlayback()
        backend.holdsOpen = false
        await start.value
        await waitFor { backend.released.contains("session-1") }
        #expect(backend.released == ["session-1"])
    }

    private func playingViewModel(_ backend: SessionLedgerBackend) async throws -> PlayerViewModel {
        let vm = try makeViewModel(backend)
        await vm.startPlayback()
        vm.clearError()
        vm.hasReportedStart = true
        vm.playbackTime = 1234
        vm.isPlaying = true
        return vm
    }

    /// Silo's contract for `paused_timeout_v1`: the client leaves playback with its own notice and
    /// starts no fresh session at the same position. The server kept the resume point.
    @Test func pausedTimeoutLeavesPlaybackWithNotice() async throws {
        let backend = SessionLedgerBackend()
        let vm = try await playingViewModel(backend)
        var closedWith: String?
        vm.onServerEndedPlayback = { closedWith = $0 }
        backend.progressError = .expired

        await vm.reportProgress()
        // The test host runs in the simulator's language, so the expectation reads the catalog too.
        #expect(closedWith == String(localized: "player.notice.pausedTooLong",
                                     defaultValue: "Paused too long, so the server ended playback."))
        #expect(closedWith?.isEmpty == false)
        #expect(vm.serverEndedNotice == closedWith)
        #expect(vm.errorMessage == nil, "a notice, not the error screen")
        #expect(vm.didStopPlayback)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(backend.opens.count == 1, "no fresh session")
    }

    /// PiP, the lock screen, Control Center and the host call the engine's play directly. After the
    /// 410 the engine is already stopped, so none of them can play the closed stream.
    @Test func playAfterPausedTimeoutDoesNotPlayTheDeadStream() async throws {
        let backend = SessionLedgerBackend()
        let vm = try await playingViewModel(backend)
        vm.isPlaying = false
        backend.progressError = .expired
        await vm.reportProgress()

        vm.player.play()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(vm.player.state != .playing)
        #expect(backend.opens.count == 1)
    }

    /// M-5: an administrator's end closes the player with the server's words.
    @Test func endedSessionClosesWithServerMessage() async throws {
        let backend = SessionLedgerBackend()
        let vm = try await playingViewModel(backend)
        var closedWith: String?
        vm.onServerEndedPlayback = { closedWith = $0 }
        backend.progressError = .ended(message: "An administrator ended this session.")

        await vm.reportProgress()
        #expect(closedWith == "An administrator ended this session.")
        #expect(vm.didStopPlayback)
        #expect(backend.opens.count == 1, "an ended session is left, not reopened")
    }

    /// Without the server's words the notice is never blank.
    @Test func endedSessionWithoutMessageUsesTheDefault() async throws {
        for message in [nil, "", "  "] as [String?] {
            let backend = SessionLedgerBackend()
            let vm = try await playingViewModel(backend)
            var closedWith: String?
            vm.onServerEndedPlayback = { closedWith = $0 }
            backend.progressError = .ended(message: message)
            await vm.reportProgress()
            #expect(closedWith == String(localized: "player.notice.serverEnded",
                                         defaultValue: "The server ended playback."))
            #expect(closedWith?.trimmingCharacters(in: .whitespaces).isEmpty == false)
        }
    }

    /// I-3: a rung, track or episode switch replaced the session while its report was on the wire.
    /// The old session's "gone" answer says nothing about the new one.
    @Test func staleSessionGoneDoesNotStopCurrentSession() async throws {
        let backend = SessionLedgerBackend()
        let vm = try await playingViewModel(backend)
        var closed = false
        vm.onServerEndedPlayback = { _ in closed = true }
        backend.progressError = .expired
        backend.holdsProgress = true
        let report = Task { await vm.reportProgress() }
        await waitFor { backend.progressCalls == 1 }

        vm.resetSessionState(.sameItemReload)
        vm.playSessionID = "session-9"
        vm.startProgressReporting()
        backend.holdsProgress = false
        await report.value

        #expect(!closed)
        #expect(vm.serverEndedNotice == nil)
        #expect(!vm.didStopPlayback)
        #expect(vm.progressTimer != nil, "the current session's heartbeat keeps running")
        vm.stopPlayback()
    }

    /// A 404 is a session the server lost (a restart, an idle expiry while the reports were held).
    /// Silo's protocol recovers it with one new attempt at the saved position, without a notice.
    @Test func expiredSessionReopensAtPosition() async throws {
        let backend = SessionLedgerBackend()
        let vm = try await playingViewModel(backend)
        var closed = false
        vm.onServerEndedPlayback = { _ in closed = true }
        backend.progressError = .lost

        await vm.reportProgress()
        await waitFor { backend.opens.count == 2 }
        #expect(backend.opens.count == 2)
        #expect(backend.opens.last?.startPosition == .seconds(1234))
        #expect(!closed)
        #expect(vm.serverEndedNotice == nil)
        #expect(!vm.didStopPlayback)
        vm.stopPlayback()
    }

    /// A paused viewer stays paused on the recovered session.
    @Test func lostSessionWhilePausedReopensPaused() async throws {
        let backend = SessionLedgerBackend()
        let vm = try await playingViewModel(backend)
        vm.isPlaying = false
        backend.progressError = .lost
        await vm.reportProgress()
        #expect(vm.pausesAfterReopen)
        await waitFor { backend.opens.count == 2 }
        #expect(backend.opens.last?.startPosition == .seconds(1234))
        vm.stopPlayback()
    }

    /// One attempt: a recovery whose new session cannot open leaves with the notice.
    @Test func lostSessionReopenThatCannotOpenLeaves() async throws {
        let backend = SessionLedgerBackend()
        let vm = try await playingViewModel(backend)
        var closedWith: String?
        vm.onServerEndedPlayback = { closedWith = $0 }
        backend.progressError = .lost
        backend.refusesOpensAfter = 1

        await vm.reportProgress()
        await waitFor { closedWith != nil }
        #expect(closedWith == PlayerViewModel.serverEndedDefaultNotice)
        #expect(backend.opens.count == 2, "one new attempt, not a loop")
        #expect(vm.didStopPlayback)
    }

    @Test func staleSession404IsIgnored() async throws {
        let backend = SessionLedgerBackend()
        let vm = try await playingViewModel(backend)
        backend.progressError = .lost
        backend.holdsProgress = true
        let report = Task { await vm.reportProgress() }
        await waitFor { backend.progressCalls == 1 }
        vm.resetSessionState(.sameItemReload)
        vm.playSessionID = "session-9"
        backend.holdsProgress = false
        await report.value
        try? await Task.sleep(for: .milliseconds(100))
        #expect(backend.opens.count == 1, "no reopen for a session that was already replaced")
        #expect(!vm.recoversLostSession)
        vm.stopPlayback()
    }

    /// N-2: under a remux that starts 1800 s in, the bar, the labels, the next-episode window and a
    /// scrub all read item time.
    @Test func remuxClockFeedsEveryConsumerInItemTime() async throws {
        let backend = SessionLedgerBackend()
        let vm = try makeViewModel(backend)
        await vm.startPlayback()
        vm.clearError()
        vm.isPlaying = true
        vm.streamTimeline = StreamTimeline(origin: .seconds(1800), isGrowing: true, itemDuration: .seconds(5400))

        vm.applyClockTick(time: 2700)
        #expect(vm.playbackTime == 2700)
        #expect(abs(vm.progress - 0.5) < 0.001)
        #expect(vm.currentTime == vm.formatSeconds(2700))
        #expect(vm.remainingTime == "-" + vm.formatSeconds(2700))
        #expect(vm.remainingSeconds == 2700)
        #expect(vm.currentPosition == .seconds(2700), "reports carry the origin")

        // A small nudge forward starts from item time, so it lands past the origin, not before it.
        vm.seekJump(seconds: 10)
        vm.commitScrub()
        await waitFor { backend.opens.count == 2 }
        let target = try #require(backend.opens.last?.startPosition).inSeconds
        #expect(abs(target - 2710) < 1)
        vm.stopPlayback()
    }

    @Test func remuxNextEpisodeWindowReadsItemTime() async throws {
        let backend = SessionLedgerBackend()
        let vm = try makeViewModel(backend)
        await vm.startPlayback()
        vm.clearError()
        vm.isPlaying = true
        vm.streamTimeline = StreamTimeline(origin: .seconds(1800), isGrowing: true, itemDuration: .seconds(5400))
        vm.nextEpisode = try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"ep-2","Name":"Next","Type":"Episode"}"#.utf8))

        vm.applyClockTick(time: 4800)
        #expect(!vm.showNextEpisodeOverlay, "item 4800 s of 5400: outside the end window")
        vm.applyClockTick(time: 5400 - 20)
        #expect(vm.remainingSeconds == 20)
        #expect(vm.showNextEpisodeOverlay, "20 s before the item's end")
        vm.stopPlayback()
    }

    /// The picture-area scan samples the item-time stills URL, so it reads the item clock and the
    /// item's length, not the remux stream's (final review F10).
    @Test func remuxPictureAreaScanReadsItemTime() async throws {
        let backend = SessionLedgerBackend()
        let vm = try makeViewModel(backend)
        await vm.startPlayback()
        vm.streamTimeline = StreamTimeline(origin: .seconds(3600), isGrowing: true, itemDuration: .seconds(5400))
        vm.applyClockTick(time: 3610)
        #expect(vm.pictureAreaPlayhead == 3610)
        #expect(vm.pictureAreaDuration == 5400)
        vm.stopPlayback()
    }

    /// The AVKit and remote ±10 s skip goes through the item-time seek: a skip back past the
    /// remux's start reopens there instead of clamping at the stream's zero.
    @Test func remuxSkipBackPastTheOriginReopens() async throws {
        let backend = SessionLedgerBackend()
        let vm = try makeViewModel(backend)
        await vm.startPlayback()
        vm.clearError()
        vm.streamTimeline = StreamTimeline(origin: .seconds(1800), isGrowing: true, itemDuration: .seconds(5400))
        vm.applyClockTick(time: 1805)
        await vm.seekRelative(by: -10)
        await waitFor { backend.opens.count == 2 }
        #expect(backend.opens.last?.startPosition == .seconds(1795))
        vm.stopPlayback()
    }

    /// N-10: one recovery per item, three per launch. Past that the player leaves.
    @Test func lostSessionRecoveriesAreCapped() async throws {
        let backend = SessionLedgerBackend()
        let vm = try await playingViewModel(backend)
        var closedWith: String?
        vm.onServerEndedPlayback = { closedWith = $0 }
        backend.progressError = .lost

        await vm.reportProgress()
        await waitFor { backend.opens.count == 2 }
        #expect(closedWith == nil)
        vm.clearError()
        vm.hasReportedStart = true
        vm.playbackTime = 1300
        vm.isPlaying = true
        await vm.reportProgress()
        #expect(closedWith == PlayerViewModel.serverEndedDefaultNotice, "the second loss on one item leaves")
        #expect(backend.opens.count == 2)

        let other = SessionLedgerBackend()
        let next = try await playingViewModel(other)
        var nextClosed: String?
        next.onServerEndedPlayback = { nextClosed = $0 }
        next.lostRecoveriesThisLaunch = PlayerViewModel.lostRecoveriesPerLaunch
        other.progressError = .lost
        await next.reportProgress()
        #expect(nextClosed == PlayerViewModel.serverEndedDefaultNotice, "the launch's budget is spent")
        #expect(other.opens.count == 1)
    }

    /// I-4: a copy remux started at the resume point. The engine starts at the plan's player start,
    /// and a seek before the stream's start, or past what it has produced, opens a new stream there.
    @Test func remuxStartedMidFileSeeksThroughItsTimeline() async throws {
        let backend = SessionLedgerBackend()
        let vm = try makeViewModel(backend)
        await vm.startPlayback()
        vm.streamTimeline = StreamTimeline(origin: .seconds(600), isGrowing: true, itemDuration: .seconds(5400))
        #expect(vm.effectiveDuration == 5400, "the item's length, not the produced part")

        await vm.seekItem(to: 3000)
        await waitFor { backend.opens.count == 2 }
        #expect(backend.opens.last?.startPosition == .seconds(3000))

        vm.streamTimeline = StreamTimeline(origin: .seconds(600), isGrowing: true, itemDuration: nil)
        await vm.seekItem(to: 100)
        await waitFor { backend.opens.count == 3 }
        #expect(backend.opens.last?.startPosition == .seconds(100))
        vm.stopPlayback()
    }

    /// A seek before the remux's start that the engine reports (AVKit, Control Center, the lock
    /// screen) opens a new stream at the target, like the app's own scrub there. The
    /// subscription lives as long as the player, so it answers even without a loaded session.
    @Test func engineGapSeekReopens() async throws {
        let backend = SessionLedgerBackend()
        let vm = try makeViewModel(backend)
        await vm.startPlayback()
        vm.clearError()
        vm.streamTimeline = StreamTimeline(origin: .seconds(1800), isGrowing: true, itemDuration: .seconds(5400))
        vm.player.timelineGapSeek.send(1200)
        await waitFor { backend.opens.count == 2 }
        #expect(backend.opens.last?.startPosition == .seconds(1200))
        vm.stopPlayback()
    }

    /// The reopen's plan brings its own origin, and that one is what the next load hands the engine.
    @Test func reopenCarriesNewOrigin() async throws {
        let backend = SessionLedgerBackend()
        backend.timelines = [
            StreamTimeline(origin: .seconds(600), isGrowing: true, itemDuration: .seconds(5400)),
            StreamTimeline(origin: .seconds(1800), isGrowing: true, itemDuration: .seconds(5400)),
        ]
        let vm = try makeViewModel(backend)
        await vm.startPlayback()
        vm.clearError()
        #expect(vm.streamTimeline?.origin == .seconds(600))
        await vm.seekItem(to: 1850)
        await waitFor { backend.opens.count == 2 && vm.streamTimeline?.origin == .seconds(1800) }
        #expect(PlayerViewModel.loadTimelineOrigin(vm.streamTimeline) == 1800)
        vm.stopPlayback()
    }

    /// M-6: under Silo's remux every subtitle is a sidecar of the plan, embedded ones included.
    @Test func remuxServesEmbeddedSubtitlesAsSidecars() async throws {
        let backend = SessionLedgerBackend()
        backend.subtitlesAsSidecars = true
        let vm = try makeViewModel(backend)
        await vm.startPlayback()
        let embedded = MediaTrack(index: 3, kind: .subtitle, codec: "subrip", language: "en", isExternal: false)
        #expect(vm.activePlayMethod == .directStream)
        #expect(PlayerViewModel.servedAsSidecar(embedded, playMethod: vm.subtitlePlayMethod))
        vm.stopPlayback()

        let plain = try makeViewModel(SessionLedgerBackend())
        await plain.startPlayback()
        #expect(!PlayerViewModel.servedAsSidecar(embedded, playMethod: plain.subtitlePlayMethod))
        plain.stopPlayback()
    }
}

/// Opens a numbered session per `openRoute` on a closed local port, so the load fails at once, and
/// records which sessions were released (`stopTranscode`) and what each open asked for.
final class SessionLedgerBackend: MediaPlaybackBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var _opens: [RouteOpenOptions] = []
    private var _released: [String] = []
    var holdsOpen = false
    var holdsProgress = false
    /// Opens past this many throw, the way a server that cannot plan answers.
    var refusesOpensAfter: Int?
    var subtitlesAsSidecars = false
    /// The timeline of each opened route in turn; past the list, none.
    var timelines: [StreamTimeline?] = []
    var progressError: PlaybackSessionEnded?
    private var _progressCalls = 0
    var progressCalls: Int { lock.withLock { _progressCalls } }

    var opens: [RouteOpenOptions] { lock.withLock { _opens } }
    var released: [String] { lock.withLock { _released } }

    var baseURL: URL? { URL(string: "http://127.0.0.1:9") }

    func offer(_ request: PlaybackRequest) async throws -> PlaybackOffer {
        let source = OfferedSource(version: MediaVersion(id: "file-1", container: "mkv"),
                                   recipe: PlaybackRouteRecipe(method: .directPlay, payload: ["file": "1"]))
        return PlaybackOffer(sources: [source], session: nil)
    }

    func route(for source: OfferedSource) -> PlaybackRoute? { nil }

    func openRoute(for source: OfferedSource, options: RouteOpenOptions) async throws -> PlaybackRoute {
        let number = lock.withLock { _opens.append(options); return _opens.count }
        if let refusesOpensAfter, number > refusesOpensAfter { throw RouteOpenError.noRoute }
        while holdsOpen { try? await Task.sleep(for: .milliseconds(10)) }
        return PlaybackRoute(url: URL(string: "http://127.0.0.1:9/stream/\(number)")!,
                             method: subtitlesAsSidecars ? .directStream : .directPlay,
                             session: PlaybackSessionHandle(rawValue: "session-\(number)"),
                             timeline: number <= timelines.count ? timelines[number - 1] : nil,
                             subtitlesAsSidecars: subtitlesAsSidecars)
    }

    func transcodeURL(for source: OfferedSource) -> URL? { nil }
    func awaitRouteProof() async throws {}

    func reportStart(_ event: PlaybackEvent) async throws {}
    func reportProgress(_ event: PlaybackEvent) async throws {
        lock.withLock { _progressCalls += 1 }
        while holdsProgress { try? await Task.sleep(for: .milliseconds(10)) }
        if let progressError { throw progressError }
    }
    func reportStop(_ event: PlaybackEvent) async throws {}
    func stopTranscode(_ session: PlaybackSessionHandle) async throws {
        lock.withLock { _released.append(session.rawValue) }
    }
    func getSeasons(seriesID: String, userID: String) async throws -> [MediaItem] { [] }
    func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> [MediaItem] { [] }
    func getEpisodeSegments(itemID: String) async throws -> SkipSegments { .none }
    func streamURL(itemID: String, versionID: String, container: String?, isStatic: Bool) -> URL? { nil }
    func audioStreamURL(itemID: String, versionID: String, container: String?) -> URL? { nil }
    func subtitleURL(itemID: String, versionID: String, track: MediaTrack, format: String) -> URL? { nil }
    func trickplayTileURL(itemID: String, width: Int, tileIndex: Int) -> URL? { nil }
    func searchRemoteSubtitles(itemID: String, versionID: String, language: String) async throws -> [RemoteSubtitleCandidate] { [] }
    func downloadRemoteSubtitle(itemID: String, versionID: String, candidate: RemoteSubtitleCandidate) async throws -> MediaTrack? { nil }
    func deleteSubtitle(itemID: String, index: Int) async throws {}
    func transcodeURL(relativePath: String) -> URL? { nil }
}

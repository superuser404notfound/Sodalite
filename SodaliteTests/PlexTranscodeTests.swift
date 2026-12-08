import AetherEngine
import Foundation
import Testing
@testable import Sodalite

/// Playback through Plex's universal transcoder: the load asks the decision, then plays
/// `start.m3u8` with the same parameters; the offer and the warm open nothing; a refused decision
/// leaves with the server's words; a pause under a transcode keeps the session alive with pings.
@Suite("Plex transcode", .serialized)
@MainActor
struct PlexTranscodeTests {
    private static let lan = URL(string: "http://10.0.0.5:32400")!
    private nonisolated static let decisionPath = "/video/:/transcode/universal/decision"
    private nonisolated static let empty = PlexTVStub.Answer(body: Data(#"{"MediaContainer":{"size":0}}"#.utf8))

    private nonisolated static func fixture(_ name: String) -> PlexTVStub.Answer {
        PlexTVStub.Answer(body: (try? ServerProbeBackendTests.fixture(name)) ?? Data())
    }

    private nonisolated static func answers(decision: String = "plex-decision-transcode")
        -> @Sendable (PlexTVStub.Sent) -> PlexTVStub.Answer {
        { sent in
            switch sent.path {
            case "/library/metadata/1": fixture("plex-movie-detail")
            case decisionPath: fixture(decision)
            default: empty
            }
        }
    }

    /// The engine without Matroska: the test movie (an mkv) then needs the transcoder.
    private static let noMKV: PlaybackCapabilities = {
        var capabilities = PlaybackCapabilities.aetherEngine()
        capabilities.videoContainers.removeAll { $0 == "mkv" || $0 == "matroska" }
        return capabilities
    }()

    private struct Rig {
        let service: PlexPlaybackService
        let client: PlexClient
        let gate: RouteGate
        let stub: PlexTVStub
    }

    private func rig(base: URL = lan, proved: Bool = true, connections: [PlexConnection] = [],
                     capabilities: PlaybackCapabilities = .aetherEngine(),
                     keepAlive: PlexTranscodeKeepAlive = PlexTranscodeKeepAlive(),
                     stub: PlexTVStub = PlexTVStub(answers())) -> Rig {
        let client = PlexClient(httpClient: stub, deviceID: "device-1")
        client.baseURL = base
        client.accessToken = "server-token"
        client.connections = connections
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        if proved {
            gate.record(base, identity: .matches, epoch: gate.epoch)
            gate.settle(epoch: gate.epoch)
        }
        client.routeGate = gate
        let items = PlexItemService(catalog: PlexCatalog(client: client, serverID: PlexTestData.serverOne))
        let service = PlexPlaybackService(client: client, items: items, engineCapabilities: { capabilities },
                                          keepAlive: keepAlive)
        return Rig(service: service, client: client, gate: gate, stub: stub)
    }

    private func value(_ name: String, in items: [URLQueryItem]) -> String? {
        items.first { $0.name == name }?.value
    }

    /// The movie's only source, read straight from the fixture so no request goes out for it.
    private func source(_ capabilities: PlaybackCapabilities = noMKV) throws -> OfferedSource {
        let data = try ServerProbeBackendTests.fixture("plex-movie-detail")
        let detail = try JSONDecoder().decode(PlexContainer<PlexMediaContainerDTO>.self, from: data).mediaContainer.metadata[0]
        return try #require(PlexMediaMapping.sources(detail, capabilities: capabilities).first)
    }

    private func options(start: Duration? = nil, quality: StreamingQuality = .original,
                         audio: Int? = nil, subtitle: Int? = nil) -> RouteOpenOptions {
        RouteOpenOptions(startPosition: start, audioTrack: audio, subtitleTrack: subtitle, quality: quality)
    }

    /// The test movie plus a PGS (container index 4, stream 5), an ASS (5, stream 6) and an external
    /// SRT (stream 7). The fixture itself has two audios (indices 1, 2; streams 2, 3) and an
    /// embedded SRT (index 3, stream 4).
    private func richSource(_ capabilities: PlaybackCapabilities = noMKV) throws -> OfferedSource {
        let data = try ServerProbeBackendTests.fixture("plex-movie-detail")
        var root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var container = try #require(root["MediaContainer"] as? [String: Any])
        var metadata = try #require(container["Metadata"] as? [[String: Any]])
        var media = try #require(metadata[0]["Media"] as? [[String: Any]])
        var parts = try #require(media[0]["Part"] as? [[String: Any]])
        var streams = try #require(parts[0]["Stream"] as? [[String: Any]])
        streams.append(["id": 5, "streamType": 3, "codec": "pgs", "index": 4, "languageCode": "eng"])
        streams.append(["id": 6, "streamType": 3, "codec": "ass", "index": 5, "languageCode": "deu"])
        streams.append(["id": 7, "streamType": 3, "codec": "srt", "key": "/library/streams/7", "languageCode": "fra"])
        parts[0]["Stream"] = streams
        media[0]["Part"] = parts
        metadata[0]["Media"] = media
        container["Metadata"] = metadata
        root["MediaContainer"] = container
        let rich = try JSONSerialization.data(withJSONObject: root)
        let detail = try JSONDecoder().decode(PlexContainer<PlexMediaContainerDTO>.self, from: rich).mediaContainer.metadata[0]
        return try #require(PlexMediaMapping.sources(detail, capabilities: capabilities).first)
    }

    private nonisolated static let choicePath = "/library/parts/1"

    // MARK: Request building

    @Test func profileExtraFromEngineCapabilities() {
        let extra = PlexTranscode.profileExtra(from: .aetherEngine(), bitrateCapKbps: 8000)
        #expect(extra.hasPrefix("add-settings(DirectPlayStreamSelection=true)+"))
        #expect(extra.contains(
            "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mp4&videoCodec=hevc,h264&audioCodec=aac,ac3,eac3,mp3)"))
        #expect(extra.contains(
            "add-transcode-target(type=subtitleProfile&context=streaming&protocol=hls&container=webvtt&subtitleCodec=webvtt)"))
        #expect(extra.contains(
            "add-limitation(scope=videoCodec&scopeName=*&type=upperBound&name=video.bitrate&value=8000&replace=true)"))
        #expect(!PlexTranscode.profileExtra(from: .aetherEngine(), bitrateCapKbps: nil).contains("add-limitation"))

        // An audio codec the engine does not list is not asked for.
        var noMP3 = PlaybackCapabilities.aetherEngine()
        noMP3.audioCodecs.removeAll { $0 == "mp3" }
        #expect(PlexTranscode.profileExtra(from: noMP3, bitrateCapKbps: nil).contains("audioCodec=aac,ac3,eac3)"))

        // On the wire `( ) * ' !` go percent-encoded, like every other reserved character.
        let wire = HTTPClient.percentEncoded([URLQueryItem(name: "X-Plex-Client-Profile-Extra", value: extra + "'!")])
        let encoded = try? #require(wire?.first?.value)
        #expect(encoded?.contains("%28") == true)
        #expect(encoded?.contains("%29") == true)
        #expect(encoded?.contains("%2A") == true)
        #expect(encoded?.contains("%27%21") == true)
        #expect(encoded?.contains("(") == false)
    }

    @Test func openRouteAsksDecisionThenStart() async throws {
        let rig = rig(capabilities: Self.noMKV)
        let source = try source()
        #expect(source.recipe.method == .transcode)
        #expect(source.recipe[plex: .mediaIndex] == "0")
        #expect(source.recipe[plex: .partIndex] == "0")

        let route = try await rig.service.openRoute(for: source, options: options(start: .seconds(30)))

        #expect(rig.stub.sent.map(\.route) == ["PUT \(Self.choicePath)", "GET \(Self.decisionPath)"],
                "the stream choice and the decision; the engine fetches the playlist")
        let decision = try #require(rig.stub.sent.last)
        #expect(decision.route == "GET \(Self.decisionPath)")
        let session = try #require(route.session?.rawValue)
        #expect(UUID(uuidString: session) != nil && session == session.lowercased())
        #expect(value("path", in: decision.query) == "/library/metadata/1")
        #expect(value("mediaIndex", in: decision.query) == "0")
        #expect(value("partIndex", in: decision.query) == "0")
        #expect(value("protocol", in: decision.query) == "hls")
        #expect(value("directPlay", in: decision.query) == "0")
        #expect(value("session", in: decision.query) == session)
        #expect(value("X-Plex-Session-Identifier", in: decision.query) == session)
        #expect(value("offset", in: decision.query) == "30")
        #expect(value("subtitles", in: decision.query) == "none")
        #expect(value("X-Plex-Client-Profile-Extra", in: decision.query)
                == PlexTranscode.profileExtra(from: Self.noMKV, bitrateCapKbps: nil))
        #expect(decision.headers["X-Plex-Platform"] == "Generic")
        #expect(decision.headers["X-Plex-Client-Profile-Name"] == "Generic")
        #expect(decision.token == "server-token")
        #expect(value("X-Plex-Token", in: decision.query) == nil, "the decision carries the token in its header")

        // The playlist: the verified base, the same parameters, the token in the query.
        #expect(route.url.absoluteString.hasPrefix("http://10.0.0.5:32400/video/:/transcode/universal/start.m3u8?"))
        let parts = try #require(URLComponents(url: route.url, resolvingAgainstBaseURL: false))
        let startQuery = try #require(parts.queryItems)
        for item in decision.query {
            #expect(value(item.name, in: startQuery) == item.value, "\(item.name) differs")
        }
        #expect(value("X-Plex-Token", in: startQuery) == "server-token")
        #expect(route.url.absoluteString.contains("%28"), "the profile's parentheses go percent-encoded")
        #expect(route.servesHLSPlaylist)
        #expect(route.subtitlesAsSidecars)
        // Video and audio are copied in the measured decision (a 1.2 Mbit/s file under a 2 Mbit/s cap).
        #expect(route.method == .directStream)
    }

    @Test func anEncodeDecisionIsATranscode() async throws {
        let rig = rig(capabilities: Self.noMKV, stub: PlexTVStub(Self.answers(decision: "plex-decision-encode")))
        let route = try await rig.service.openRoute(for: try source(), options: options())
        #expect(route.method == .transcode)
        #expect(route.servesHLSPlaylist)
    }

    @Test func offerOpensNothing() async throws {
        let rig = rig(capabilities: Self.noMKV)
        let offer = try await rig.service.offer(PlaybackRequest(
            itemID: "1", userID: "u", capabilities: .aetherEngine(), purpose: .stream))
        let source = try #require(offer.sources.first)
        #expect(source.recipe.method == .transcode)
        #expect(rig.service.route(for: source) == nil, "a warm or a prefetch starts no transcode")
        // `start.m3u8` alone starts a transcoder on the server (measured on PMS 1.43.6), so the
        // codec probe gets no URL to fetch.
        #expect(rig.service.transcodeURL(for: source) == nil)
        #expect(rig.stub.sent.map(\.route) == ["GET /library/metadata/1"])
    }

    @Test func rungAlwaysTranscodes() async throws {
        let rig = rig()
        let source = try source(.aetherEngine())
        #expect(source.recipe.method == .directPlay)
        let route = try await rig.service.openRoute(for: source, options: options(quality: .mbps4))
        let decision = try #require(rig.stub.sent.last)
        #expect(decision.path == Self.decisionPath)
        #expect(value("directPlay", in: decision.query) == "0")
        #expect(value("X-Plex-Client-Profile-Extra", in: decision.query)?.contains(
            "add-limitation(scope=videoCodec&scopeName=*&type=upperBound&name=video.bitrate&value=4000&replace=true)") == true)
        #expect(route.url.path().hasSuffix("start.m3u8"))

        // Original stays a direct play and asks nothing.
        let direct = try await rig.service.openRoute(for: source, options: options())
        #expect(direct.method == .directPlay)
        #expect(rig.stub.sent.count == 2)
    }

    // MARK: Review focus

    /// Review Focus 1. The decision was measured on the local PMS with the profile sent
    /// percent-encoded in a header, which it does not read: `generalDecisionCode` 2000, transcode 4005.
    @Test func decisionErrorShowsServerTextWithoutRetry() async throws {
        let rig = rig(capabilities: Self.noMKV, stub: PlexTVStub(Self.answers(decision: "plex-decision-refused")))
        await #expect(throws: RouteOpenError.refused(message: "Neither direct play nor conversion is available.")) {
            _ = try await rig.service.openRoute(for: try source(), options: options())
        }
        #expect(rig.stub.sent.filter { $0.path == Self.decisionPath }.count == 1)

        // In the player: it leaves once with the server's words, no error screen, no second ask.
        let refusing = self.rig(capabilities: Self.noMKV, stub: PlexTVStub(Self.answers(decision: "plex-decision-refused")))
        let vm = try Self.viewModel(refusing.service)
        var closedWith: [String] = []
        vm.onServerEndedPlayback = { closedWith.append($0) }
        await vm.startPlayback()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(closedWith == ["Neither direct play nor conversion is available."])
        #expect(vm.errorMessage == nil)
        #expect(vm.didStopPlayback)
        #expect(refusing.stub.sent.filter { $0.path == Self.decisionPath }.count == 1)
    }

    /// Review Focus 2.
    @Test func transcodeWaitsForIdentityProof() async throws {
        let rig = rig(proved: false, capabilities: Self.noMKV)
        let source = try source()
        let service = rig.service
        let open = Task { try await service.openRoute(for: source, options: options()) }
        for _ in 0..<20 { await Task.yield() }
        #expect(rig.stub.sent.isEmpty, "nothing goes to an address that has not proved itself")
        rig.gate.record(Self.lan, identity: .matches, epoch: rig.gate.epoch)
        let route = try await open.value
        #expect(rig.stub.sent.map(\.path) == [Self.choicePath, Self.decisionPath])
        #expect(rig.stub.sent.allSatisfy { $0.token == "server-token" })
        #expect(route.url.host() == "10.0.0.5")

        // The resolve ends without a proof: the open gives up without a request.
        let refused = self.rig(proved: false, capabilities: Self.noMKV)
        refused.gate.settle(epoch: refused.gate.epoch)
        await #expect(throws: RouteOpenError.noRoute) {
            _ = try await refused.service.openRoute(for: source, options: options())
        }
        #expect(refused.stub.sent.isEmpty)
    }

    /// Review Focus 3.
    @Test func pausedTranscodePingsUntilClose() async throws {
        let ticker = ManualTicker()
        let rig = rig(capabilities: Self.noMKV, keepAlive: PlexTranscodeKeepAlive(sleep: { try await ticker.sleep($0) }))
        let source = try source()
        let route = try await rig.service.openRoute(for: source, options: options())
        let handle = try #require(route.session)
        let session = PlaybackSession(itemID: "1", versionID: source.id, handle: handle) { rig.service }
            .pinned(to: rig.service)
        let pings = { rig.stub.sent.filter { $0.path == "/video/:/transcode/universal/ping" } }

        try await session.start(at: .zero, method: route.method)
        try await session.progress(at: .seconds(10), isPaused: true, method: route.method)
        try await waitUntil { ticker.sleepers == 1 }
        #expect(pings().isEmpty, "the first ping comes one interval after the pause")
        ticker.tick()
        try await waitUntil { pings().count == 1 && ticker.sleepers == 1 }
        // The player keeps reporting the pause every 10 s; that does not start a second loop.
        try await session.progress(at: .seconds(10), isPaused: true, method: route.method)
        ticker.tick()
        try await waitUntil { pings().count == 2 && ticker.sleepers == 1 }
        #expect(ticker.requested.allSatisfy { $0 == .seconds(30) })
        #expect(pings().allSatisfy { value("session", in: $0.query) == handle.rawValue && $0.token == "server-token" })

        // Play stops it.
        try await session.progress(at: .seconds(10), isPaused: false, method: route.method)
        try await waitUntil { ticker.sleepers == 0 }
        ticker.tick()
        for _ in 0..<20 { await Task.yield() }
        #expect(pings().count == 2)

        // Paused again, then closed: the stopped timeline, then the transcoder's stop, then silence.
        try await session.progress(at: .seconds(12), isPaused: true, method: route.method)
        try await waitUntil { ticker.sleepers == 1 }
        try await session.stop(at: .seconds(12), method: route.method, liveTuner: nil)
        try await waitUntil { ticker.sleepers == 0 }
        ticker.tick()
        for _ in 0..<20 { await Task.yield() }
        #expect(pings().count == 2)
        let tail = rig.stub.sent.suffix(2)
        #expect(tail.first?.path == "/:/timeline" && tail.first.flatMap { value("state", in: $0.query) } == "stopped")
        #expect(tail.last?.path == "/video/:/transcode/universal/stop")
        #expect(tail.last.flatMap { value("session", in: $0.query) } == handle.rawValue)

        // The teardown's kill after the stop sends nothing twice.
        try await session.stopTranscode()
        #expect(rig.stub.sent.filter { $0.path == "/video/:/transcode/universal/stop" }.count == 1)
    }

    /// A paused session nobody reports on any more (the player went without a close) is let go
    /// after `quietLimit` pings.
    @Test func keepAliveGivesUpWithoutReports() async throws {
        let ticker = ManualTicker()
        let rig = rig(capabilities: Self.noMKV, keepAlive: PlexTranscodeKeepAlive(sleep: { try await ticker.sleep($0) }))
        let route = try await rig.service.openRoute(for: try source(), options: options())
        let session = PlaybackSession(itemID: "1", versionID: "1", handle: route.session) { rig.service }
        try await session.progress(at: .seconds(5), isPaused: true, method: route.method)
        for _ in 0..<PlexTranscodeKeepAlive.quietLimit {
            try await waitUntil { ticker.sleepers == 1 }
            ticker.tick()
        }
        let pings = { rig.stub.sent.filter { $0.path == "/video/:/transcode/universal/ping" }.count }
        try await waitUntil { pings() == PlexTranscodeKeepAlive.quietLimit }
        try await waitUntil { !rig.service.keepAlive.isPinging(route.session?.rawValue ?? "") }
        #expect(ticker.sleepers == 0)
        ticker.tick()
        for _ in 0..<20 { await Task.yield() }
        #expect(pings() == PlexTranscodeKeepAlive.quietLimit)
    }

    /// A session a reload replaced before it reported still has a transcoder running.
    @Test func aReleasedTranscodeIsStopped() async throws {
        let rig = rig(capabilities: Self.noMKV)
        let route = try await rig.service.openRoute(for: try source(), options: options())
        try await rig.service.stopTranscode(try #require(route.session))
        #expect(rig.stub.sent.map(\.path) == [Self.choicePath, Self.decisionPath, "/video/:/transcode/universal/stop"])
    }

    @Test func aFailedTranscoderStopIsNotFatal() async throws {
        let stub = PlexTVStub { sent in
            sent.path == "/video/:/transcode/universal/stop" ? PlexTVStub.Answer(status: 500) : Self.answers()(sent)
        }
        let rig = rig(capabilities: Self.noMKV, stub: stub)
        let route = try await rig.service.openRoute(for: try source(), options: options())
        let session = PlaybackSession(itemID: "1", versionID: "1", handle: route.session) { rig.service }
        try await session.progress(at: .seconds(5), isPaused: false, method: route.method)
        try await session.stop(at: .seconds(6), method: route.method, liveTuner: nil)
    }

    // MARK: Paywall

    @Test func transcodeForbiddenOffLanShowsPaywall() async throws {
        let remote = URL(string: "https://203-0-113-5.abc.plex.direct:32400")!
        let rig = rig(base: remote, connections: [PlexConnection(uri: remote, isLocal: false, isRelay: false, isIPv6: false)])
        let route = PlaybackRoute(url: remote.appendingPathComponent("video/:/transcode/universal/start.m3u8"),
                                  method: .transcode)
        #expect(rig.service.notice(forRefusal: 403, of: route) == PlayerNotice.plexPassNeededAwayFromHome)

        let local = self.rig(connections: [PlexConnection(uri: Self.lan, isLocal: true, isRelay: false, isIPv6: false)])
        let lanRoute = PlaybackRoute(url: Self.lan.appendingPathComponent("video/:/transcode/universal/start.m3u8"),
                                     method: .transcode)
        #expect(local.service.notice(forRefusal: 403, of: lanRoute) == nil)

        // The decision itself refused away from home: the same notice, and no retry.
        let forbidding = PlexTVStub { sent in
            sent.path == Self.decisionPath ? PlexTVStub.Answer(status: 403) : Self.answers()(sent)
        }
        let away = self.rig(base: remote, connections: [PlexConnection(uri: remote, isLocal: false, isRelay: false, isIPv6: false)],
                            capabilities: Self.noMKV, stub: forbidding)
        await #expect(throws: RouteOpenError.refused(message: PlayerNotice.plexPassNeededAwayFromHome)) {
            _ = try await away.service.openRoute(for: try source(), options: options())
        }
        #expect(forbidding.sent.filter { $0.path == Self.decisionPath }.count == 1)

        // On the server's own network the 403 stays an ordinary error.
        let home = self.rig(connections: [PlexConnection(uri: Self.lan, isLocal: true, isRelay: false, isIPv6: false)],
                            capabilities: Self.noMKV, stub: PlexTVStub { sent in
            sent.path == Self.decisionPath ? PlexTVStub.Answer(status: 403) : Self.answers()(sent)
        })
        await #expect(throws: APIError.self) {
            _ = try await home.service.openRoute(for: try source(), options: options())
        }
    }

    // MARK: Track picks

    @Test func transcodeOpenWritesStreamChoiceFirst() async throws {
        let rig = rig(capabilities: Self.noMKV)
        let source = try richSource()
        _ = try await rig.service.openRoute(for: source, options: options(audio: 2, subtitle: 3))
        #expect(rig.stub.sent.map(\.route) == ["PUT \(Self.choicePath)", "GET \(Self.decisionPath)"])
        let choice = try #require(rig.stub.sent.first)
        #expect(value("audioStreamID", in: choice.query) == "3")
        #expect(value("subtitleStreamID", in: choice.query) == "4")
        #expect(value("allParts", in: choice.query) == "1")
        #expect(choice.token == "server-token")

        // No subtitle picked: the stored one is cleared, and an audio nobody named is left as stored.
        let plain = self.rig(capabilities: Self.noMKV)
        _ = try await plain.service.openRoute(for: source, options: options())
        let cleared = try #require(plain.stub.sent.first)
        #expect(cleared.route == "PUT \(Self.choicePath)")
        #expect(value("subtitleStreamID", in: cleared.query) == "0")
        #expect(value("audioStreamID", in: cleared.query) == nil)

        // An index the part does not have as audio writes no audio.
        let stray = self.rig(capabilities: Self.noMKV)
        _ = try await stray.service.openRoute(for: source, options: options(audio: 3))
        #expect(stray.stub.sent.first.flatMap { value("audioStreamID", in: $0.query) } == nil)
    }

    @Test func directPlayWritesNoStreamChoice() async throws {
        let rig = rig()
        let source = try richSource(.aetherEngine())
        #expect(source.recipe.method == .directPlay)
        let route = try await rig.service.openRoute(for: source, options: options(audio: 2, subtitle: 3))
        #expect(route.method == .directPlay)
        #expect(rig.stub.sent.isEmpty)
    }

    @Test func bitmapSubtitleBurnsTextIsSidecar() async throws {
        let source = try richSource()
        func decision(subtitle: Int) async throws -> (PlexTVStub.Sent, PlaybackRoute) {
            let rig = self.rig(capabilities: Self.noMKV)
            let route = try await rig.service.openRoute(for: source, options: options(subtitle: subtitle))
            let choice = try #require(rig.stub.sent.first { $0.method == "PUT" })
            let decision = try #require(rig.stub.sent.last)
            #expect(decision.path == Self.decisionPath)
            return (PlexTVStub.Sent(method: decision.method, path: decision.path,
                                    query: decision.query + choice.query.map { URLQueryItem(name: "put." + $0.name, value: $0.value) },
                                    token: decision.token), route)
        }

        let (pgs, pgsRoute) = try await decision(subtitle: 4)
        #expect(value("subtitles", in: pgs.query) == "burn")
        #expect(value("put.subtitleStreamID", in: pgs.query) == "5")
        #expect(pgsRoute.subtitlesAsSidecars)

        let (srt, srtRoute) = try await decision(subtitle: 3)
        #expect(value("subtitles", in: srt.query) == "sidecar")
        #expect(value("put.subtitleStreamID", in: srt.query) == "4")
        #expect(srtRoute.subtitlesAsSidecars, "the player's subtitle side acts as under a transcode")

        let (ass, _) = try await decision(subtitle: 5)
        #expect(value("subtitles", in: ass.query) == "sidecar")
        #expect(value("put.subtitleStreamID", in: ass.query) == "6")

        // An external file is the app's to draw: stored as the pick, nothing in the playlist.
        let external = try #require(PlexExternalSubtitleIndex.index(forStreamID: 7))
        let (ext, _) = try await decision(subtitle: external)
        #expect(value("subtitles", in: ext.query) == "none")
        #expect(value("put.subtitleStreamID", in: ext.query) == "7")

        // Its sidecar is the stream's own route on the verified base. An embedded one has none:
        // PMS 1.43.6 answers `/library/streams/{id}` with 501 for an embedded stream.
        let rig = self.rig(capabilities: Self.noMKV)
        let tracks = source.tracks ?? []
        let externalTrack = try #require(tracks.first { $0.index == external })
        let url = try #require(rig.service.subtitleURL(itemID: "1", versionID: source.id, track: externalTrack, format: "srt"))
        #expect(url.absoluteString.hasPrefix("http://10.0.0.5:32400/library/streams/7.srt?"))
        let embedded = try #require(tracks.first { $0.index == 3 })
        #expect(rig.service.subtitleURL(itemID: "1", versionID: source.id, track: embedded, format: "srt") == nil)
    }

    @Test func aFailedStreamChoiceBurnsNothing() async throws {
        let stub = PlexTVStub { sent in
            sent.method == "PUT" ? PlexTVStub.Answer(status: 500) : Self.answers()(sent)
        }
        let rig = rig(capabilities: Self.noMKV, stub: stub)
        let route = try await rig.service.openRoute(for: try richSource(), options: options(subtitle: 4))
        #expect(route.servesHLSPlaylist)
        #expect(stub.sent.last.flatMap { value("subtitles", in: $0.query) } == "none",
                "the stored subtitle may be another one, so nothing is burned")
    }

    @Test func streamChoiceUsesSessionToken() async throws {
        // Proved: the write, the decision and the playlist all carry the token the open started with.
        let rig = rig(capabilities: Self.noMKV)
        let route = try await rig.service.openRoute(for: try richSource(), options: options(audio: 2))
        #expect(rig.stub.sent.map(\.token) == ["server-token", "server-token"])
        #expect(route.url.query()?.contains("X-Plex-Token=server-token") == true)

        // A profile switch while the open waits for the proof: nothing goes out, under either token.
        let waiting = self.rig(proved: false, capabilities: Self.noMKV)
        let source = try richSource()
        let service = waiting.service
        let open = Task { try await service.openRoute(for: source, options: options(audio: 2)) }
        for _ in 0..<20 { await Task.yield() }
        waiting.client.accessToken = "other-token"
        waiting.gate.record(Self.lan, identity: .matches, epoch: waiting.gate.epoch)
        await #expect(throws: CancellationError.self) { _ = try await open.value }
        #expect(waiting.stub.sent.isEmpty)

        // The write itself goes through a client pinned to the open's token.
        let pinned = self.rig(capabilities: Self.noMKV)
        try await pinned.service.persistStreamChoice(partID: "1", audioStreamID: 3, subtitleStreamID: 0, token: "server-token")
        pinned.client.accessToken = "other-token"
        try await pinned.service.persistStreamChoice(partID: "1", audioStreamID: 2, subtitleStreamID: nil, token: "server-token")
        #expect(pinned.stub.sent.map(\.token) == ["server-token", "server-token"])
    }

    @Test func offerCarriesTheRequestedOrSelectedAudio() async throws {
        let rig = rig(capabilities: Self.noMKV)
        let plain = try await rig.service.offer(PlaybackRequest(
            itemID: "1", userID: "u", capabilities: .aetherEngine(), purpose: .stream))
        #expect(plain.sources.first?.requestedAudioTrack == 1, "the part's selected audio")
        let picked = try await rig.service.offer(PlaybackRequest(
            itemID: "1", userID: "u", capabilities: .aetherEngine(), purpose: .stream, versionID: "1", audioTrack: 2))
        #expect(picked.sources.first?.requestedAudioTrack == 2)
        let stray = try await rig.service.offer(PlaybackRequest(
            itemID: "1", userID: "u", capabilities: .aetherEngine(), purpose: .stream, versionID: "1", audioTrack: 3))
        #expect(stray.sources.first?.requestedAudioTrack == 1, "a subtitle index is no audio")
    }

    /// A copy into HLS is a direct stream, and it carries one audio like a transcode: the menu lists
    /// the source's audio by container index, and the playing one is the one the open named.
    @Test func hlsDirectStreamListsTheSourceAudio() async throws {
        let rig = rig(capabilities: Self.noMKV)
        let vm = try Self.viewModel(rig.service)
        let source = try richSource()
        vm.activePlaybackSource = source
        vm.activePlayMethod = .directStream
        #expect(!vm.servesOneAudioPerTranscode)
        vm.openedRoute = PlaybackRoute(url: Self.lan, method: .directStream, subtitlesAsSidecars: true,
                                       servesHLSPlaylist: true)
        #expect(vm.servesOneAudioPerTranscode)
        #expect(vm.transcodeAudioTracks?.map(\.id) == [1, 2])
        #expect(vm.transcodedAudioStreamIndex == 1)
    }

    // MARK: Log

    @Test func transcoderSessionStaysOutOfTheLog() async throws {
        let rig = rig(capabilities: Self.noMKV)
        let route = try await rig.service.openRoute(for: try source(), options: options())
        let session = try #require(route.session?.rawValue)
        let line = LogRedaction.redact("[Engine] open \(route.url.absoluteString) session/\(session)/base/index.m3u8")
        #expect(!line.contains(session))
        #expect(!line.contains("server-token"))
    }

    // MARK: Helpers

    private static func viewModel(_ service: PlexPlaybackService) throws -> PlayerViewModel {
        let item = try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"1","Name":"Test Movie One","Type":"Movie","RunTimeTicks":900230000}"#.utf8))
        let preferences = PlaybackPreferences(store: UserDefaults(suiteName: "test.plex.transcode.\(UUID().uuidString)")!)
        let vm = PlayerViewModel(item: item, startFromBeginning: true, playbackService: service, userID: "u",
                                 preferences: preferences)
        vm.streamingQuality = .original
        return vm
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("condition never held")
        throw CancellationError()
    }
}

/// A sleep the test ends by hand: every `tick()` wakes whoever sleeps right now.
nonisolated final class ManualTicker: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var asked: [Duration] = []

    var sleepers: Int { lock.withLock { waiting.count } }
    var requested: [Duration] { lock.withLock { asked } }

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock {
                    asked.append(duration)
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        waiting[id] = continuation
                    }
                }
            }
        } onCancel: {
            lock.withLock { waiting.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }

    func tick() {
        let woken = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            defer { waiting = [:] }
            return Array(waiting.values)
        }
        for continuation in woken { continuation.resume() }
    }
}

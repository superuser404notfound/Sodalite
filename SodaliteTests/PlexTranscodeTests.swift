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

    private func options(start: Duration? = nil, quality: StreamingQuality = .original) -> RouteOpenOptions {
        RouteOpenOptions(startPosition: start, audioTrack: nil, subtitleTrack: nil, quality: quality)
    }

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

        #expect(rig.stub.sent.count == 1, "the decision is the only request; the engine fetches the playlist")
        let decision = try #require(rig.stub.sent.first)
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
        let decision = try #require(rig.stub.sent.first)
        #expect(decision.path == Self.decisionPath)
        #expect(value("directPlay", in: decision.query) == "0")
        #expect(value("X-Plex-Client-Profile-Extra", in: decision.query)?.contains(
            "add-limitation(scope=videoCodec&scopeName=*&type=upperBound&name=video.bitrate&value=4000&replace=true)") == true)
        #expect(route.url.path().hasSuffix("start.m3u8"))

        // Original stays a direct play and asks nothing.
        let direct = try await rig.service.openRoute(for: source, options: options())
        #expect(direct.method == .directPlay)
        #expect(rig.stub.sent.count == 1)
    }

    // MARK: Review focus

    /// Review Focus 1. The decision was measured on the local PMS with the profile sent
    /// percent-encoded in a header, which it does not read: `generalDecisionCode` 2000, transcode 4005.
    @Test func decisionErrorShowsServerTextWithoutRetry() async throws {
        let rig = rig(capabilities: Self.noMKV, stub: PlexTVStub(Self.answers(decision: "plex-decision-refused")))
        await #expect(throws: RouteOpenError.refused(message: "Neither direct play nor conversion is available.")) {
            _ = try await rig.service.openRoute(for: try source(), options: options())
        }
        #expect(rig.stub.sent.count == 1)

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
        #expect(rig.stub.sent.map(\.path) == [Self.decisionPath])
        #expect(rig.stub.sent.first?.token == "server-token")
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
        #expect(rig.stub.sent.map(\.path) == [Self.decisionPath, "/video/:/transcode/universal/stop"])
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
        #expect(forbidding.sent.count == 1)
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

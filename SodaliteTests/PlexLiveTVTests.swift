import Foundation
import Testing
@testable import Sodalite

/// Plex Live TV against fakes: providers, DVRs and their mappings, channels paged on the device, the
/// guide's grid window, the tune and the transcoder, the heartbeat and the stop. The `plex-livetv-*`
/// fixtures are hand-built from Plezy's parsing (the test server has no tuner and no Plex Pass);
/// only the empty `dvrs` answer is the real one.
@Suite("Plex Live TV", .serialized)
@MainActor
struct PlexLiveTVTests {
    private static let lan = URL(string: "http://10.0.0.5:32400")!
    private nonisolated static let grid = "/tv.plex.providers.epg.cloud:2/grid"
    private nonisolated static let channels = "/tv.plex.providers.epg.cloud:2/lineups/dvr/channels"
    private nonisolated static let tune = "/livetv/dvrs/7/channels/5.1/tune"
    private nonisolated static let cloud = "/lineups/plex/channels"
    private nonisolated static let decision = "/video/:/transcode/universal/decision"
    private nonisolated static let sessionPath = "/livetv/sessions/4e1c2a9d-0c2b-4b7e-9a51-6b2f8d3e1a77"
    /// The fixtures' first airing, epoch seconds.
    private nonisolated static let base = 1_796_700_000

    /// Measured on PMS 1.43.6 for the owner without a tuner (`plan3-samples/livetv-livetv-dvrs.json`).
    private nonisolated static let realEmpty = PlexTVStub.Answer(body: Data(#"{"MediaContainer":{"size":0}}"#.utf8))

    private nonisolated static func fixture(_ name: String) -> PlexTVStub.Answer {
        PlexTVStub.Answer(body: (try? ServerProbeBackendTests.fixture(name)) ?? Data())
    }

    private nonisolated static func answers(
        overrides: [String: PlexTVStub.Answer] = [:]
    ) -> @Sendable (PlexTVStub.Sent) -> PlexTVStub.Answer {
        { sent in
            if let answer = overrides[sent.path] { return answer }
            switch sent.path {
            case "/livetv/dvrs": return fixture("plex-livetv-dvrs")
            case "/media/providers": return fixture("plex-livetv-providers")
            case channels: return fixture("plex-livetv-channels")
            case grid: return fixture("plex-livetv-grid")
            case tune: return fixture("plex-livetv-tune")
            case decision: return fixture("plex-decision-transcode")
            default: return realEmpty
            }
        }
    }

    private struct Rig {
        let live: PlexLiveTVService
        let playback: PlexPlaybackService
        let client: PlexClient
        let stub: PlexTVStub
    }

    private func rig(_ stub: PlexTVStub = PlexTVStub(answers())) -> Rig {
        let client = PlexClient(httpClient: stub, deviceID: "device-1")
        client.baseURL = Self.lan
        client.accessToken = "server-token"
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        gate.record(Self.lan, identity: .matches, epoch: gate.epoch)
        gate.settle(epoch: gate.epoch)
        client.routeGate = gate
        let items = PlexItemService(catalog: PlexCatalog(client: client, serverID: PlexTestData.serverOne))
        let playback = PlexPlaybackService(client: client, items: items)
        let live = PlexLiveTVService(client: client, ledger: playback.ledger)
        client.isRenewal = { _, _ in false }
        return Rig(live: live, playback: playback, client: client, stub: stub)
    }

    private func value(_ name: String, in items: [URLQueryItem]) -> String? {
        items.first { $0.name == name }?.value
    }

    private func request(_ channel: String = "5.1") -> PlaybackRequest {
        PlaybackRequest(itemID: channel, userID: "u", capabilities: .aetherEngine(), purpose: .live)
    }

    private func open(_ rig: Rig) async throws -> (offer: PlaybackOffer, source: OfferedSource) {
        let offer = try await rig.live.openLive(request(), maxStreamingBitrate: PlaybackCapabilities.liveCopyCeilingBitrate,
                                                enableDirectPlay: true)
        return (offer, try #require(offer.sources.first))
    }

    // MARK: Channels

    @Test func noTunerMeansNoChannels() async throws {
        let rig = rig(PlexTVStub(Self.answers(overrides: ["/livetv/dvrs": Self.realEmpty])))
        let page = try await rig.live.getChannels(userID: "u", startIndex: 0, limit: 1, filter: .any)
        #expect(page.items.isEmpty)
        #expect(page.totalRecordCount == 0)
        // Nothing past the DVR list is asked of a server without one.
        #expect(rig.stub.sent.map(\.path) == ["/livetv/dvrs"])

        // The tab's probe reads exactly this page, so it hides the tab.
        let source = LiveTVSource(serverID: "p", serverName: "Plex", userID: "u", liveTvService: rig.live,
                                  playbackService: rig.playback, itemService: PlexItemService(
                                      catalog: PlexCatalog(client: rig.client, serverID: "p")), isActive: true)
        #expect(await LiveTVProbe.capableServerIDs([source], secondaryDeadline: .seconds(1)).isEmpty)
    }

    @Test func channelsAreTheEnabledMappings() async throws {
        let rig = rig()
        let page = try await rig.live.getChannels(userID: "u", startIndex: 0, limit: 50, filter: .default)
        #expect(page.totalRecordCount == 1)
        let channel = try #require(page.items.first)
        #expect(page.items.count == 1)
        #expect(channel.id == "5.1")
        #expect(channel.name == "KTST Test One")
        #expect(channel.channelNumber == "5.1")
        #expect(channel.kind == .tv)
        #expect(channel.artwork.primary == .url(URL(string: "https://provider-static.plex.tv/epg/channels/logos/ktst.png")!,
                                                expires: nil))
        // The cloud route answered empty, so the DVR line-up was asked after it.
        #expect(rig.stub.sent.map(\.path) == ["/livetv/dvrs", "/media/providers", Self.cloud, Self.channels])
    }

    @Test func cloudLineupIsAskedFirst() async throws {
        let rig = rig(PlexTVStub(Self.answers(overrides: [Self.cloud: Self.fixture("plex-livetv-channels")])))
        let page = try await rig.live.getChannels(userID: "u", startIndex: 0, limit: 50, filter: .default)
        // The DVR's mapping still decides which of the cloud's channels count.
        #expect(page.items.map(\.id) == ["5.1"])
        let paths = rig.stub.sent.map(\.path)
        #expect(paths.contains(Self.cloud))
        #expect(!paths.contains(Self.channels))
    }

    @Test func legacyRouteIsTheFallback() async throws {
        let failing = PlexTVStub.Answer(status: 500, body: Data())
        let rig = rig(PlexTVStub(Self.answers(overrides: [Self.cloud: failing])))
        let page = try await rig.live.getChannels(userID: "u", startIndex: 0, limit: 50, filter: .default)
        #expect(page.items.map(\.id) == ["5.1"])
        let paths = rig.stub.sent.map(\.path)
        #expect(try #require(paths.firstIndex(of: Self.cloud)) < (try #require(paths.firstIndex(of: Self.channels))))
    }

    @Test func aFailingProviderIsSkipped() async throws {
        // A second EPG provider whose channels read; the cloud one fails on both routes.
        let providers = PlexTestData.json(["MediaContainer": ["size": 2, "MediaProvider": [
            ["identifier": "tv.plex.providers.epg.cloud:2", "protocols": "livetv",
             "Feature": [["type": "grid", "key": Self.grid]]],
            ["identifier": "com.example.xmltv:5", "protocols": "livetv",
             "Feature": [["type": "grid", "key": "/com.example.xmltv:5/grid"]]],
        ]]])
        let failing = PlexTVStub.Answer(status: 500, body: Data())
        let rig = rig(PlexTVStub(Self.answers(overrides: [
            "/media/providers": PlexTVStub.Answer(body: providers),
            Self.cloud: failing, Self.channels: failing,
            "/com.example.xmltv:5/lineups/dvr/channels": Self.fixture("plex-livetv-channels"),
        ])))
        let page = try await rig.live.getChannels(userID: "u", startIndex: 0, limit: 50, filter: .default)
        #expect(page.items.map(\.id) == ["5.1"])

        // The guide asks only the provider that answered.
        let start = Date(timeIntervalSince1970: TimeInterval(Self.base))
        _ = try await rig.live.getPrograms(channelIDs: ["5.1"], userID: "u", start: start, end: start.addingTimeInterval(3600))
        let paths = rig.stub.sent.map(\.path)
        #expect(paths.contains("/com.example.xmltv:5/grid"))
        #expect(!paths.contains(Self.grid))
    }

    @Test func everyProviderFailingIsAnEmptyLineup() async throws {
        let failing = PlexTVStub.Answer(status: 500, body: Data())
        let rig = rig(PlexTVStub(Self.answers(overrides: [Self.cloud: failing, Self.channels: failing])))
        let page = try await rig.live.getChannels(userID: "u", startIndex: 0, limit: 50, filter: .default)
        #expect(page.items.isEmpty)
    }

    @Test func channelsPageOnTheClient() async throws {
        // One DVR without mappings, so every channel of its lineup counts; listed out of order.
        let dvrs = PlexTestData.json(["MediaContainer": ["size": 1, "Dvr": [["key": "7", "lineup": "lineup://x"]]]])
        let listed: [[String: Any]] = (1...30).reversed().map { n in
            ["key": "ch\(n)", "callSign": "C\(n)", "channelVcn": "\(n)"]
        }
        let lineup = PlexTestData.json(["MediaContainer": ["size": 30, "Channel": listed]])
        let rig = rig(PlexTVStub(Self.answers(overrides: [
            "/livetv/dvrs": PlexTVStub.Answer(body: dvrs), Self.channels: PlexTVStub.Answer(body: lineup),
        ])))
        let page = try await rig.live.getChannels(userID: "u", startIndex: 10, limit: 10, filter: .default)
        #expect(page.totalRecordCount == 30)
        #expect(page.items.map(\.channelNumber) == (11...20).map { "\($0)" })
        #expect(page.items.first?.id == "ch11")
    }

    @Test func friendGets403AsNoLiveTV() async throws {
        let refused = PlexTVStub.Answer(status: 403, body: Data("<html><h1>403 Forbidden</h1></html>".utf8))
        let rig = rig(PlexTVStub(Self.answers(overrides: ["/livetv/dvrs": refused])))
        let page = try await rig.live.getChannels(userID: "u", startIndex: 0, limit: 1, filter: .any)
        #expect(page.items.isEmpty)
        #expect(page.totalRecordCount == 0)
    }

    @Test func noChannelFavoritesOnPlex() async throws {
        let rig = rig()
        await #expect(throws: BackendFeatureUnavailable.self) {
            try await rig.live.setFavorite(userID: "u", channelID: "5.1", isFavorite: true)
        }
        var favorites = GuideFilter.default
        favorites.favoritesOnly = true
        let page = try await rig.live.getChannels(userID: "u", startIndex: 0, limit: 50, filter: favorites)
        #expect(page.items.isEmpty)
    }

    // MARK: Guide

    @Test func aProfileSwitchDoesNotServeThePreviousGuide() async throws {
        // The managed user's server answers its own (empty) grid.
        let stub = PlexTVStub { sent in
            if sent.path == Self.grid, sent.token == "kids-token" { return Self.realEmpty }
            return Self.answers()(sent)
        }
        let rig = rig(stub)
        let start = Date(timeIntervalSince1970: TimeInterval(Self.base))
        let end = start.addingTimeInterval(3600)
        #expect(try await rig.live.getPrograms(channelIDs: ["5.1"], userID: "u", start: start, end: end).count == 3)

        rig.client.accessToken = "kids-token"
        #expect(try await rig.live.getPrograms(channelIDs: ["5.1"], userID: "u", start: start, end: end).isEmpty)
        #expect(stub.sent.filter { $0.path == "/livetv/dvrs" }.map(\.token) == ["server-token", "kids-token"])
        #expect(stub.sent.filter { $0.path == Self.grid }.map(\.token) == ["server-token", "kids-token"])
    }

    @Test func guideReadsTheGridWindow() async throws {
        let rig = rig()
        let start = Date(timeIntervalSince1970: TimeInterval(Self.base))
        let end = start.addingTimeInterval(6 * 3600)
        let programs = try await rig.live.getPrograms(channelIDs: ["5.1"], userID: "u", start: start, end: end)

        let read = try #require(rig.stub.sent.first { $0.path == Self.grid })
        #expect(read.method == "GET")
        #expect(value("endsAt>", in: read.query) == String(Self.base))
        #expect(value("beginsAt<", in: read.query) == String(Self.base + 6 * 3600))

        // Two airings of the episode and the film; the sports airing is on the disabled channel.
        #expect(programs.count == 3)
        #expect(programs.allSatisfy { $0.channelId == "5.1" })
        let episode = try #require(programs.first { $0.startDate == start })
        #expect(episode.endDate == start.addingTimeInterval(1800))
        #expect(episode.name == "Test Show")
        #expect(episode.episodeTitle == "The Pilot")
        #expect(episode.seriesName == "Test Show")
        #expect(episode.parentIndexNumber == 2)
        #expect(episode.indexNumber == 3)
        #expect(episode.isSeries == true)
        #expect(episode.channelName == "KTST")
        #expect(episode.overview == "The first one.")
        // The id carries what a recording asks with later.
        #expect(PlexLiveProgramID(rawValue: episode.id)?.guid == "plex://episode/5d9c0874ffd9ef001e99607a")
        #expect(Set(programs.map(\.id)).count == 3)

        let film = try #require(programs.first { $0.isMovie == true })
        #expect(film.name == "Test Film")
        #expect(film.episodeTitle == nil)
        #expect(film.movieYear == 1999)
    }

    @Test func guideReadTunesNothing() async throws {
        let rig = rig()
        let start = Date(timeIntervalSince1970: TimeInterval(Self.base))
        _ = try await rig.live.getChannels(userID: "u", startIndex: 0, limit: 50, filter: .default)
        _ = try await rig.live.getPrograms(channelIDs: ["5.1"], userID: "u", start: start, end: start.addingTimeInterval(3600))
        _ = try await rig.live.getProgramIndex(userID: "u", window: .airing, genres: "Drama", category: nil, cap: 50)
        for category in LiveProgramCategory.allCases {
            _ = try await rig.live.getRecommendedPrograms(userID: "u", category: category, limit: 10)
        }
        let peek = try await rig.live.peekLive(request(), maxStreamingBitrate: PlaybackCapabilities.liveCopyCeilingBitrate)
        #expect(peek.sources.isEmpty)

        let paths = rig.stub.sent.map(\.path)
        #expect(!paths.contains { $0.hasSuffix("/tune") })
        #expect(!paths.contains { $0.contains("/transcode/") })
        #expect(!paths.contains("/:/timeline"))
    }

    // MARK: Watching

    @Test func openLiveTunesThenTranscodes() async throws {
        let rig = rig()
        let (offer, source) = try await open(rig)

        let sent = rig.stub.sent
        let tunes = sent.filter { $0.path == Self.tune }
        #expect(tunes.count == 1)
        let tuneRequest = try #require(tunes.first)
        #expect(tuneRequest.method == "POST")
        let tuneID = try #require(value("X-Plex-Session-Identifier", in: tuneRequest.query))

        let decisionIndex = try #require(sent.firstIndex { $0.path == Self.decision })
        #expect(try #require(sent.firstIndex { $0.path == Self.tune }) < decisionIndex)
        let query = sent[decisionIndex].query
        #expect(value("path", in: query) == Self.sessionPath)
        #expect(value("copyts", in: query) == "0")
        #expect(value("directPlay", in: query) == "0")
        #expect(value("X-Plex-Session-Identifier", in: query) == tuneID)
        #expect(value("session", in: query) != tuneID)
        let extra = try #require(value("X-Plex-Client-Profile-Extra", in: query))
        #expect(extra.contains("protocol=hls&container=mpegts"))
        #expect(extra.contains("mpeg2video"))

        // The handle names the tune session, and the reports go under it.
        let tuner = try #require(source.liveTuner.flatMap(PlexLiveTunerHandle.init))
        #expect(tuner.tuneID == tuneID)
        #expect(tuner.key == Self.sessionPath)
        #expect(offer.session?.rawValue == tuneID)

        let facts = try #require(source.liveRoute)
        #expect(!facts.needsVideoReencode)
        // A copy into HLS is no re-encode; only an encoding decision ranks as one.
        #expect(facts.isRealReencode == (source.recipe.method == .transcode))
        let encoding = try #require(try? JSONDecoder().decode(PlexContainer<PlexDecisionDTO>.self,
            from: ServerProbeBackendTests.fixture("plex-decision-encode")).mediaContainer)
        #expect(PlexTranscode.method(of: encoding) == .transcode)
        #expect(source.tracks?.first { $0.kind == .video }?.codec == "h264")

        let routes = rig.live.liveServerRoutes(for: source)
        #expect(routes.tunerFile == nil)
        #expect(routes.staticStream == nil)
        let url = try #require(routes.transcode)
        #expect(url.path == "/video/:/transcode/universal/start.m3u8")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(value("path", in: items) == Self.sessionPath)
        #expect(value("X-Plex-Token", in: items) == "server-token")
        #expect(value("X-Plex-Client-Profile-Extra", in: items) == extra)
        // The recipe itself holds no token.
        #expect(!source.recipe.payload.values.contains { $0.contains("server-token") })
    }

    @Test func tuneRefusalLeavesWithTheServersWords() async throws {
        let refused = PlexTestData.json(["MediaContainer": ["size": 0, "status": 1, "message": "All tuners are in use"]])
        let rig = rig(PlexTVStub(Self.answers(overrides: [Self.tune: PlexTVStub.Answer(body: refused)])))
        _ = try await rig.live.getChannels(userID: "u", startIndex: 0, limit: 50, filter: .default)
        await #expect(throws: RouteOpenError.refused(message: "All tuners are in use")) {
            _ = try await rig.live.openLive(self.request(), maxStreamingBitrate: 1, enableDirectPlay: true)
        }
        #expect(!rig.stub.sent.contains { $0.path == Self.decision })
    }

    @Test func anUnreadableTuneIsStopped() async throws {
        let odd = PlexTVStub.Answer(body: Data(#"{"Unexpected":{"secret":"value"}}"#.utf8))
        let rig = rig(PlexTVStub(Self.answers(overrides: [Self.tune: odd])))
        await #expect(throws: RouteOpenError.noRoute) {
            _ = try await rig.live.openLive(self.request(), maxStreamingBitrate: 1, enableDirectPlay: true)
        }
        let tuneID = try #require(rig.stub.sent.first { $0.path == Self.tune }
            .flatMap { value("X-Plex-Session-Identifier", in: $0.query) })
        let stop = try #require(rig.stub.sent.last { $0.path == "/:/timeline" })
        #expect(value("state", in: stop.query) == "stopped")
        #expect(stop.headers["X-Plex-Session-Identifier"] == tuneID)
        #expect(!rig.stub.sent.contains { $0.path == Self.decision })

        var line: String?
        for _ in 0..<100 where line == nil {
            line = LogTap.shared.lines.last { $0.contains("[Plex] tune answered without a readable session") }
            if line == nil { try? await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(line?.contains("Unexpected") == true)
        #expect(line?.contains("value") == false)
    }

    @Test func theStartURLBelongsToTheTuningProfile() async throws {
        let rig = rig()
        let (_, source) = try await open(rig)
        rig.client.accessToken = "other-profile"
        #expect(rig.live.liveServerRoutes(for: source).transcode == nil)

        // A renewal of the tuning profile's token carries on under the new token.
        rig.client.isRenewal = { old, new in old == "server-token" && new == "other-profile" }
        let url = try #require(rig.live.liveServerRoutes(for: source).transcode)
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "X-Plex-Token" }?.value == "other-profile")
    }

    @Test func aRefusedDecisionStopsTheTune() async throws {
        let rig = rig(PlexTVStub(Self.answers(overrides: [Self.decision: Self.fixture("plex-decision-refused")])))
        await #expect(throws: RouteOpenError.self) {
            _ = try await rig.live.openLive(self.request(), maxStreamingBitrate: 1, enableDirectPlay: true)
        }
        let stop = try #require(rig.stub.sent.last { $0.path == "/:/timeline" })
        #expect(value("state", in: stop.query) == "stopped")
        #expect(value("key", in: stop.query) == Self.sessionPath)
    }

    @Test func liveProgressIsTheTimelineHeartbeat() async throws {
        let rig = rig()
        let (offer, source) = try await open(rig)
        // The heartbeat belongs to the profile that tuned, whoever is active when it goes out.
        rig.client.accessToken = "other-profile"
        let event = PlaybackEvent(itemID: "5.1", versionID: source.id, session: offer.session,
                                  position: .seconds(20), isPaused: false, method: source.recipe.method,
                                  liveTuner: source.liveTuner)
        try await rig.playback.reportProgress(event)
        let beat = try #require(rig.stub.sent.last { $0.path == "/:/timeline" })
        #expect(value("state", in: beat.query) == "playing")
        #expect(value("key", in: beat.query) == Self.sessionPath)
        #expect(value("ratingKey", in: beat.query) == "plex-ep-1")
        #expect(value("hasMDE", in: beat.query) == "1")
        #expect(value("time", in: beat.query) == "20000")
        #expect(value("duration", in: beat.query) == "1800000")
        #expect(beat.headers["X-Plex-Session-Identifier"] == offer.session?.rawValue)
        #expect(beat.token == "server-token")
    }

    @Test func closeLiveSendsStopped() async throws {
        let rig = rig()
        let (_, source) = try await open(rig)
        let tuner = try #require(source.liveTuner)
        try await rig.live.closeLive(tuner)

        let stops = rig.stub.sent.filter { $0.path == "/:/timeline" }
        #expect(stops.count == 1)
        let stop = try #require(stops.first)
        #expect(value("state", in: stop.query) == "stopped")
        #expect(value("time", in: stop.query) == "0")
        #expect(value("key", in: stop.query) == Self.sessionPath)
        #expect(value("ratingKey", in: stop.query) == "plex-ep-1")
        #expect(stop.headers["X-Plex-Session-Identifier"] == PlexLiveTunerHandle(tuner)?.tuneID)
        #expect(!rig.stub.sent.contains { $0.path == "/video/:/transcode/universal/stop" })

        // Once is enough: a second close, or the session's own stop report first, sends nothing more.
        try await rig.live.closeLive(tuner)
        #expect(rig.stub.sent.filter { $0.path == "/:/timeline" }.count == 1)

        // A handle a killed launch left behind still stops its tune.
        let later = self.rig()
        try await later.live.closeLive(tuner)
        let leftover = try #require(later.stub.sent.first { $0.path == "/:/timeline" })
        #expect(value("state", in: leftover.query) == "stopped")
        #expect(value("key", in: leftover.query) == Self.sessionPath)
    }

    // MARK: Log

    @Test func tuneSessionIDIsRedacted() async throws {
        let rig = rig()
        let (offer, source) = try await open(rig)
        let tuneID = try #require(offer.session?.rawValue)
        let url = try #require(rig.live.liveServerRoutes(for: source).transcode)
        let line = LogRedaction.redact("[Engine] open \(url.absoluteString) tune \(tuneID)")
        #expect(!line.contains(tuneID))
        #expect(!line.contains("server-token"))
        let transcodeSession = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "session" }?.value)
        #expect(!line.contains(transcodeSession))
    }
}

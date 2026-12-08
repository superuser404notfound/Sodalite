import Foundation
import AetherEngine
import Network
import Testing
@testable import Sodalite

/// Direct play on a Plex server: the offer opens nothing, the route is the part's file on the proved
/// address, the reports are `:/timeline` under the session's own identifier and token, and a remote
/// 403 is the paywall.
@Suite("Plex playback", .serialized)
@MainActor
struct PlexPlaybackTests {
    private static let lan = URL(string: "http://10.0.0.5:32400")!

    private nonisolated static func fixture(_ name: String) -> PlexTVStub.Answer {
        PlexTVStub.Answer(body: (try? ServerProbeBackendTests.fixture(name)) ?? Data())
    }

    /// The movie detail for `/library/metadata/1`, the episode with markers for `/5`, an empty
    /// container for everything else (a timeline answer included, unless `timeline` says otherwise).
    private nonisolated static func answers(timeline: PlexTVStub.Answer? = nil) -> @Sendable (PlexTVStub.Sent) -> PlexTVStub.Answer {
        { sent in
            switch sent.path {
            case "/library/metadata/1": return fixture("plex-movie-detail")
            case "/library/metadata/5": return fixture("plex-episode-markers")
            case "/:/timeline": return timeline ?? PlexTVStub.Answer(body: Data(#"{"MediaContainer":{"size":0}}"#.utf8))
            default: return PlexTVStub.Answer(body: Data(#"{"MediaContainer":{"size":0}}"#.utf8))
            }
        }
    }

    /// A backend on `base` whose address already proved itself (or, with `proved: false`, still waits).
    private func backend(base: URL = lan, proved: Bool = true, connections: [PlexConnection] = [],
                         stub: PlexTVStub = PlexTVStub(answers())) -> (PlexBackend, PlexTVStub) {
        let client = PlexClient(httpClient: stub, deviceID: "device-1")
        client.baseURL = base
        client.accessToken = "server-token"
        client.connections = connections
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        if proved { gate.record(base, identity: .matches, epoch: gate.epoch) }
        client.routeGate = gate
        return (PlexBackend(client: client, serverID: PlexTestData.serverOne), stub)
    }

    private func value(_ name: String, in sent: PlexTVStub.Sent) -> String? {
        sent.query.first { $0.name == name }?.value
    }

    private func movieSource(_ backend: PlexBackend) async throws -> OfferedSource {
        let offer = try await backend.playback.offer(PlaybackRequest(
            itemID: "1", userID: "u", capabilities: .aetherEngine(), purpose: .stream))
        return try #require(offer.sources.first)
    }

    private func open(_ backend: PlexBackend, _ source: OfferedSource) async throws -> PlaybackRoute {
        try await backend.playback.openRoute(for: source, options: RouteOpenOptions(
            startPosition: nil, audioTrack: nil, subtitleTrack: nil, quality: .original))
    }

    // MARK: Offer and route

    @Test func offerOpensNothing() async throws {
        let (backend, stub) = backend()
        let offer = try await backend.playback.offer(PlaybackRequest(
            itemID: "1", userID: "u", capabilities: .aetherEngine(), purpose: .stream))
        #expect(stub.sent.map(\.route) == ["GET /library/metadata/1"])
        #expect(value("includeMarkers", in: stub.sent[0]) == "1")
        #expect(offer.session == nil)
        let source = try #require(offer.sources.first)
        #expect(offer.sources.count == 1)
        #expect(source.id == "1")
        #expect(source.recipe.method == .directPlay)
        #expect(source.recipe[plex: .partKey] == "/library/parts/1/1796670387/file.mkv")
        #expect(source.recipe[plex: .partID] == "1")
        #expect(source.recipe[plex: .durationMs] == "90023")
        #expect(source.recipe[plex: .streamIDs] == "0:1,1:2,2:3,3:4")
        #expect(source.recipe.plexStreamIDs == [0: 1, 1: 2, 2: 3, 3: 4])
        #expect(!source.recipe.payload.values.contains("server-token"), "an offer holds no token")
        #expect(source.tracks?.contains { $0.kind == .audio && $0.index == 2 && $0.language == "deu" } == true)
    }

    @Test func directPlayURLUsesVerifiedBaseAndServerToken() async throws {
        let (backend, stub) = backend()
        let source = try await movieSource(backend)
        let route = try #require(backend.playback.route(for: source))
        #expect(route.method == .directPlay)
        #expect(route.session == nil, "a warm opens no session")
        #expect(route.url.absoluteString
                == "http://10.0.0.5:32400/library/parts/1/1796670387/file.mkv?X-Plex-Token=server-token&X-Plex-Client-Identifier=device-1")
        // The load opens the same string the warm built, plus a session of its own.
        let opened = try await open(backend, source)
        #expect(opened.url == route.url)
        #expect(opened.session != nil)
        #expect(stub.sent.count == 1, "the open sends nothing")
    }

    @Test func routeIsNilBeforeProof() async throws {
        let (backend, _) = backend(proved: false)
        let source = try await offerWithoutGate(backend)
        #expect(backend.playback.route(for: source) == nil)
        #expect(backend.playback.streamURL(itemID: "1", versionID: "1", container: "mkv", isStatic: true) == nil)
    }

    /// The offer itself waits at the gate, so this one comes from the fixture directly.
    private func offerWithoutGate(_ backend: PlexBackend) async throws -> OfferedSource {
        let data = try ServerProbeBackendTests.fixture("plex-movie-detail")
        let detail = try JSONDecoder().decode(PlexContainer<PlexMediaContainerDTO>.self, from: data).mediaContainer.metadata[0]
        return try #require(PlexMediaMapping.sources(detail, capabilities: .aetherEngine()).first)
    }

    /// Such a source goes to the transcoder (`PlexTranscodeTests`); the warm builds nothing for it.
    @Test func aSourceTheEngineCannotDirectPlayNeedsTheTranscoder() async throws {
        let (backend, _) = backend()
        var capabilities = PlaybackCapabilities.aetherEngine()
        capabilities.videoContainers.removeAll { $0 == "mkv" }
        let data = try ServerProbeBackendTests.fixture("plex-movie-detail")
        let detail = try JSONDecoder().decode(PlexContainer<PlexMediaContainerDTO>.self, from: data).mediaContainer.metadata[0]
        let source = try #require(PlexMediaMapping.sources(detail, capabilities: capabilities).first)
        #expect(source.recipe.method == .transcode)
        #expect(backend.playback.route(for: source) == nil)
    }

    @Test func externalSubtitleIsAStreamFile() async throws {
        let (backend, _) = backend()
        // A sidecar next to the video: no container index, so its menu index carries the stream id.
        let json = #"{"id": 9, "streamType": 3, "codec": "srt", "key": "/library/streams/9", "languageCode": "deu"}"#
        let stream = try JSONDecoder().decode(PlexStreamDTO.self, from: Data(json.utf8))
        let track = try #require(PlexMapping.track(stream))
        #expect(track.index == PlexExternalSubtitleIndex.base + 9)
        #expect(track.index > EngineSubtitleInventory.menuIndexBase)
        #expect(track.isExternal == true)
        let url = try #require(backend.playback.subtitleURL(itemID: "1", versionID: "1", track: track, format: "srt"))
        #expect(url.path == "/library/streams/9.srt")
        #expect(url.query?.contains("X-Plex-Token=server-token") == true)
        let embedded = MediaTrack(index: 3, kind: .subtitle, codec: "srt", isExternal: false)
        #expect(backend.playback.subtitleURL(itemID: "1", versionID: "1", track: embedded, format: "srt") == nil)
    }

    // MARK: Tracks under direct play

    private func movieTracks() throws -> [MediaTrack] {
        let data = try ServerProbeBackendTests.fixture("plex-movie-detail")
        let detail = try JSONDecoder().decode(PlexContainer<PlexMediaContainerDTO>.self, from: data).mediaContainer.metadata[0]
        return try #require(detail.toMediaItem(isDetail: true).versions?.first?.tracks)
    }

    /// The engine opens the container's stream 2 for German; a remembered German pick must name it.
    @Test func rememberedGermanAudioOpensTheEnginesGermanStream() throws {
        let tracks = try movieTracks()
        let entry = TrackMemoryEntry(subtitle: nil, audio: TrackSignature(
            language: "deu", isForced: false, isExternal: false, codec: "aac", descriptor: nil, channels: nil),
            updatedAt: Date())
        #expect(TrackSelectionMatcher.preloadAudioStreamIndex(entry: entry, mediaStreams: tracks) == 2)
    }

    /// The engine lists the file's English subtitle as its track 3; Plex's entry names the same one,
    /// so the menu shows it once.
    @Test func subtitleMenuListsAnEmbeddedTrackOnce() throws {
        let tracks = try movieTracks()
        let engine = [TrackInfo(id: 3, name: "", codec: "subrip", language: "eng", isDefault: false,
                                isForced: false, isHearingImpaired: false, isExternal: false)]
        let merged = EngineSubtitleInventory.mergedStreams(sourceStreams: tracks, engineTracks: engine)
        #expect(merged.map(\.index) == [3])
        #expect(PlayerViewModel.embeddedEngineTrackID(forJellyfinIndex: 3, in: tracks) == 3)
    }

    @Test func chaptersComeWithTheDetail() throws {
        let data = try ServerProbeBackendTests.fixture("plex-episode-markers")
        let detail = try JSONDecoder().decode(PlexContainer<PlexMediaContainerDTO>.self, from: data).mediaContainer.metadata[0]
        let item = detail.toMediaItem(isDetail: true)
        #expect(item.chapters?.map(\.start) == [.zero])
        #expect(item.chapters?.map(\.name) == ["Intro"])
    }

    // MARK: Reports

    @Test func timelineCarriesMillisecondsAndSessionID() async throws {
        let (backend, stub) = backend()
        let source = try await movieSource(backend)
        let route = try await open(backend, source)
        let handle = try #require(route.session)
        let session = PlaybackSession(itemID: "1", versionID: source.id, handle: handle) { backend.playback }
            .pinned(to: backend.playback)
        try await session.start(at: .zero, method: route.method)
        try await session.progress(at: .seconds(12), isPaused: false, method: route.method)
        try await session.progress(at: .milliseconds(14_250), isPaused: true, method: route.method)
        try await session.stop(at: .seconds(15), method: route.method, liveTuner: nil)
        // A stop already sent is not sent twice.
        try await session.stop(at: .seconds(15), method: route.method, liveTuner: nil)

        let reports = stub.sent.filter { $0.path == "/:/timeline" }
        #expect(reports.map(\.method) == ["GET", "GET", "GET", "GET"])
        #expect(reports.map { value("state", in: $0) } == ["playing", "playing", "paused", "stopped"])
        #expect(reports.map { value("time", in: $0) } == ["0", "12000", "14250", "15000"])
        #expect(reports.allSatisfy { value("duration", in: $0) == "90023" })
        #expect(reports.allSatisfy { value("ratingKey", in: $0) == "1" && value("key", in: $0) == "/library/metadata/1" })
        #expect(reports.allSatisfy { value("playbackTime", in: $0).flatMap(Int.init).map { $0 >= 0 } == true })
        #expect(reports.allSatisfy { $0.headers["X-Plex-Session-Identifier"] == handle.rawValue })
        #expect(reports.allSatisfy { $0.token == "server-token" })
    }

    /// The played time counts only what played: from a playing report to the next.
    @Test func playbackTimeCountsOnlyPlayingStretches() {
        let ledger = PlexPlaybackLedger()
        ledger.open(PlexPlaybackLedger.Session(id: "s", itemID: "1", partKey: "/p", durationMs: 1000, token: "t"))
        let start = ContinuousClock.now
        #expect(ledger.note("s", state: .playing, timeMs: 0, now: start) == 0)
        #expect(ledger.note("s", state: .paused, timeMs: 10_000, now: start + .seconds(10)) == 10_000)
        #expect(ledger.note("s", state: .playing, timeMs: 10_000, now: start + .seconds(70)) == 10_000)
        #expect(ledger.note("s", state: .stopped, timeMs: 15_000, now: start + .seconds(75)) == 15_000)
    }

    @Test func reportsUseTheSessionsTokenAfterProfileSwitch() async throws {
        let (backend, stub) = backend()
        let source = try await movieSource(backend)
        let route = try await open(backend, source)
        let session = PlaybackSession(itemID: "1", versionID: source.id, handle: route.session) { backend.playback }

        // Another profile of the server is entered: the live client now holds its token.
        backend.client.accessToken = "kids-token"
        try await session.progress(at: .seconds(70), isPaused: false, method: route.method)
        try await session.stop(at: .seconds(72), method: route.method, liveTuner: nil)
        _ = try await backend.items.getItemDetail(userID: "kids", itemID: "1")

        let reports = stub.sent.filter { $0.path == "/:/timeline" }
        #expect(reports.count == 2)
        #expect(reports.allSatisfy { $0.token == "server-token" }, "the session's token, not the live one")
        #expect(stub.sent.last?.token == "kids-token", "everything else follows the profile")
    }

    /// Pre-merge review: a 401 refetch renewed the playing profile's token mid-play. The reports go
    /// on under the renewal, and after a switch to another profile they still go out under it, never
    /// under the other profile's token (LTM-201).
    @Test func aRenewalMidPlayCarriesTheReportsOn() async throws {
        let (backend, stub) = backend()
        let source = try await movieSource(backend)
        let route = try await open(backend, source)
        let session = PlaybackSession(itemID: "1", versionID: source.id, handle: route.session) { backend.playback }
        try await session.start(at: .zero, method: route.method)

        backend.client.isRenewal = { $0 == "server-token" && $1 == "renewed-token" }
        backend.client.accessToken = "renewed-token"
        try await session.progress(at: .seconds(70), isPaused: false, method: route.method)
        backend.client.accessToken = "kids-token"
        try await session.stop(at: .seconds(72), method: route.method, liveTuner: nil)

        let reports = stub.sent.filter { $0.path == "/:/timeline" }
        #expect(reports.map(\.token) == ["server-token", "renewed-token", "renewed-token"])
    }

    /// The renewal lands while a report is on the wire under the old token: its 401 sends it once
    /// more with the renewal, and the resume point arrives.
    @Test func aReportRefusedForARenewedTokenGoesOutOnceMore() async throws {
        let hooked = HookedPlexStub(PlexTVStub { sent in
            if sent.path == "/:/timeline", sent.token == "server-token",
               sent.query.contains(where: { $0.name == "state" && $0.value == "stopped" }) {
                return PlexTVStub.Answer(status: 401)
            }
            return Self.answers()(sent)
        })
        let client = PlexClient(httpClient: hooked, deviceID: "device-1")
        client.baseURL = Self.lan
        client.accessToken = "server-token"
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        gate.record(Self.lan, identity: .matches, epoch: gate.epoch)
        client.routeGate = gate
        client.isRenewal = { $0 == "server-token" && $1 == "renewed-token" }
        let backend = PlexBackend(client: client, serverID: PlexTestData.serverOne)
        let source = try await movieSource(backend)
        let route = try await open(backend, source)
        let session = PlaybackSession(itemID: "1", versionID: source.id, handle: route.session) { backend.playback }
        hooked.before = { sent in
            if sent.path == "/:/timeline" { client.accessToken = "renewed-token" }
        }

        try await session.stop(at: .seconds(72), method: route.method, liveTuner: nil)

        let stops = hooked.inner.sent.filter { $0.path == "/:/timeline" }
        #expect(stops.map(\.token) == ["server-token", "renewed-token"])
    }

    @Test func aSessionThisBackendDidNotOpenIsDropped() async throws {
        let (backend, stub) = backend()
        let session = PlaybackSession(itemID: "1", versionID: "1", handle: PlaybackSessionHandle(rawValue: "stranger")) { backend.playback }
        await #expect(throws: CancellationError.self) { try await session.progress(at: .seconds(5), isPaused: false, method: .directPlay) }
        #expect(stub.sent.isEmpty)
    }

    @Test func terminationCodeEndsSession() async throws {
        let answer = PlexTVStub.Answer(body: Data(
            #"{"MediaContainer":{"size":0,"terminationCode":"2006","terminationText":"The server owner ended this stream."}}"#.utf8))
        let (backend, stub) = backend(stub: PlexTVStub(Self.answers(timeline: answer)))
        let source = try await movieSource(backend)
        let route = try await open(backend, source)
        let session = PlaybackSession(itemID: "1", versionID: source.id, handle: route.session) { backend.playback }
        await #expect(throws: PlaybackSessionEnded.ended(message: "The server owner ended this stream.")) {
            try await session.progress(at: .seconds(20), isPaused: false, method: route.method)
        }
        // No heartbeat after the end, and no stop either.
        await #expect(throws: CancellationError.self) {
            try await session.progress(at: .seconds(30), isPaused: false, method: route.method)
        }
        try await session.stop(at: .seconds(30), method: route.method, liveTuner: nil)
        #expect(stub.sent.filter { $0.path == "/:/timeline" }.count == 1)
    }

    /// A reload replaced a session that played: it is stopped where it last reported. One that never
    /// reported has nothing to stop.
    @Test func aReplacedSessionStopsAtItsLastPosition() async throws {
        let (backend, stub) = backend()
        let source = try await movieSource(backend)
        let silent = try #require(try await open(backend, source).session)
        try await backend.playback.stopTranscode(silent)
        #expect(stub.sent.filter { $0.path == "/:/timeline" }.isEmpty)

        let route = try await open(backend, source)
        let handle = try #require(route.session)
        let session = PlaybackSession(itemID: "1", versionID: source.id, handle: handle) { backend.playback }
        try await session.progress(at: .seconds(40), isPaused: false, method: route.method)
        try await backend.playback.stopTranscode(handle)
        try await backend.playback.stopTranscode(handle)
        let reports = stub.sent.filter { $0.path == "/:/timeline" }
        #expect(reports.map { value("state", in: $0) } == ["playing", "stopped"])
        #expect(reports.map { value("time", in: $0) } == ["40000", "40000"])
    }

    @Test func aFailedReleaseStopIsSentAgain() async throws {
        let failures = PlexUserStateTests.Counter()
        let stub = PlexTVStub { sent in
            if sent.path == "/:/timeline", sent.query.first(where: { $0.name == "state" })?.value == "stopped",
               failures.next() == 0 {
                return PlexTVStub.Answer(status: 500)
            }
            return Self.answers()(sent)
        }
        let (backend, _) = backend(stub: stub)
        let source = try await movieSource(backend)
        let route = try await open(backend, source)
        let handle = try #require(route.session)
        let session = PlaybackSession(itemID: "1", versionID: source.id, handle: handle) { backend.playback }
        try await session.progress(at: .seconds(40), isPaused: false, method: route.method)
        await #expect(throws: (any Error).self) { try await backend.playback.stopTranscode(handle) }
        try await backend.playback.stopTranscode(handle)
        let stops = stub.sent.filter { $0.path == "/:/timeline" && value("state", in: $0) == "stopped" }
        #expect(stops.count == 2)
    }

    // MARK: Markers

    @Test func markersMapToSkipSegments() async throws {
        let (backend, stub) = backend()
        let segments = try await backend.playback.getEpisodeSegments(itemID: "5")
        #expect(segments.intro == .seconds(5) ..< .seconds(65))
        #expect(segments.credits == .seconds(80) ..< .seconds(90))
        #expect(segments.commercials == [.seconds(30) ..< .seconds(35)])
        // The offer's read stands in for the next one.
        _ = try await backend.playback.offer(PlaybackRequest(itemID: "5", userID: "u", capabilities: .aetherEngine(), purpose: .stream))
        _ = try await backend.playback.getEpisodeSegments(itemID: "5")
        #expect(stub.sent.count == 2)
    }

    @Test func capabilitiesOfferIntroAndCommercialSkips() {
        #expect(PlexCapabilities.value.skipSegments == [.intro, .commercial])
        #expect(PlexCapabilities.value.serverTrickplay)
    }

    // MARK: Scrub previews

    /// `plex-movie-detail-indexes` is the measured movie detail with `indexes="sd"` added to its part
    /// by hand. The measured one has none, because the test server generated no previews then.
    private nonisolated static func trickplayAnswers(_ name: String) -> @Sendable (PlexTVStub.Sent) -> PlexTVStub.Answer {
        { sent in
            sent.path == "/library/metadata/1" ? fixture(name) : PlexTVStub.Answer(body: Data(#"{"MediaContainer":{"size":0}}"#.utf8))
        }
    }

    @Test func trickplayOnlyWithIndexes() async throws {
        let (with, _) = backend(stub: PlexTVStub(Self.trickplayAnswers("plex-movie-detail-indexes")))
        let offer = try await with.playback.offer(PlaybackRequest(itemID: "1", userID: "u", capabilities: .aetherEngine(), purpose: .stream))
        let media = try Self.movieMedia("plex-movie-detail-indexes")
        let map = try #require(PlexMediaMapping.trickplay(for: media))
        let rendition = try #require(map[offer.sources[0].id]?.first)
        #expect(map.count == 1)
        #expect(rendition.tileWidth == 1 && rendition.tileHeight == 1)
        #expect(rendition.width == 320 && rendition.height == 178, "1.78 is rounded, so 178 stays under the measured 320x180 frame")
        #expect(rendition.interval == .seconds(2))
        #expect(rendition.thumbnailCount == 46, "one 1x1 tile per preview, 90 s every 2 s")
        #expect(with.playback.trickplayTileURL(itemID: "1", width: rendition.width, tileIndex: 0) != nil)

        #expect(PlexMediaMapping.trickplay(for: try Self.movieMedia("plex-movie-detail")) == nil)
        let (without, _) = backend()
        _ = try await movieSource(without)
        #expect(without.playback.trickplayTileURL(itemID: "1", width: 320, tileIndex: 0) == nil)
    }

    private static func movieMedia(_ name: String) throws -> PlexMediaDTO {
        try #require(try PlexItemMappingTests.container(name).metadata.first?.media.first)
    }

    private func tileURL(_ backend: PlexBackend, index: Int) throws -> URL {
        try #require(backend.playback.trickplayTileURL(itemID: "1", width: 320, tileIndex: index))
    }

    @Test func trickplayTileIsOffsetJPEG() async throws {
        let (backend, _) = backend(stub: PlexTVStub(Self.trickplayAnswers("plex-movie-detail-indexes")))
        _ = try await backend.playback.offer(PlaybackRequest(itemID: "1", userID: "u", capabilities: .aetherEngine(), purpose: .stream))
        let url = try tileURL(backend, index: 7)
        #expect(url.path == "/library/parts/1/indexes/sd/14000", "tile 7 of a 2 s step")
        #expect(url.host == "10.0.0.5")
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "X-Plex-Token" }?.value == "server-token")

        let service = try #require(backend.playback as? PlexPlaybackService)
        service.client.routeGate?.reset()
        #expect(service.trickplayTileURL(itemID: "1", width: 320, tileIndex: 7) == nil, "nil before the proof")
    }

    @Test func aLongTitleGetsAtMostAboutSixHundredPreviews() async throws {
        let (backend, _) = backend(stub: PlexTVStub(Self.trickplayAnswers("plex-movie-detail-indexes-2h")))
        _ = try await backend.playback.offer(PlaybackRequest(itemID: "1", userID: "u", capabilities: .aetherEngine(), purpose: .stream))
        let media = try Self.movieMedia("plex-movie-detail-indexes-2h")
        let rendition = try #require(PlexMediaMapping.trickplay(for: media)?.values.first?.first)
        #expect(rendition.interval == .seconds(12))
        #expect(rendition.thumbnailCount == 600)
        #expect(try tileURL(backend, index: 5).path == "/library/parts/1/indexes/sd/60000")
        #expect(try tileURL(backend, index: 7).path == "/library/parts/1/indexes/sd/84000")
    }

    @Test func tilesStillResolvePastTheDetailCache() async throws {
        let stub = PlexTVStub(Self.trickplayAnswers("plex-movie-detail-indexes"))
        let client = PlexClient(httpClient: stub, deviceID: "device-1")
        client.baseURL = Self.lan
        client.accessToken = "server-token"
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        gate.record(Self.lan, identity: .matches, epoch: gate.epoch)
        client.routeGate = gate
        let items = PlexItemService(catalog: PlexCatalog(client: client, serverID: PlexTestData.serverOne))
        let service = PlexPlaybackService(client: client, items: items, detailReuse: .zero)
        _ = try await service.offer(PlaybackRequest(itemID: "1", userID: "u", capabilities: .aetherEngine(), purpose: .stream))
        #expect(service.trickplayTileURL(itemID: "1", width: 320, tileIndex: 3)?.path == "/library/parts/1/indexes/sd/6000")
    }

    @Test func previewHeightNeverExceedsTheDeliveredFrame() throws {
        func media(_ json: String) throws -> PlexMediaDTO {
            try PlexClient.decoder.decode(PlexMediaDTO.self, from: Data(json.utf8))
        }
        // 1920x1036 reported as 1.85: 320 / 1.85 = 172.97, floored to an even number.
        #expect(PlexMediaMapping.previewHeight(try media(#"{"id":"1","width":1920,"height":1036,"aspectRatio":1.85}"#)) == 172)
        // Anamorphic DVD: 720x480 shown at 16:9. width/height would say 213.
        #expect(PlexMediaMapping.previewHeight(try media(#"{"id":"1","width":720,"height":480,"aspectRatio":1.78}"#)) == 178)
        #expect(PlexMediaMapping.previewHeight(try media(#"{"id":"1","width":1920,"height":1036}"#)) == 172)
        #expect(PlexMediaMapping.previewHeight(try media(#"{"id":"1"}"#)) == 180)
    }

    @Test func chapterImagesUseMediaID() throws {
        let resolver = PlexArtworkResolver.self
        let base = Self.lan
        // Without the picture's own path there is no way to know the media id.
        #expect(resolver.url(for: .chapter(itemID: "1", index: 2, tag: "x"), base: base,
                             token: "t", maxWidth: 320, maxHeight: nil) == nil)
        let movie = try #require(PlexItemMappingTests.container("plex-movie-detail").metadata.first).toMediaItem(isDetail: true)
        #expect(movie.chapters?.compactMap { $0.image } == [.chapter(itemID: "1", index: 1, tag: "/library/media/1/chapterImages/1"),
                                                           .chapter(itemID: "1", index: 2, tag: "/library/media/1/chapterImages/2")])
        // The player asks with the item's id and the tag; the tag's path names the media.
        let fromPlayer = try #require(resolver.url(
            for: .chapter(itemID: "99", index: 0, tag: "/library/media/1/chapterImages/2"), base: base,
            token: "t", maxWidth: 320, maxHeight: nil))
        #expect(URLComponents(url: fromPlayer, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "url" }?.value
                == "/library/media/1/chapterImages/2")
    }

    // MARK: Paywall

    @Test func partForbiddenShowsPaywallNotice() async throws {
        let remote = URL(string: "https://203-0-113-5.abc.plex.direct:32400")!
        let (backend, _) = backend(base: remote, connections: [PlexConnection(uri: remote, isLocal: false, isRelay: false, isIPv6: false)])
        let route = PlaybackRoute(url: remote.appendingPathComponent("library/parts/1/1/file.mkv"), method: .directPlay)
        #expect(backend.playback.notice(forRefusal: 403, of: route) == PlayerNotice.plexPassNeededAwayFromHome)
        #expect(backend.playback.notice(forRefusal: 401, of: route) == nil)
        #expect(backend.playback.notice(forRefusal: 404, of: route) == nil)

        // End to end: the engine's own request for the part is answered 403.
        let server = try await ForbiddenHTTPServer.start()
        defer { server.stop() }
        let base = URL(string: "http://127.0.0.1:\(server.port)")!
        let (playing, stub) = self.backend(base: base, connections: [PlexConnection(uri: base, isLocal: false, isRelay: false, isIPv6: false)])
        let vm = try Self.viewModel(playing)
        var closedWith: String?
        vm.onServerEndedPlayback = { closedWith = $0 }
        await vm.startPlayback()
        #expect(server.hits > 0, "the engine asked for the part")
        #expect(closedWith == PlayerNotice.plexPassNeededAwayFromHome)
        #expect(vm.serverEndedNotice == closedWith)
        #expect(vm.errorMessage == nil, "a notice, not the error screen")
        #expect(vm.didStopPlayback)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(stub.sent.filter { $0.path == "/library/metadata/1" }.count == 1, "nothing retries")
    }

    /// A record found over GDM or typed in lists only plex.tv's connections, or none: a LAN address
    /// no connection names is local by its address. A stored URI with a trailing slash still matches.
    @Test func unlistedLANAddressIsNotThePaywall() {
        let plexDirect = URL(string: "https://10-0-0-5.abc.plex.direct:32400")!
        let (backend, _) = backend(connections: [PlexConnection(uri: plexDirect, isLocal: true, isRelay: false, isIPv6: false)])
        let lanRoute = PlaybackRoute(url: Self.lan.appendingPathComponent("library/parts/1/1/file.mkv"), method: .directPlay)
        #expect(backend.playback.notice(forRefusal: 403, of: lanRoute) == nil)

        let remote = URL(string: "https://203-0-113-5.abc.plex.direct:32400/")!
        backend.client.connections = [PlexConnection(uri: remote, isLocal: false, isRelay: false, isIPv6: false)]
        let remoteRoute = PlaybackRoute(url: URL(string: "https://203-0-113-5.abc.plex.direct:32400/library/parts/1/1/file.mkv")!,
                                        method: .directPlay)
        #expect(backend.playback.notice(forRefusal: 403, of: remoteRoute) == PlayerNotice.plexPassNeededAwayFromHome)
    }

    @Test func localForbiddenIsAnOrdinaryError() async throws {
        let server = try await ForbiddenHTTPServer.start()
        defer { server.stop() }
        let base = URL(string: "http://127.0.0.1:\(server.port)")!
        let (backend, _) = backend(base: base, connections: [PlexConnection(uri: base, isLocal: true, isRelay: false, isIPv6: false)])
        let route = PlaybackRoute(url: base.appendingPathComponent("library/parts/1/1/file.mkv"), method: .directPlay)
        #expect(backend.playback.notice(forRefusal: 403, of: route) == nil)
        // A record without listed connections: the address decides.
        backend.client.connections = []
        #expect(backend.playback.notice(forRefusal: 403, of: route) == nil)
        backend.client.connections = [PlexConnection(uri: base, isLocal: true, isRelay: false, isIPv6: false)]

        let vm = try Self.viewModel(backend)
        var closed = false
        vm.onServerEndedPlayback = { _ in closed = true }
        await vm.startPlayback()
        #expect(server.hits > 0)
        #expect(!closed)
        #expect(vm.serverEndedNotice == nil)
        #expect(vm.errorMessage != nil, "the ordinary error screen")
        vm.stopPlayback()
    }

    private static func viewModel(_ backend: PlexBackend) throws -> PlayerViewModel {
        // No item service, so a failed start asks the library nothing and the error path is the plain one.
        let item = try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"1","Name":"Test Movie One","Type":"Movie","RunTimeTicks":900230000}"#.utf8))
        let preferences = PlaybackPreferences(store: UserDefaults(suiteName: "test.plex.player.\(UUID().uuidString)")!)
        let vm = PlayerViewModel(item: item, startFromBeginning: true, playbackService: backend.playback, userID: "u",
                                 preferences: preferences)
        vm.streamingQuality = .original
        return vm
    }
}

/// A loopback HTTP server that answers every request with 403, the way PMS refuses a remote part
/// without Plex Pass (an instant reply of a few hundred bytes).
nonisolated final class ForbiddenHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "forbidden-http")
    private let lock = NSLock()
    private var _hits = 0
    private(set) var port: UInt16 = 0

    var hits: Int { lock.withLock { _hits } }

    private init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    static func start() async throws -> ForbiddenHTTPServer {
        let server = try ForbiddenHTTPServer()
        server.listener.newConnectionHandler = { [weak server] connection in server?.serve(connection) }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = OnceFlag()
            server.listener.stateUpdateHandler = { [weak server] state in
                switch state {
                case .ready:
                    if once.take() { continuation.resume(returning: server?.listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if once.take() { continuation.resume(throwing: error) }
                default: break
                }
            }
            server.listener.start(queue: server.queue)
        }
        server.port = port
        return server
    }

    func stop() { listener.cancel() }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] _, _, _, _ in
            if let self { self.lock.withLock { self._hits += 1 } }
            let body = "<html><head><title>Forbidden</title></head><body><h1>403 Forbidden</h1></body></html>"
            let reply = "HTTP/1.1 403 Forbidden\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

nonisolated private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    func take() -> Bool { lock.withLock { if taken { return false }; taken = true; return true } }
}

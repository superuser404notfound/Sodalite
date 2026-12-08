import AetherEngine
import Foundation
import Testing
@testable import Sodalite

/// Ruling R21: under a transcode or a server-written playlist, a subtitle the backend has no file for
/// is burned in by the server. The pick reopens the session with it, turning it off (or picking one
/// with a file) reopens without, and a backend that does not burn keeps the old behaviour.
@Suite("Subtitle burn-in", .serialized)
@MainActor
struct SubtitleBurnInTests {
    private static let lan = URL(string: "http://10.0.0.5:32400")!
    private nonisolated static let decisionPath = "/video/:/transcode/universal/decision"

    private nonisolated static func fixture(_ name: String) -> PlexTVStub.Answer {
        PlexTVStub.Answer(body: (try? ServerProbeBackendTests.fixture(name)) ?? Data())
    }

    private struct Rig {
        let vm: PlayerViewModel
        let stub: PlexTVStub
        let source: OfferedSource
    }

    /// The Plex test movie (an mkv the engine is told it cannot open) playing as a copy into HLS, with
    /// its embedded SRT (index 3, stream 4) and an external SRT (stream 7).
    private func plexRig() throws -> Rig {
        let stub = PlexTVStub { sent in
            switch sent.path {
            case "/library/metadata/1": Self.fixture("plex-movie-detail")
            case Self.decisionPath: Self.fixture("plex-decision-transcode")
            default: PlexTVStub.Answer(body: Data(#"{"MediaContainer":{"size":0}}"#.utf8))
            }
        }
        let client = PlexClient(httpClient: stub, deviceID: "device-1")
        client.baseURL = Self.lan
        client.accessToken = "server-token"
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        gate.record(Self.lan, identity: .matches, epoch: gate.epoch)
        gate.settle(epoch: gate.epoch)
        client.routeGate = gate
        var capabilities = PlaybackCapabilities.aetherEngine()
        capabilities.videoContainers.removeAll { $0 == "mkv" || $0 == "matroska" }
        let items = PlexItemService(catalog: PlexCatalog(client: client, serverID: PlexTestData.serverOne))
        let service = PlexPlaybackService(client: client, items: items, engineCapabilities: { capabilities })

        let data = try ServerProbeBackendTests.fixture("plex-movie-detail")
        var root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var container = try #require(root["MediaContainer"] as? [String: Any])
        var metadata = try #require(container["Metadata"] as? [[String: Any]])
        var media = try #require(metadata[0]["Media"] as? [[String: Any]])
        var parts = try #require(media[0]["Part"] as? [[String: Any]])
        var streams = try #require(parts[0]["Stream"] as? [[String: Any]])
        streams.append(["id": 7, "streamType": 3, "codec": "srt", "key": "/library/streams/7", "languageCode": "fra"])
        parts[0]["Stream"] = streams
        media[0]["Part"] = parts
        metadata[0]["Media"] = media
        container["Metadata"] = metadata
        root["MediaContainer"] = container
        let detail = try JSONDecoder().decode(PlexContainer<PlexMediaContainerDTO>.self,
                                              from: try JSONSerialization.data(withJSONObject: root)).mediaContainer.metadata[0]
        let source = try #require(PlexMediaMapping.sources(detail, capabilities: capabilities).first)

        let item = try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"1","Name":"Test Movie One","Type":"Movie","RunTimeTicks":900230000}"#.utf8))
        let vm = PlayerViewModel(
            item: item, startFromBeginning: false, playbackService: service, userID: "u",
            preferences: PlaybackPreferences(store: UserDefaults(suiteName: "test.burnin.\(UUID().uuidString)")!))
        vm.streamingQuality = .original
        vm.activePlaybackSource = source
        vm.mediaSourceID = source.id
        vm.subtitleStreams = PlayerViewModel.dedupedSubtitleStreams(from: source.tracks)
        vm.activePlayMethod = .directStream
        vm.openedRoute = PlaybackRoute(url: Self.lan.appendingPathComponent("video/:/transcode/universal/start.m3u8"),
                                       method: .directStream, subtitlesAsSidecars: true, servesHLSPlaylist: true)
        vm.hasReportedStart = true
        vm.playbackTime = 30
        return Rig(vm: vm, stub: stub, source: source)
    }

    private func value(_ name: String, in items: [URLQueryItem]) -> String? {
        items.first { $0.name == name }?.value
    }

    private func decisions(_ stub: PlexTVStub) -> [PlexTVStub.Sent] {
        stub.sent.filter { $0.path == Self.decisionPath }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("condition never held")
        throw CancellationError()
    }

    @Test func anEmbeddedPickWithoutAFileReopensWithABurn() async throws {
        let rig = try plexRig()
        defer { rig.vm.stopPlayback() }
        rig.vm.selectSubtitleTrack(id: 3, userInitiated: true)
        #expect(rig.vm.burnedSubtitleIndex == 3)
        try await waitUntil { !decisions(rig.stub).isEmpty }
        let decision = try #require(decisions(rig.stub).first)
        #expect(value("subtitles", in: decision.query) == "burn")
        let choice = try #require(rig.stub.sent.first { $0.method == "PUT" })
        #expect(value("subtitleStreamID", in: choice.query) == "4")
        #expect(rig.stub.sent.firstIndex { $0.method == "PUT" }! < rig.stub.sent.firstIndex { $0.path == Self.decisionPath }!)
    }

    @Test func turningABurnOffReopensWithoutIt() async throws {
        let rig = try plexRig()
        defer { rig.vm.stopPlayback() }
        rig.vm.burnedSubtitleIndex = 3
        rig.vm.activeSubtitleIndex = 3
        rig.vm.selectSubtitleTrack(id: nil, userInitiated: true)
        #expect(rig.vm.burnedSubtitleIndex == nil)
        try await waitUntil { !decisions(rig.stub).isEmpty }
        #expect(value("subtitles", in: try #require(decisions(rig.stub).first).query) == "none")
        // An audio the start rule names may be stored; a subtitle never is (R22).
        #expect(!rig.stub.sent.contains { $0.method == "PUT" && value("subtitleStreamID", in: $0.query) != nil })
    }

    @Test func aPickWithAFileEndsTheBurn() async throws {
        let rig = try plexRig()
        defer { rig.vm.stopPlayback() }
        let external = try #require(PlexExternalSubtitleIndex.index(forStreamID: 7))
        rig.vm.burnedSubtitleIndex = 3
        rig.vm.activeSubtitleIndex = 3
        rig.vm.selectSubtitleTrack(id: external, userInitiated: true)
        #expect(rig.vm.burnedSubtitleIndex == nil)
        #expect(rig.vm.pendingSessionCarry?.subtitleStreamIndex == external, "the reload loads it as a sidecar")
        try await waitUntil { !decisions(rig.stub).isEmpty }
        #expect(value("subtitles", in: try #require(decisions(rig.stub).first).query) == "none")
    }

    @Test func aPickWithAFileAndNoBurnStaysInPlace() async throws {
        let rig = try plexRig()
        defer { rig.vm.stopPlayback() }
        let external = try #require(PlexExternalSubtitleIndex.index(forStreamID: 7))
        rig.vm.selectSubtitleTrack(id: external, userInitiated: true)
        #expect(rig.vm.activeSubtitleIndex == external)
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.stub.sent.isEmpty)
    }

    /// The reload's carry brings the burned pick back: the menu shows it active, the app draws nothing
    /// and nothing reopens again.
    @Test func theBurnedTrackComesBackActiveAndUndrawn() async throws {
        let rig = try plexRig()
        defer { rig.vm.stopPlayback() }
        rig.vm.burnedSubtitleIndex = 3
        rig.vm.subtitleCues = [SubtitleCue(id: 1, startTime: 0, endTime: 5, body: .text("line"))]
        rig.vm.selectSubtitleTrack(id: 3)
        #expect(rig.vm.activeSubtitleIndex == 3)
        #expect(rig.vm.subtitleCues.isEmpty)
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.stub.sent.isEmpty)
    }

    /// A backend that burns nothing (Jellyfin, Silo) is untouched: a pick under a transcode stays in
    /// place even where its sidecar URL is nil, as in this fake.
    @Test func aBackendThatDoesNotBurnNeverReopens() async throws {
        let service = RecordingPlaybackService()
        #expect(!service.burnsInSubtitleWithoutSidecar)
        let item = try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"ep-1","Name":"Episode","Type":"Episode","RunTimeTicks":36000000000}"#.utf8))
        let vm = PlayerViewModel(
            item: item, startFromBeginning: false, playbackService: service, userID: "user",
            preferences: PlaybackPreferences(store: UserDefaults(suiteName: "test.burnin.jf.\(UUID().uuidString)")!))
        defer { vm.stopPlayback() }
        vm.activePlayMethod = .transcode
        vm.hasReportedStart = true
        vm.playSessionID = "ps-1"
        vm.subtitleStreams = [MediaTrack(index: 3, kind: .subtitle, codec: "subrip", language: "eng",
                                         displayTitle: nil, title: nil, isDefault: nil, isForced: nil,
                                         isExternal: false, height: nil, width: nil, channels: nil,
                                         dynamicRange: nil, averageFrameRate: nil, realFrameRate: nil,
                                         profile: nil, bitRate: nil, dvProfile: nil)]
        vm.selectSubtitleTrack(id: 3, userInitiated: true)
        #expect(vm.burnedSubtitleIndex == nil)
        #expect(vm.activeSubtitleIndex == 3)
        try await Task.sleep(for: .milliseconds(100))
        #expect(service.killedEncodings.isEmpty)
        #expect(service.playbackInfoRequests.isEmpty)
    }
}

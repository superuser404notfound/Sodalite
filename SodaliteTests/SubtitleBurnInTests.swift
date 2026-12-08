import AetherEngine
import Foundation
import Testing
@testable import Sodalite

/// Ruling R21: under a transcode or a server-written playlist, a subtitle the backend has no file for
/// is burned in by the server. The pick reopens the session with it, turning it off (or picking one
/// with a file) reopens without, and a backend that does not burn keeps the old behaviour.
@Suite("Subtitle burn-in", .serialized, .timeLimit(.minutes(1)))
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
    private func plexRig(memory: TrackSelectionMemory? = nil) throws -> Rig {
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
            preferences: PlaybackPreferences(store: UserDefaults(suiteName: "test.burnin.\(UUID().uuidString)")!),
            trackMemory: memory)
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

    /// Waits for the stub to have answered `count` decisions. On the request itself, not a clock:
    /// a 2 s poll ran out on a cold simulator.
    private func waitForDecisions(_ stub: PlexTVStub, count: Int = 1) async {
        await stub.waitForSent { sent in sent.filter { $0.path == Self.decisionPath }.count >= count }
    }

    @Test func anEmbeddedPickWithoutAFileReopensWithABurn() async throws {
        let rig = try plexRig()
        defer { rig.vm.stopPlayback() }
        rig.vm.selectSubtitleTrack(id: 3, userInitiated: true)
        #expect(rig.vm.burnedSubtitleIndex == 3)
        await waitForDecisions(rig.stub)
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
        await waitForDecisions(rig.stub)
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
        await waitForDecisions(rig.stub)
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

    /// An automatic pick (the language rule after an audio change, mid-play) burns the same way a
    /// viewer's pick does, and records nothing in track memory.
    @Test func anAutomaticPickMidPlayReopensWithABurn() async throws {
        let rig = try plexRig()
        defer { rig.vm.stopPlayback() }
        rig.vm.preferences.preferredSubtitleLanguage = "eng"
        rig.vm.applyPreferredSubtitle(forAudioLanguage: "eng")
        #expect(rig.vm.burnedSubtitleIndex == 3)
        #expect(rig.vm.pendingSessionCarry?.subtitleStreamIndex == 3, "the reload shows it as on")
        await waitForDecisions(rig.stub)
        #expect(value("subtitles", in: try #require(decisions(rig.stub).first).query) == "burn")
    }

    /// During a load the pick only marks the burn; the load hands over to one reopen once its tracks
    /// resolved, starting where the load started, so no start report goes out for a session that
    /// carries no subtitle.
    @Test func theLanguageRuleDuringALoadReopensOnceItFinished() async throws {
        let rig = try plexRig()
        defer { rig.vm.stopPlayback() }
        rig.vm.hostLoadActive = true
        rig.vm.hasReportedStart = false
        rig.vm.resumePosition = .seconds(45)
        rig.vm.playbackTime = 0
        rig.vm.preferences.preferredSubtitleLanguage = "eng"
        rig.vm.applyPreferredSubtitle(forAudioLanguage: "eng")
        #expect(rig.vm.burnedSubtitleIndex == 3)
        #expect(rig.vm.activeSubtitleIndex == 3)
        try await Task.sleep(for: .milliseconds(100))
        #expect(decisions(rig.stub).isEmpty, "nothing reopens under the running load")

        #expect(rig.vm.reopenForAutomaticBurnIfPending())
        await waitForDecisions(rig.stub)
        let decision = try #require(decisions(rig.stub).first)
        #expect(value("subtitles", in: decision.query) == "burn")
        #expect(value("offset", in: decision.query) == "45")
        let choice = try #require(rig.stub.sent.first { $0.method == "PUT" })
        #expect(value("audioStreamID", in: choice.query) == "2", "the audio the load opened with stays")
        #expect(!rig.vm.reopenForAutomaticBurnIfPending(), "only once")
    }

    /// A rung switch from direct play into a transcode carries the embedded pick; the carry burns it.
    @Test func theCarryAfterARungSwitchBurnsTheEmbeddedPick() async throws {
        let rig = try plexRig()
        defer { rig.vm.stopPlayback() }
        rig.vm.hostLoadActive = true
        rig.vm.applySessionCarry(PlayerViewModel.SessionCarry(subtitleStreamIndex: 3,
                                                              secondarySubtitleStreamIndex: nil, speedIndex: 2))
        #expect(rig.vm.burnedSubtitleIndex == 3)
        #expect(rig.vm.reopenForAutomaticBurnIfPending())
        await waitForDecisions(rig.stub)
        #expect(value("subtitles", in: try #require(decisions(rig.stub).first).query) == "burn")
    }

    /// The next episode starts with no burn; its remembered or rule pick burns again.
    @Test func anItemSwitchBurnsTheNextItemsPickAgain() async throws {
        let rig = try plexRig()
        defer { rig.vm.stopPlayback() }
        rig.vm.burnedSubtitleIndex = 3
        let next = try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"1","Name":"Test Movie One","Type":"Movie","RunTimeTicks":900230000}"#.utf8))
        rig.vm.resetSessionState(.itemSwitch(to: next))
        #expect(rig.vm.burnedSubtitleIndex == nil)
        rig.vm.activePlaybackSource = rig.source
        rig.vm.mediaSourceID = rig.source.id
        rig.vm.subtitleStreams = PlayerViewModel.dedupedSubtitleStreams(from: rig.source.tracks)
        rig.vm.activePlayMethod = .directStream
        rig.vm.openedRoute = PlaybackRoute(url: Self.lan.appendingPathComponent("video/:/transcode/universal/start.m3u8"),
                                           method: .directStream, subtitlesAsSidecars: true, servesHLSPlaylist: true)
        rig.vm.hostLoadActive = true
        rig.vm.preferences.preferredSubtitleLanguage = "eng"
        rig.vm.resolveInitialTracks(audioLanguage: "eng")
        #expect(rig.vm.burnedSubtitleIndex == 3)
        #expect(rig.vm.reopenForAutomaticBurnIfPending())
        await waitForDecisions(rig.stub)
        #expect(value("subtitles", in: try #require(decisions(rig.stub).first).query) == "burn")
    }

    /// A same-item reset drops a burn reopen the replaced load had marked.
    @Test func aResetDropsAPendingBurnReopen() throws {
        let rig = try plexRig()
        defer { rig.vm.stopPlayback() }
        rig.vm.hostLoadActive = true
        rig.vm.selectSubtitleTrack(id: 3)
        rig.vm.resetSessionState(.sameItemReload)
        #expect(!rig.vm.reopenForAutomaticBurnIfPending())
    }

    private func memory() -> TrackSelectionMemory {
        TrackSelectionMemory(store: UserDefaults(suiteName: "test.burnin.memory.\(UUID().uuidString)")!)
    }

    /// The language rule (or a carry) landing on a track with a file while a burn runs ends the burn
    /// like a viewer's pick, and remembers nothing.
    @Test func anAutomaticSidecarPickEndsTheBurn() async throws {
        let memory = memory()
        let rig = try plexRig(memory: memory)
        defer { rig.vm.stopPlayback() }
        rig.vm.preferences.rememberTrackSelections = true
        let external = try #require(PlexExternalSubtitleIndex.index(forStreamID: 7))
        rig.vm.burnedSubtitleIndex = 3
        rig.vm.activeSubtitleIndex = 3
        rig.vm.selectSubtitleTrack(id: external, userInitiated: false)
        #expect(rig.vm.burnedSubtitleIndex == nil)
        #expect(rig.vm.pendingSessionCarry?.subtitleStreamIndex == external, "the reload loads it as the active sidecar")
        await waitForDecisions(rig.stub)
        #expect(value("subtitles", in: try #require(decisions(rig.stub).first).query) == "none")
        try await Task.sleep(for: .milliseconds(100))
        #expect(decisions(rig.stub).count == 1)
        #expect(memory.entries.isEmpty)
    }

    @Test func anAutomaticOffEndsTheBurn() async throws {
        let memory = memory()
        let rig = try plexRig(memory: memory)
        defer { rig.vm.stopPlayback() }
        rig.vm.preferences.rememberTrackSelections = true
        rig.vm.burnedSubtitleIndex = 3
        rig.vm.activeSubtitleIndex = 3
        rig.vm.selectSubtitleTrack(id: nil, userInitiated: false)
        #expect(rig.vm.burnedSubtitleIndex == nil)
        #expect(rig.vm.activeSubtitleIndex == nil)
        await waitForDecisions(rig.stub)
        #expect(value("subtitles", in: try #require(decisions(rig.stub).first).query) == "none")
        try await Task.sleep(for: .milliseconds(100))
        #expect(decisions(rig.stub).count == 1)
        #expect(memory.entries.isEmpty)
    }

    /// Ending a burn during a load waits for the load like adding one does.
    @Test func anAutomaticUnburnDuringALoadReopensOnceItFinished() async throws {
        let rig = try plexRig()
        defer { rig.vm.stopPlayback() }
        let external = try #require(PlexExternalSubtitleIndex.index(forStreamID: 7))
        rig.vm.hostLoadActive = true
        rig.vm.hasReportedStart = false
        rig.vm.burnedSubtitleIndex = 3
        rig.vm.activeSubtitleIndex = 3
        rig.vm.selectSubtitleTrack(id: external, userInitiated: false)
        #expect(rig.vm.burnedSubtitleIndex == nil)
        #expect(rig.vm.activeSubtitleIndex == external)
        try await Task.sleep(for: .milliseconds(100))
        #expect(decisions(rig.stub).isEmpty, "nothing reopens under the running load")

        #expect(rig.vm.reopenForAutomaticBurnIfPending())
        #expect(rig.vm.pendingSessionCarry?.subtitleStreamIndex == external)
        await waitForDecisions(rig.stub)
        #expect(value("subtitles", in: try #require(decisions(rig.stub).first).query) == "none")
        #expect(!rig.vm.reopenForAutomaticBurnIfPending(), "only once")
        try await Task.sleep(for: .milliseconds(100))
        #expect(decisions(rig.stub).count == 1)
    }

    /// The subtitles shown for a few seconds after a skip back never cost a transcoder start: a
    /// track only a burn could show is not opened, and closing never touches a running burn.
    @Test func skipBackWindowNeverReopensABurn() async throws {
        let rig = try plexRig()
        defer { rig.vm.stopPlayback() }
        rig.vm.preferences.subtitlesOnSkipBack = true
        rig.vm.preferences.preferredSubtitleLanguage = "eng"
        rig.vm.pendingSkipBackOrigin = 40
        rig.vm.openSkipBackSubtitlesIfNeeded(targetTime: 30)
        #expect(rig.vm.burnedSubtitleIndex == nil)
        #expect(rig.vm.activeSubtitleIndex == nil)
        #expect(rig.vm.skipBackSubtitleWindow == nil)

        rig.vm.burnedSubtitleIndex = 3
        rig.vm.activeSubtitleIndex = 3
        rig.vm.skipBackSubtitleWindow = SkipBackSubtitleWindow.State(origin: 40, landing: 30, streamIndex: 3)
        rig.vm.openSkipBackSubtitlesIfNeeded(targetTime: 50)
        #expect(rig.vm.skipBackSubtitleWindow == nil)
        try await Task.sleep(for: .milliseconds(150))
        #expect(decisions(rig.stub).isEmpty)
        #expect(rig.vm.burnedSubtitleIndex == 3)
        #expect(rig.vm.activeSubtitleIndex == 3)
    }

    /// The same for the window that answers the system's caption request on muted playback.
    @Test func systemCaptionWindowNeverReopens() async throws {
        let rig = try plexRig()
        defer { rig.vm.stopPlayback() }
        rig.vm.preferences.preferredSubtitleLanguage = "eng"
        rig.vm.openSystemCaptionWindow(for: SystemCaptionRequest(language: "eng"), volume: 0)
        #expect(rig.vm.burnedSubtitleIndex == nil)
        #expect(rig.vm.activeSubtitleIndex == nil)
        #expect(rig.vm.systemCaptionWindow == nil)

        rig.vm.burnedSubtitleIndex = 3
        rig.vm.activeSubtitleIndex = 3
        rig.vm.systemCaptionWindow = SystemCaptionWindow.State(streamIndex: 3)
        rig.vm.closeSystemCaptionWindowIfAudible(volume: 1)
        #expect(rig.vm.systemCaptionWindow == nil)
        try await Task.sleep(for: .milliseconds(150))
        #expect(decisions(rig.stub).isEmpty)
        #expect(rig.vm.burnedSubtitleIndex == 3)
        #expect(rig.vm.activeSubtitleIndex == 3)
    }

    /// An audio pick under a Plex copy into HLS reopens the session, and the reopen stores the new
    /// audio on the part before its decision. Picking back sends a second write naming that one.
    @Test func anAudioPickReopensWithAStreamChoiceBeforeTheDecision() async throws {
        let rig = try plexRig()
        defer { rig.vm.stopPlayback() }
        rig.vm.activeAudioIndex = 1
        rig.vm.selectAudioTrack(id: 2, userInitiated: true)
        await waitForDecisions(rig.stub, count: 1)
        rig.vm.selectAudioTrack(id: 1, userInitiated: true)
        await waitForDecisions(rig.stub, count: 2)
        let writes = rig.stub.sent.enumerated().filter { $0.element.method == "PUT" }
        #expect(writes.map { value("audioStreamID", in: $0.element.query) } == ["3", "2"])
        let decisionIndices = rig.stub.sent.indices.filter { rig.stub.sent[$0].path == Self.decisionPath }
        try #require(writes.count == 2 && decisionIndices.count == 2)
        #expect(writes[0].offset < decisionIndices[0], "each write goes out before its decision")
        #expect(decisionIndices[0] < writes[1].offset && writes[1].offset < decisionIndices[1])
    }

    /// A pick that lands while the reopen of the one before is still loading reopens again. Read off
    /// the route the reload had just cleared, it went to the engine and the server never heard of it.
    @Test func anAudioPickDuringTheReloadReopensAgain() async throws {
        let rig = try plexRig()
        defer { rig.vm.stopPlayback() }
        rig.vm.activeAudioIndex = 1
        rig.vm.selectAudioTrack(id: 2, userInitiated: true)
        #expect(rig.vm.openedRoute == nil, "the reload cleared the route it replaces")
        #expect(rig.vm.servesOneAudioPerTranscode)
        rig.vm.selectAudioTrack(id: 1, userInitiated: true)
        #expect(rig.vm.activeAudioIndex == 1)
        await waitForDecisions(rig.stub)
        let write = try #require(rig.stub.sent.first { $0.method == "PUT" })
        #expect(value("audioStreamID", in: write.query) == "2", "the second pick is the one the server is told")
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

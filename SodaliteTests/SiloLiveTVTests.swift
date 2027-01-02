import Foundation
import Testing
@testable import Sodalite

/// Silo's Live TV against answers shaped like its `docs/tv-api.md` and OpenAPI (0.24.3).
@Suite("Silo Live TV", .serialized)
@MainActor
struct SiloLiveTVTests {
    typealias Wire = SiloPlaybackTests.Wire

    private nonisolated static let capabilities = #"{"allowed":true,"state":"available","supported_modes":["scheduled","live"],"live_direct":true,"live_hevc":true,"live_quick_start":true,"live_stall_reports":true,"home_rows":true,"revision":"r","timeshift_window_seconds":300}"#
    private nonisolated static let grant = "grantgrantgrantgrant01"

    private nonisolated static func session(_ state: String, delivery: String = "direct", extra: String = "") -> String {
        let links = delivery == "direct"
            ? #""master_url":"","stream_url":"/api/v2/tv/live/s/\#(grant)/stream.ts""#
            : #""master_url":"/api/v2/tv/live/s/\#(grant)/master.m3u8""#
        return #"{"id":"s-1","channel_id":"ch-1","mode":"live","state":"\#(state)","delivery":"\#(delivery)",\#(links),"heartbeat_interval_seconds":15,"expires_at":"2026-01-02T18:04:50.000Z","inventory":{"captions":[]},"timeshift_window_seconds":300,"playback":{"method":"copy","source":{"video_codec":"mpeg2video","audio_codec":"ac3","interlaced":true},"video":{"action":"copy","codec":"h264","deinterlaced":false,"scaled":false},"audio":{"action":"transcode","codec":"aac"},"reasons":[{"code":"interlaced"}],"health":{"reconnects":0,"restarts":0},"measured_at":"2026-01-02T18:04:50.000Z"}\#(extra)}"#
    }

    private func make(_ answer: @escaping @Sendable (String, String, Int) -> (Int, String)?)
        -> (service: SiloLiveTVService, sessions: SiloLiveSessions, client: SiloClient, wire: Wire) {
        let wire = Wire { method, path, attempt in
            if let own = answer(method, path, attempt) { return own }
            return path == "/api/v2/tv/capabilities" ? (200, Self.capabilities) : nil
        }
        let client = SiloClient(httpClient: wire, deviceID: "device")
        client.baseURL = URL(string: "https://silo.example.com")!
        client.accessToken = "token"
        client.profileID = "profile-a"
        let sessions = SiloLiveSessions(client: client)
        let service = SiloLiveTVService(client: client, sessions: sessions, pollInterval: .zero) { _ in "installation" }
        return (service, sessions, client, wire)
    }

    private func open(_ service: SiloLiveTVService, direct: Bool = true) async throws -> PlaybackOffer {
        try await service.openLive(PlaybackRequest(itemID: "ch-1", userID: "profile-a", capabilities: nil, purpose: .live),
                                   maxStreamingBitrate: 1, enableDirectPlay: direct)
    }

    private func query(_ wire: Wire, _ path: String, _ name: String) -> [String] {
        wire.sent("GET", path).map { $0.query.first { $0.name == name }?.value ?? "-" }
    }

    // MARK: Channels

    @Test func channelsPageByOffsetAndCarryNumberLogoAndFavorite() async throws {
        let (service, _, _, wire) = make { _, path, _ in
            path == "/api/v2/tv/channels"
                ? (200, #"{"items":[{"id":"ch-1","name":"One","number":"1.1","logo_url":"/logo?sig=x","favorite":true,"listed":true,"mode":"live","tags":[]},{"broken":1}],"lineup_revision":"r","position":{"offset":200,"total":900}}"#)
                : nil
        }
        let page = try await service.getChannels(userID: "u", startIndex: 200, limit: 200, filter: .default)
        #expect(page.items.map(\.id) == ["ch-1"])
        #expect(page.items.first?.channelNumber == "1.1")
        #expect(page.items.first?.isFavorite == true)
        #expect(page.items.first?.artwork.primary != nil)
        #expect(page.totalRecordCount == 900)
        #expect(page.pageCount == 2)
        #expect(query(wire, "/api/v2/tv/channels", "offset") == ["200"])
        #expect(query(wire, "/api/v2/tv/channels", "mode") == ["live"])
        #expect(query(wire, "/api/v2/tv/channels", "favorites_only") == ["-"])
    }

    @Test(arguments: [
        #"{"allowed":true,"state":"disabled","supported_modes":["scheduled","live"]}"#,
        #"{"allowed":false,"state":"available","supported_modes":["scheduled","live"]}"#,
        #"{"allowed":true,"state":"available","supported_modes":["scheduled"]}"#,
        nil,
    ]) func aServerThatOffersNoLiveTVHasNoChannels(answer: String?) async throws {
        let (service, _, _, wire) = make { _, path, _ in
            guard path == "/api/v2/tv/capabilities" else { return nil }
            return answer.map { (200, $0) } ?? (404, #"{"type":"https://siloserver.org/problems/not_found","status":404}"#)
        }
        let page = try await service.getChannels(userID: "u", startIndex: 0, limit: 1, filter: .any)
        #expect(page.items.isEmpty)
        #expect(wire.sent("GET", "/api/v2/tv/channels").isEmpty)
    }

    // MARK: Guide

    /// The list asks for every row on its own while it scrolls.
    @Test func neighbouringRowsShareTheirGuideReads() async throws {
        let (service, _, _, wire) = make { _, path, _ in
            let channels = (0..<3).map { #"{"id":"ch-\#($0)","name":"C"}"# }
            return switch path {
            case "/api/v2/tv/channels": (200, #"{"items":[\#(channels.joined(separator: ","))],"position":{"offset":0,"total":3}}"#)
            case "/api/v2/tv/guide": (200, #"{"items":[\#(channels.map { #"{"channel":\#($0),"cells":[]}"# }.joined(separator: ","))],"page":{"has_more":false}}"#)
            default: nil
            }
        }
        _ = try await service.getChannels(userID: "u", startIndex: 0, limit: 200, filter: .default)
        let start = Date(timeIntervalSince1970: 0)
        async let first = service.getPrograms(channelIDs: ["ch-0"], userID: "u", start: start, end: start.addingTimeInterval(48 * 3600))
        async let second = service.getPrograms(channelIDs: ["ch-2"], userID: "u", start: start, end: start.addingTimeInterval(48 * 3600))
        _ = try await (first, second)
        #expect(wire.sent("GET", "/api/v2/tv/guide").count == 8)
        #expect(Set(query(wire, "/api/v2/tv/guide", "limit")) == ["20"])
    }

    /// Silo shows a run of programs under five minutes as one cell without a name.
    @Test func aRunOfShortProgramsStaysInTheGuideAndThePlayerNamesTheOneOnAir() async throws {
        let now = Date()
        func stamp(_ offset: TimeInterval) -> String { now.addingTimeInterval(offset).formatted(.iso8601) }
        let block = #"{"status":"block","start_at":"\#(stamp(-600))","end_at":"\#(stamp(600))","block":{"start_at":"\#(stamp(-600))","end_at":"\#(stamp(600))","program_count":5}}"#
        let onAir = #"{"id":"p-now","start_at":"\#(stamp(-60))","end_at":"\#(stamp(120))","title":"Clip"}"#
        let (service, _, _, wire) = make { _, path, _ in
            switch path {
            case "/api/v2/tv/guide": (200, #"{"items":[{"channel":{"id":"ch-1"},"cells":[\#(block)]}],"page":{"has_more":false}}"#)
            case "/api/v2/tv/on-now": (200, #"{"items":[{"channel":{"id":"ch-1"},"now":{"program":\#(onAir)}}]}"#)
            default: nil
            }
        }
        let guide = try await service.getPrograms(channelIDs: ["ch-1"], userID: "u", start: now.addingTimeInterval(-3600),
                                                  end: now.addingTimeInterval(47 * 3600))
        #expect(guide.count == 1)
        #expect(SiloLiveTV.isBlock(try #require(guide.first).id))
        #expect(try await service.programOverview(programID: try #require(guide.first).id) == nil)
        #expect(wire.sent("GET", "/api/v2/tv/on-now").isEmpty)

        let player = try await service.getPrograms(channelIDs: ["ch-1"], userID: "u", start: now.addingTimeInterval(-3600),
                                                   end: now.addingTimeInterval(3600))
        #expect(player.map(\.id) == ["p-now"])
        #expect(query(wire, "/api/v2/tv/on-now", "channel_id") == ["ch-1"])
    }

    @Test func aLongWindowIsReadInSixHourParts() {
        let start = Date(timeIntervalSince1970: 0)
        let windows = SiloLiveTV.windows(from: start, to: start.addingTimeInterval(13 * 3600))
        #expect(windows.map { $0.end.timeIntervalSince($0.start) / 3600 } == [6, 6, 1])
        #expect(SiloLiveTV.windows(from: start, to: start).isEmpty)
    }

    @Test func guideKeepsListedProgramsOnceAndSkipsPlaceholders() async throws {
        let row = #"{"channel":{"id":"ch-1","name":"One"},"cells":[{"status":"unavailable","start_at":"2026-01-02T17:00:00.000Z","end_at":"2026-01-02T18:00:00.000Z"},{"status":"program","program":{"id":"p1","channel_id":"ch-1","start_at":"2026-01-02T18:00:00.000Z","end_at":"2026-01-03T02:00:00.000Z","title":"Match","subtitle":"Final","kind":"sports","categories":["Football"],"is_live":true,"is_new":false}},{"status":"program","program":{"id":"p2","start_at":"2026-01-03T02:00:00.000Z","end_at":"2026-01-03T03:00:00.000Z","title":"One","listing":"none","categories":[],"is_live":false,"is_new":false}}]}"#
        let (service, _, _, wire) = make { _, path, _ in
            path == "/api/v2/tv/guide" ? (200, #"{"items":[\#(row)],"page":{"has_more":false}}"#) : nil
        }
        let start = try #require(ISODateParser.parse("2026-01-02T17:00:00.000Z"))
        let programs = try await service.getPrograms(channelIDs: ["ch-1"], userID: "u", start: start,
                                                     end: start.addingTimeInterval(12 * 3600))
        #expect(programs.map(\.id) == ["p1"])
        #expect(programs.first?.channelId == "ch-1")
        #expect(programs.first?.isSports == true)
        #expect(programs.first?.episodeTitle == "Final")
        #expect(wire.sent("GET", "/api/v2/tv/guide").count == 2)
        #expect(Set(query(wire, "/api/v2/tv/guide", "channel_id")) == ["ch-1"])
    }

    /// Silo cuts a page that gets too large in time and says so in `end`.
    @Test func aGuideCutShortInTimeIsReadOn() async throws {
        let (service, _, _, wire) = make { _, path, attempt in
            guard path == "/api/v2/tv/guide" else { return nil }
            let end = attempt == 1 ? "2026-01-02T19:00:00.000Z" : "2026-01-02T21:00:00.000Z"
            return (200, #"{"items":[{"channel":{"id":"ch-1"},"cells":[{"program":{"id":"p\#(attempt)","start_at":"2026-01-02T18:00:00.000Z","end_at":"2026-01-02T19:00:00.000Z","title":"T"}}]}],"page":{"has_more":false},"end":"\#(end)"}"#)
        }
        let start = try #require(ISODateParser.parse("2026-01-02T17:00:00.000Z"))
        let programs = try await service.getPrograms(channelIDs: ["ch-1"], userID: "u", start: start,
                                                     end: start.addingTimeInterval(4 * 3600))
        #expect(Set(programs.map(\.id)) == ["p1", "p2"])
        #expect(query(wire, "/api/v2/tv/guide", "start") == ["2026-01-02T17:00:00Z", "2026-01-02T19:00:00Z"])
    }

    // MARK: Watching

    @Test func aTuneWaitsForTheChannelAndPlaysTheSourcesOwnStream() async throws {
        let (service, sessions, _, wire) = make { method, path, attempt in
            switch (method, path) {
            case ("POST", "/api/v2/tv/channels/ch-1/session"): (201, Self.session("starting"))
            case ("GET", "/api/v2/tv/sessions/s-1"): (200, Self.session(attempt == 1 ? "starting" : "ready"))
            case ("DELETE", "/api/v2/tv/sessions/s-1"): (204, "")
            default: nil
            }
        }
        let offer = try await open(service)
        let source = try #require(offer.sources.first)
        let routes = service.liveServerRoutes(for: source)
        #expect(routes.tunerFile == URL(string: "https://silo.example.com/api/v2/tv/live/s/\(Self.grant)/stream.ts"))
        #expect(routes.transcode == nil)
        #expect(source.tracks?.map(\.codec) == ["mpeg2video", "ac3"])
        #expect(source.liveTuner?.rawValue == "s-1")
        #expect(sessions.holds("s-1"))

        let start = try #require(wire.sent("POST", "/api/v2/tv/channels/ch-1/session").first)
        let declared = try #require(start.json["client_capabilities"] as? [String: Any])
        let direct = try #require(declared["direct"] as? [String: Any])
        #expect(direct["interlaced"] as? Bool == true)
        #expect((direct["audio_codecs"] as? [String])?.contains("ac3") == true)
        #expect(start.json["installation_id"] as? String == "installation")

        try await service.closeLive(LiveTunerHandle(rawValue: "s-1"))
        #expect(!sessions.holds("s-1"))
        #expect(wire.sent("DELETE", "/api/v2/tv/sessions/s-1").first?.query.first?.name == "release")
    }

    @Test func withoutTheOwnStreamAPlaylistPlays() async throws {
        let (service, _, _, wire) = make { method, path, _ in
            path == "/api/v2/tv/channels/ch-1/session" ? (201, Self.session("ready", delivery: "hls")) : nil
        }
        let source = try #require(try await open(service, direct: false).sources.first)
        let routes = service.liveServerRoutes(for: source)
        #expect(routes.tunerFile == nil)
        #expect(routes.transcode?.lastPathComponent == "master.m3u8")
        #expect(source.tracks?.map(\.codec) == ["h264", "aac"])
        let declared = wire.sent("POST", "/api/v2/tv/channels/ch-1/session").first?.json["client_capabilities"] as? [String: Any]
        #expect(declared?["direct"] == nil)
        #expect(declared?["video_codecs"] as? [String] == ["hevc"])
    }

    /// Each tile of a multiview is a player of its own, or the second would end the first.
    @Test func everyTuneIsItsOwnPlayer() async throws {
        let (service, _, _, wire) = make { method, path, _ in
            path == "/api/v2/tv/channels/ch-1/session" ? (201, Self.session("ready")) : nil
        }
        _ = try await open(service)
        _ = try await open(service)
        let players = wire.sent("POST", "/api/v2/tv/channels/ch-1/session").compactMap { $0.json["player_instance_id"] as? String }
        #expect(Set(players).count == 2)
    }

    @Test func aRefusedStartSaysWhy() async throws {
        let (service, _, _, _) = make { method, path, _ in
            path == "/api/v2/tv/channels/ch-1/session"
                ? (503, #"{"type":"https://siloserver.org/problems/dependency_unavailable","status":503,"detail":"for logs","errors":[{"code":"repeating_clip","message":"m"}]}"#)
                : nil
        }
        await #expect(throws: LiveTuneRefused(message: SiloLiveTV.refusal(type: nil, code: "repeating_clip"))) {
            try await open(service)
        }
    }

    @Test func aChannelThatEndsWhileItOpensIsClosedAgain() async throws {
        let (service, sessions, _, wire) = make { method, path, _ in
            switch (method, path) {
            case ("POST", "/api/v2/tv/channels/ch-1/session"): (201, Self.session("starting"))
            case ("GET", "/api/v2/tv/sessions/s-1"):
                (200, Self.session("ended", extra: #","end_reason":"unsupported_source","refusal":{"type":"tv_unsupported_source"}"#))
            case ("DELETE", "/api/v2/tv/sessions/s-1"): (410, #"{"type":"x/tv_session_ended","status":410}"#)
            default: nil
            }
        }
        await #expect(throws: LiveTuneRefused(message: SiloLiveTV.refusal(type: "tv_unsupported_source", code: nil))) {
            try await open(service)
        }
        #expect(!sessions.holds("s-1"))
        #expect(wire.sent("DELETE", "/api/v2/tv/sessions/s-1").count == 1)
    }

    @Test func heartbeatsRunUntilTheCloseAndCarryThePause() async throws {
        let (_, sessions, client, wire) = make { method, path, _ in
            path == "/api/v2/tv/sessions/s-1/heartbeat" ? (200, "{}") : (204, "")
        }
        sessions.open(id: "s-1", profile: try #require(client.profileBinding), release: true,
                      interval: .milliseconds(5), sender: sessions.sender())
        let reporter = SiloPlaybackReporter(client: client, ledger: SiloPlaybackLedger(), liveSessions: sessions, profileID: "profile-a")
        let beats = { wire.sent("POST", "/api/v2/tv/sessions/s-1/heartbeat") }
        while beats().isEmpty { await Task.yield() }
        #expect(beats().first?.json["is_paused"] as? Bool == false)

        try await reporter.reportProgress(PlaybackEvent(itemID: "ch-1", versionID: nil, session: PlaybackSessionHandle(rawValue: "s-1"),
                                                        position: .seconds(5), isPaused: true, method: .directPlay, liveTuner: nil))
        while beats().last?.json["is_paused"] as? Bool != true { await Task.yield() }
        // Another profile took over: the heartbeat still belongs to the one that tuned.
        client.profileID = "profile-b"
        let before = beats().count
        while beats().count <= before + 1 { await Task.yield() }
        #expect(beats().last?.headers["X-Profile-Id"] == "profile-a")

        try await sessions.close(id: "s-1")
        #expect(wire.sent("DELETE", "/api/v2/tv/sessions/s-1").first?.headers["X-Profile-Id"] == "profile-a")
    }

    /// Leaving home Wi-Fi: the heartbeat has to follow to the address of now.
    @Test func aNewAddressIsStillTheSameAccount() {
        let client = make { _, _, _ in nil }.client
        let before = (account: client.accountEpoch, identity: client.identityEpoch)
        client.baseURL = URL(string: "https://away.example.com")!
        #expect(client.accountEpoch == before.account)
        #expect(client.identityEpoch != before.identity)
        client.accessToken = "someone-else"
        #expect(client.accountEpoch != before.account)
    }

    @Test(arguments: ["stopped_by_admin", "outranked", "repeating_clip", "access_changed"])
    func anEndSiloMeansIsNotReopened(reason: String) async throws {
        let (service, _, _, _) = make { method, path, attempt in
            switch (method, path) {
            case ("POST", "/api/v2/tv/channels/ch-1/session"): (201, Self.session("ready"))
            case ("GET", "/api/v2/tv/sessions/s-1"): (200, Self.session("ended", extra: #","end_reason":"\#(reason)""#))
            default: nil
            }
        }
        _ = try await open(service)
        #expect(await service.endedForGood(LiveTunerHandle(rawValue: "s-1"))
                == LiveTuneRefused(message: SiloLiveTV.refusal(type: nil, code: reason)))
    }

    @Test func anInterruptedChannelMayOpenAgain() async throws {
        let (service, _, _, _) = make { method, path, _ in
            switch (method, path) {
            case ("POST", "/api/v2/tv/channels/ch-1/session"): (201, Self.session("ready"))
            case ("GET", "/api/v2/tv/sessions/s-1"): (200, Self.session("ended", extra: #","end_reason":"upstream_lost""#))
            default: nil
            }
        }
        let source = try #require(try await open(service).sources.first)
        #expect(source.liveRoute?.rewindLimit == .seconds(300))
        #expect(await service.endedForGood(LiveTunerHandle(rawValue: "s-1")) == nil)
    }

    @Test func oneFailedStatusReadDoesNotEndTheTune() async throws {
        let (service, _, _, _) = make { method, path, attempt in
            switch (method, path) {
            case ("POST", "/api/v2/tv/channels/ch-1/session"): (201, Self.session("starting"))
            case ("GET", "/api/v2/tv/sessions/s-1"):
                attempt == 1 ? (503, #"{"type":"x/dependency_unavailable","status":503}"#) : (200, Self.session("ready"))
            default: nil
            }
        }
        #expect(try await open(service).sources.count == 1)
    }

    @Test func oneDropKeepsTheChannelsOwnStream() {
        #expect(!PlayerViewModel.leavesOwnStream(hasPlayed: true, droppedAgain: false))
        #expect(PlayerViewModel.leavesOwnStream(hasPlayed: true, droppedAgain: true))
        #expect(PlayerViewModel.leavesOwnStream(hasPlayed: false, droppedAgain: false))
    }

    /// Silo says `expired` after a long pause and after a lost connection.
    @Test func onlyALongPauseEndsAChannelForGood() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let session = try decoder.decode(SiloTVSessionDTO.self, from: Data(
            #"{"id":"s","state":"ended","end_reason":"expired","timeshift_window_seconds":300}"#.utf8))
        #expect(SiloLiveTV.endedForGood(session, pausedFor: .seconds(60)) == nil)
        #expect(SiloLiveTV.endedForGood(session, pausedFor: .seconds(301)) != nil)
    }
}

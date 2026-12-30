import Foundation
import Testing
@testable import Sodalite

/// Reports go out as neutral `PlaybackEvent`s through a `PlaybackSession`. Every body and number here
/// was captured from the code before that move (the three report structs built by hand), so a change
/// to one of these literals is a change on the wire. Bodies compare as sorted-key JSON: the encoder
/// writes the keys in a different order on every run, before and after.
@Suite("Playback sessions", .serialized)
@MainActor
struct PlaybackSessionTests {

    private func services(_ kind: ServerKind = .jellyfin) -> (ReportBodyRecorder, JellyfinClient, JellyfinPlaybackService) {
        let http = ReportBodyRecorder()
        let client = JellyfinClient(httpClient: http)
        client.baseURL = URL(string: "https://jf.example/jellyfin")
        client.accessToken = "tok"
        client.serverKind = kind
        return (http, client, JellyfinPlaybackService(client: client))
    }

    private func session(_ service: JellyfinPlaybackService, item: String = "i1", version: String = "src1",
                         handle: String?) -> PlaybackSession {
        PlaybackSession(itemID: item, versionID: version, handle: handle.map(PlaybackSessionHandle.init(rawValue:))) {
            service
        }
    }

    // MARK: - Bodies

    @Test func startBodyUnchanged() async throws {
        let (http, _, service) = services()
        try await session(service, handle: "ps1").start(at: .playhead(seconds: 1234.5678), method: .directPlay)
        let sent = try #require(http.sent.first)
        #expect(sent.method == "POST")
        #expect(sent.url == "https://jf.example/jellyfin/Sessions/Playing")
        #expect(sent.body == #"{"CanSeek":true,"ItemId":"i1","MediaSourceId":"src1","PlayMethod":"DirectPlay","PlaySessionId":"ps1","PositionTicks":12345678000}"#)
    }

    @Test func progressBodyUnchanged() async throws {
        let (http, _, service) = services()
        try await session(service, handle: "ps1").progress(at: .playhead(seconds: 600.25), isPaused: true, method: .directPlay)
        try await session(service, item: "i2", version: "src2", handle: "ps2")
            .progress(at: .playhead(seconds: 0), isPaused: false, method: .transcode)
        let sent = http.sent
        try #require(sent.count == 2)
        #expect(sent[0].url == "https://jf.example/jellyfin/Sessions/Playing/Progress")
        #expect(sent[0].body == #"{"CanSeek":true,"IsPaused":true,"ItemId":"i1","MediaSourceId":"src1","PlayMethod":"DirectPlay","PlaySessionId":"ps1","PositionTicks":6002500000}"#)
        #expect(sent[1].body == #"{"CanSeek":true,"IsPaused":false,"ItemId":"i2","MediaSourceId":"src2","PlayMethod":"Transcode","PlaySessionId":"ps2","PositionTicks":0}"#)
    }

    @Test func stopBodyUnchanged() async throws {
        let (http, client, service) = services()
        let stopped = session(service, handle: "ps-live")
        try await stopped.stop(at: .playhead(seconds: 42), method: .transcode,
                               liveTuner: LiveTunerHandle(rawValue: "live-ch1"))
        try await stopped.stopTranscode()
        let sent = http.sent
        try #require(sent.count == 2)
        #expect(sent[0].method == "POST")
        #expect(sent[0].url == "https://jf.example/jellyfin/Sessions/Playing/Stopped")
        #expect(sent[0].body == #"{"ItemId":"i1","LiveStreamId":"live-ch1","MediaSourceId":"src1","PlaySessionId":"ps-live","PositionTicks":420000000}"#)
        #expect(sent[1].method == "DELETE")
        #expect(sent[1].url == "https://jf.example/jellyfin/Videos/ActiveEncodings?deviceId=\(client.deviceID)&playSessionId=ps-live")
    }

    /// Emby answers Playing and Progress with 400 without a PlaySessionId, so a session without one
    /// gets the fallback id, the same one on all three reports, minted at the start.
    @Test func embyReportsShareOneFallbackSession() async throws {
        let (http, client, service) = services(.emby)
        let reported = session(service, handle: nil)
        try await reported.start(at: .playhead(seconds: 1234.5678), method: .directPlay)
        try await reported.progress(at: .playhead(seconds: 600.25), isPaused: true, method: .directPlay)
        try await reported.stop(at: .playhead(seconds: 42), method: .directPlay, liveTuner: nil)

        let sent = http.sent
        try #require(sent.count == 3)
        let ids = sent.compactMap(\.playSessionID)
        try #require(ids.count == 3)
        #expect(Set(ids).count == 1)
        let prefix = "sodalite-\(client.deviceID.prefix(8).lowercased())-i1-"
        let id = try #require(ids.first)
        #expect(id.hasPrefix(prefix))
        let suffix = id.dropFirst(prefix.count)
        #expect(suffix.count == 8 && suffix.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        #expect(sent.map { $0.body.replacingOccurrences(of: id, with: "<id>") } == [
            #"{"CanSeek":true,"ItemId":"i1","MediaSourceId":"src1","PlayMethod":"DirectPlay","PlaySessionId":"<id>","PositionTicks":12345678000}"#,
            #"{"CanSeek":true,"IsPaused":true,"ItemId":"i1","MediaSourceId":"src1","PlayMethod":"DirectPlay","PlaySessionId":"<id>","PositionTicks":6002500000}"#,
            #"{"ItemId":"i1","MediaSourceId":"src1","PlaySessionId":"<id>","PositionTicks":420000000}"#,
        ])
        // Jellyfin keeps getting no id.
        let (jellyfin, _, jellyfinService) = services()
        try await session(jellyfinService, handle: nil).start(at: .zero, method: .directPlay)
        #expect(jellyfin.sent.first?.playSessionID == nil)
    }

    // MARK: - Which account a report lands in

    /// LTM-201 on the player's path: the stop pins the session-bound service when the session closes,
    /// and goes out under that profile after another one took over.
    @Test func stopAfterProfileSwitchUsesTheStartingProfile() async throws {
        let http = RecordingHTTPClient()
        let container = DependencyContainer(
            keychainService: InMemoryKeychain(),
            httpClient: http,
            defaults: UserDefaults(suiteName: "t5-ltm-201-\(UUID().uuidString)")!
        )
        container.verifiesServerIdentity = false
        let server = JellyfinServer(id: "srv", name: "Home", internalURL: URL(string: "http://10.0.0.2:8096"), externalURL: nil)
        let parent = try JSONDecoder().decode(UserProfile.self, from: Data(#"{"Id":"parent","Name":"P","ServerId":"srv"}"#.utf8))
        try container.saveSession(server: server, user: parent, token: "tok-parent")

        let live = container.jellyfinPlaybackService
        let playing = PlaybackSession(itemID: "A", versionID: "src", handle: PlaybackSessionHandle(rawValue: "ps")) { live }
        let closing = playing.pinned(to: container.sessionBoundReportService(for: live))

        try container.switchToUser(
            RememberedUser(id: "child", serverID: "srv", name: "C", imageTag: nil, token: "tok-child"), server: server)
        try await closing.stop(at: .seconds(1), method: .directPlay, liveTuner: nil)

        let stops = http.sent.filter { $0.path == "/Sessions/Playing/Stopped" }
        #expect(stops.count == 1)
        #expect(stops.first?.headers["Authorization"]?.contains("tok-parent") == true)
        #expect(stops.first?.headers["Authorization"]?.contains("tok-child") == false)
    }

    /// LTM-201 at the player's own call site: the close made under the parent sends its stop with the
    /// parent's token, though the child is active by the time it runs.
    @Test func aVideoCloseMadeBeforeAProfileSwitchStopsUnderTheStartingProfile() async throws {
        let http = RecordingHTTPClient()
        let container = DependencyContainer(
            keychainService: InMemoryKeychain(),
            httpClient: http,
            defaults: UserDefaults(suiteName: "t6-ltm-201-\(UUID().uuidString)")!
        )
        container.verifiesServerIdentity = false
        let server = JellyfinServer(id: "srv", name: "Home", internalURL: URL(string: "http://10.0.0.2:8096"), externalURL: nil)
        let parent = try JSONDecoder().decode(UserProfile.self, from: Data(#"{"Id":"parent","Name":"P","ServerId":"srv"}"#.utf8))
        try container.saveSession(server: server, user: parent, token: "tok-parent")

        let movie = try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"A","Name":"A","Type":"Movie","RunTimeTicks":36000000000}"#.utf8))
        let vm = PlayerViewModel(
            item: movie, startFromBeginning: false, playbackService: container.jellyfinPlaybackService,
            userID: "parent",
            preferences: PlaybackPreferences(store: UserDefaults(suiteName: "t6-ltm-201-prefs-\(UUID())")!))
        vm.hasReportedStart = true
        vm.playSessionID = "ps"
        vm.mediaSourceID = "src"
        let close = vm.makeServerSessionClose(position: .seconds(1), refreshesShelf: false, container: container)

        try container.switchToUser(
            RememberedUser(id: "child", serverID: "srv", name: "C", imageTag: nil, token: "tok-child"), server: server)
        close()
        for _ in 0..<300 where !http.sent.contains(where: { $0.path == "/Sessions/Playing/Stopped" }) {
            try? await Task.sleep(for: .milliseconds(10))
        }

        let stops = http.sent.filter { $0.path == "/Sessions/Playing/Stopped" }
        #expect(stops.count == 1)
        #expect(stops.first?.headers["Authorization"]?.contains("tok-parent") == true)
        #expect(stops.first?.headers["Authorization"]?.contains("tok-child") == false)
    }

    /// FR-NET-2 through a session: music's reporter keys on the profile, so a re-login of the same
    /// profile keeps reporting, on the new token.
    @Test func musicReportsKeyOnTheProfileNotTheToken() async throws {
        let http = RecordingHTTPClient()
        let container = DependencyContainer(
            keychainService: InMemoryKeychain(),
            httpClient: http,
            defaults: UserDefaults(suiteName: "t5-fr-net-2-\(UUID().uuidString)")!
        )
        container.verifiesServerIdentity = false
        let server = JellyfinServer(id: "srv", name: "Home", internalURL: URL(string: "http://10.0.0.2:8096"), externalURL: nil)
        let parent = try JSONDecoder().decode(UserProfile.self, from: Data(#"{"Id":"parent","Name":"P","ServerId":"srv"}"#.utf8))
        try container.saveSession(server: server, user: parent, token: "tok-old")
        let resolver = container.boundPlaybackReporter()
        let track = PlaybackSession(itemID: "A", versionID: "src", handle: nil) { resolver() }

        try container.saveSession(server: server, user: parent, token: "tok-new")
        let pinned = try #require(track.pinned())
        try await pinned.stop(at: .seconds(1), method: .directPlay, liveTuner: nil)

        let stop = http.sent.first { $0.path == "/Sessions/Playing/Stopped" }
        #expect(stop?.headers["Authorization"]?.contains("tok-new") == true)
    }

    // MARK: - Positions

    /// The five stop positions captured from the old tick code. They cover the playhead fallback,
    /// then the end window, then the clamp.
    @Test func completionClampUnchanged() {
        func reported(playbackTime: Double, resumeTicks: Int64, runtimeTicks: Int64?, outro: Double?,
                      sourceTime: Double, duration: Double) -> Int64 {
            let playhead = PlayerViewModel.reportedPosition(playbackTime: playbackTime,
                                                            resume: Duration(jellyfinTicks: resumeTicks))
            let reached = NextEpisodePolicy.isInsideTriggerWindow(
                outroStartSeconds: outro, sourceTime: sourceTime,
                remainingSeconds: duration > 0 ? duration - playbackTime : .infinity)
            return PlaybackCompletionReport.position(playhead: playhead,
                                                     runtime: runtimeTicks.map(Duration.init(jellyfinTicks:)),
                                                     reachedEndOfContent: reached).jellyfinTicks
        }
        #expect(reported(playbackTime: 1234.5678, resumeTicks: 0, runtimeTicks: 36_000_000_000, outro: 3300,
                         sourceTime: 1234.5678, duration: 3600) == 12_345_678_000)
        #expect(reported(playbackTime: 3310.1, resumeTicks: 0, runtimeTicks: 36_000_000_000, outro: 3300,
                         sourceTime: 3310.1, duration: 3600) == 36_000_000_000)
        #expect(reported(playbackTime: 3590.5, resumeTicks: 0, runtimeTicks: 36_000_000_000, outro: nil,
                         sourceTime: 3590.5, duration: 3600) == 36_000_000_000)
        #expect(reported(playbackTime: 3590.5, resumeTicks: 0, runtimeTicks: nil, outro: nil,
                         sourceTime: 3590.5, duration: 3600) == 35_905_000_000)
        #expect(reported(playbackTime: 0, resumeTicks: 12_345_678_901, runtimeTicks: 36_000_000_000, outro: 3300,
                         sourceTime: 0, duration: 3600) == 12_345_678_901)
    }

    /// The stop's notification carries the position as a `Duration`, and the resume patch Home and
    /// the detail pages run on it lands where the old tick payload put it.
    @Test func progressNotificationCarriesDuration() async throws {
        let (_, _, service) = services()
        let closing = session(service, handle: "ps1").pinned(to: service)
        let position = Duration.playhead(seconds: 1234.5678)

        var received: [AnyHashable: Any]?
        let token = NotificationCenter.default.addObserver(forName: .playbackProgressDidChange, object: nil, queue: nil) {
            received = $0.userInfo
        }
        defer { NotificationCenter.default.removeObserver(token) }
        await PlayerViewModel.deliverStop(closing, at: position, method: .directPlay, liveTuner: nil,
                                          seriesID: "s1", serverID: "srv", refreshesShelf: false)

        let info = try #require(received)
        #expect(info[PlaybackProgressKey.itemID] as? String == "i1")
        #expect(info[PlaybackProgressKey.position] as? Duration == position)
        #expect(info[PlaybackProgressKey.seriesID] as? String == "s1")
        #expect(info[PlaybackProgressKey.serverID] as? String == "srv")

        let film = try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"i1","Name":"f","Type":"Movie","RunTimeTicks":36000000000}"#.utf8))
        for ticks: Int64 in [12_345_678_000, 34_000_000_000, 0] {
            var before = film
            before.setResumePosition(ticks)
            var after = film
            after.setResumePosition(Duration(jellyfinTicks: ticks))
            #expect(after.userState == before.userState)
            #expect(after.isFinished(byStopAt: Duration(jellyfinTicks: ticks)) == film.isFinished(byStopAt: ticks))
        }

        let home = HomeViewModel(libraryService: HomeConfigReloadTests.MockLibraryService(), imageService: ArtworkService(baseURLProvider: { nil }),
                                 userID: "u", serverID: "srv")
        home.isHidden = true
        home.scheduleReload(applying: PlaybackStop(itemID: "i1", position: position))
        #expect(home.pendingPositions["i1"]?.position.jellyfinTicks == 12_345_678_000)
    }

    /// Trakt's scrobble percentage, bit for bit what the old tick code computed.
    @Test func traktScrobbleSendsTheSameProgress() {
        let runtime = Duration(jellyfinTicks: 36_000_000_000)
        let captured: [(Double, UInt64)] = [
            (0, 0),
            (1234.5678, 4_630_023_205_403_287_251),
            (3599.99, 4_636_737_271_807_762_905),
            (4000, 4_636_737_291_354_636_288),
        ]
        for (seconds, bits) in captured {
            #expect(TraktService.scrobbleProgress(position: .playhead(seconds: seconds), runtime: runtime).bitPattern == bits)
        }
    }
}

/// Records every request with its body as sorted-key JSON.
final class ReportBodyRecorder: HTTPClientProtocol, @unchecked Sendable {
    struct Sent: Sendable {
        let method: String
        let url: String
        let body: String
        let playSessionID: String?
    }

    private let lock = NSLock()
    private var _sent: [Sent] = []
    var sent: [Sent] { lock.withLock { _sent } }

    private func note(_ baseURL: URL, _ endpoint: APIEndpoint, _ headers: [String: String]) throws -> Data {
        let request = try HTTPClient().buildRequest(baseURL: baseURL, endpoint: endpoint, headers: headers)
        var body = "nil"
        var session: String?
        if let data = request.httpBody, let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
            body = String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
            session = object["PlaySessionId"] as? String
        }
        lock.withLock {
            _sent.append(Sent(method: request.httpMethod ?? "", url: request.url?.absoluteString ?? "", body: body,
                              playSessionID: session))
        }
        return Data("{}".utf8)
    }

    func request<T: Decodable>(baseURL: URL, endpoint: APIEndpoint, headers: [String: String], responseType: T.Type) async throws -> T {
        try JSONDecoder().decode(T.self, from: try note(baseURL, endpoint, headers))
    }

    func request(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws {
        _ = try note(baseURL, endpoint, headers)
    }

    func requestData(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
        (try note(baseURL, endpoint, headers), HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

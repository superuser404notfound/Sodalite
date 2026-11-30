import Foundation
import Testing
@testable import Sodalite

/// Live TV plays through neutral offers and opaque tuner handles. Every request and URL here was
/// captured from the code before that move (the live PlaybackInfo, the close, the encoding stop and
/// the sessions ask), so a change to one of these literals is a change on the wire.
@Suite("Live playback mapping")
@MainActor
struct LivePlaybackMappingTests {

    static let openAnswer = #"""
    {"MediaSources":[{"Id":"src-ch1","Container":"ts","LiveStreamId":"live-ch1",
    "Path":"http://192.168.1.50:8096/LiveTv/LiveStreamFiles/8a26baf2/stream.ts",
    "SupportsDirectStream":true,"SupportsTranscoding":true,
    "TranscodingUrl":"/videos/ch1/master.m3u8?TranscodeReasons=AudioCodecNotSupported&ApiKey=srv",
    "MediaStreams":[{"Type":"Video","Codec":"h264","Index":0},{"Type":"Audio","Codec":"ac4","Index":1}]}],
    "PlaySessionId":"ps1"}
    """#

    private let request = PlaybackRequest(itemID: "ch1", userID: "u1", capabilities: .aetherEngine(), purpose: .live)

    private func services(_ http: LiveRequestRecorder) -> (client: JellyfinClient, playback: JellyfinPlaybackService,
                                                             live: JellyfinLiveTvService) {
        let client = JellyfinClient(httpClient: http)
        client.baseURL = URL(string: "https://jf.example/jellyfin")
        client.accessToken = "tok"
        return (client, JellyfinPlaybackService(client: client), JellyfinLiveTvService(client: client))
    }

    private func liveProfile() async throws -> Data {
        try JSONSerialization.data(withJSONObject: await DirectPlayProfile.deviceProfile(.aetherEngine(), purpose: .live),
                                   options: [.sortedKeys])
    }

    // MARK: - Requests

    @Test func liveOpenRequestUnchanged() async throws {
        let http = LiveRequestRecorder()
        http.defaultResponse = Data(Self.openAnswer.utf8)
        let live = services(http).live
        _ = try await live.openLive(request, maxStreamingBitrate: PlaybackCapabilities.liveCopyCeilingBitrate,
                                    enableDirectPlay: true)
        _ = try await live.openLive(request, maxStreamingBitrate: PlaybackCapabilities.liveCopyCeilingBitrate,
                                    enableDirectPlay: false)
        _ = try await live.peekLive(request, maxStreamingBitrate: PlaybackCapabilities.liveCopyCeilingBitrate)

        let sent = http.sent
        try #require(sent.count == 3)
        #expect(sent.map(\.method) == ["POST", "POST", "POST"])
        #expect(sent[0].url.absoluteString == "https://jf.example/jellyfin/Items/ch1/PlaybackInfo?UserId=u1&AutoOpenLiveStream=true&IsPlayback=true&StartTimeTicks=0&MaxStreamingBitrate=200000000")
        #expect(sent[0].bodyWithoutProfile == "{}")
        #expect(sent[1].url.absoluteString == "https://jf.example/jellyfin/Items/ch1/PlaybackInfo?UserId=u1&AutoOpenLiveStream=true&IsPlayback=true&StartTimeTicks=0&MaxStreamingBitrate=200000000")
        #expect(sent[1].bodyWithoutProfile == #"{"EnableDirectPlay":false}"#)
        #expect(sent[2].url.absoluteString == "https://jf.example/jellyfin/Items/ch1/PlaybackInfo?UserId=u1&AutoOpenLiveStream=false&IsPlayback=true&StartTimeTicks=0&MaxStreamingBitrate=200000000")
        #expect(sent[2].bodyWithoutProfile == "{}")
        let profile = try await liveProfile()
        #expect(sent.allSatisfy { $0.profile == profile })
    }

    @Test func liveReencodeRequestUnchanged() async throws {
        let http = LiveRequestRecorder()
        http.defaultResponse = Data(Self.openAnswer.utf8)
        _ = try await services(http).live.openLive(
            request, maxStreamingBitrate: PlaybackCapabilities.liveReencodeCapBitrate, enableDirectPlay: true)

        let sent = try #require(http.sent.first)
        #expect(sent.method == "POST")
        #expect(sent.url.absoluteString == "https://jf.example/jellyfin/Items/ch1/PlaybackInfo?UserId=u1&AutoOpenLiveStream=true&IsPlayback=true&StartTimeTicks=0&MaxStreamingBitrate=12000000")
        #expect(sent.bodyWithoutProfile == "{}")
        #expect(sent.profile == (try await liveProfile()))
    }

    @Test func liveCloseRequestUnchanged() async throws {
        let http = LiveRequestRecorder()
        let (client, _, live) = services(http)
        try await live.closeLive(LiveTunerHandle(rawValue: "live-ch1"))
        try await live.stopTranscode(PlaybackSessionHandle(rawValue: "ps1"))
        http.defaultResponse = Data("[]".utf8)
        _ = try await live.streamsOnAir()

        let sent = http.sent.map { "\($0.method) \($0.url.absoluteString.replacingOccurrences(of: client.deviceID, with: "<device>")) \($0.bodyWithoutProfile ?? "nil")" }
        #expect(sent == [
            "POST https://jf.example/jellyfin/LiveStreams/Close?LiveStreamId=live-ch1 nil",
            "DELETE https://jf.example/jellyfin/Videos/ActiveEncodings?deviceId=<device>&playSessionId=ps1 nil",
            "GET https://jf.example/jellyfin/Sessions nil",
        ])
    }

    /// The VOD transcode stop kept its request when it moved to a typed handle.
    @Test func playbackStopTranscodeRequestUnchanged() async throws {
        let http = LiveRequestRecorder()
        let (client, playback, _) = services(http)
        try await playback.stopTranscode(PlaybackSessionHandle(rawValue: "ps1"))
        let sent = try #require(http.sent.first)
        #expect(sent.method == "DELETE")
        #expect(sent.url.absoluteString == "https://jf.example/jellyfin/Videos/ActiveEncodings?deviceId=\(client.deviceID)&playSessionId=ps1")
    }

    // MARK: - The offer

    @Test func aLiveOfferCarriesTheTunerTheSessionAndTheFacts() async throws {
        let http = LiveRequestRecorder()
        http.defaultResponse = Data(Self.openAnswer.utf8)
        let offer = try await services(http).live.openLive(
            request, maxStreamingBitrate: PlaybackCapabilities.liveCopyCeilingBitrate, enableDirectPlay: true)

        #expect(offer.session == PlaybackSessionHandle(rawValue: "ps1"))
        let source = try #require(offer.sources.first)
        #expect(source.id == "src-ch1")
        #expect(source.liveTuner == LiveTunerHandle(rawValue: "live-ch1"))
        #expect(source.offersTranscode)
        #expect(source.tracks?.map(\.codec) == ["h264", "ac4"])
        #expect(source.liveRoute == LiveRouteFacts(
            needsVideoReencode: false, isRealReencode: true, offersAudioReencode: true,
            diagnosticReasons: ["AudioCodecNotSupported"], path: .tunerFile(streamID: "8a26baf2")))
    }

    /// The tuner file's path is kept server-relative, so the offer holds neither the server's LAN host
    /// nor a token.
    @Test func aLiveOfferHoldsNoAddressAndNoToken() throws {
        let response = try JSONDecoder().decode(PlaybackInfoResponse.self, from: Data(Self.openAnswer.utf8))
        let source = try #require(JellyfinLiveRoute.offer(from: response, itemID: "ch1").sources.first)
        #expect(source.recipe[.tunerFilePath] == "/LiveTv/LiveStreamFiles/8a26baf2/stream.ts")
        #expect(source.recipe[.tunerFilePath]?.contains("tok") == false)
    }

    @Test func aVodOfferCarriesNoLiveFacts() throws {
        let response = try JSONDecoder().decode(PlaybackInfoResponse.self, from: Data(Self.openAnswer.utf8))
        let source = try #require(JellyfinPlaybackRoute.offer(from: response, itemID: "ch1").sources.first)
        #expect(source.liveTuner == nil)
        #expect(source.liveRoute == nil)
    }

    // MARK: - Routes

    @Test func liveRouteURLUnchanged() async throws {
        let response = try JSONDecoder().decode(PlaybackInfoResponse.self, from: Data(Self.openAnswer.utf8))
        let source = try #require(JellyfinLiveRoute.offer(from: response, itemID: "ch1").sources.first)
        let routes = services(LiveRequestRecorder()).live.liveServerRoutes(for: source)
        #expect(routes.transcode?.absoluteString
            == "https://jf.example/jellyfin/videos/ch1/master.m3u8?TranscodeReasons=AudioCodecNotSupported&ApiKey=srv")
        #expect(routes.tunerFile?.absoluteString
            == "https://jf.example/jellyfin/LiveTv/LiveStreamFiles/8a26baf2/stream.ts?api_key=tok&ApiKey=tok")
        #expect(routes.staticStream?.absoluteString
            == "https://jf.example/jellyfin/Videos/ch1/stream.ts?MediaSourceId=src-ch1&api_key=tok&ApiKey=tok&Static=true")
    }

    @Test func aSourceWithoutThoseRoutesOffersNone() throws {
        let response = try JSONDecoder().decode(PlaybackInfoResponse.self, from: Data(
            #"{"MediaSources":[{"Id":"s","Path":"https://iptv.example/42.m3u8"}]}"#.utf8))
        let source = try #require(JellyfinLiveRoute.offer(from: response, itemID: "ch1").sources.first)
        #expect(services(LiveRequestRecorder()).live.liveServerRoutes(for: source)
            == LiveServerRoutes(transcode: nil, tunerFile: nil, staticStream: nil))
        #expect(source.liveRoute?.path == .upstream(URL(string: "https://iptv.example/42.m3u8")!))
    }

    /// Built at use time, so a route asked while a LAN address is unproved is nil, as the VOD routes are.
    @Test func liveRoutesWaitForTheAddressProof() throws {
        let lan = try #require(URL(string: "http://192.168.1.20:8096"))
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        let client = JellyfinClient()
        client.routeGate = gate
        client.baseURL = lan
        client.accessToken = "tok"
        let live = JellyfinLiveTvService(client: client)
        let response = try JSONDecoder().decode(PlaybackInfoResponse.self, from: Data(Self.openAnswer.utf8))
        let source = try #require(JellyfinLiveRoute.offer(from: response, itemID: "ch1").sources.first)
        #expect(live.liveServerRoutes(for: source) == LiveServerRoutes(transcode: nil, tunerFile: nil, staticStream: nil))

        gate.record(lan, identity: .matches, epoch: gate.epoch)
        let routes = live.liveServerRoutes(for: source)
        #expect(routes.tunerFile?.absoluteString
            == "http://192.168.1.20:8096/LiveTv/LiveStreamFiles/8a26baf2/stream.ts?api_key=tok&ApiKey=tok")
        #expect(routes.transcode != nil)
        #expect(routes.staticStream != nil)
    }

    // MARK: - Route facts (moved from the player with their tests)

    private func url(_ reasons: String) -> String {
        "/videos/1/master.m3u8?TranscodeReasons=\(reasons)&api_key=x"
    }

    private func facts(_ reasons: [String]?, _ transcodingURL: String?) throws -> LiveRouteFacts {
        var object: [String: Any] = ["Id": "src"]
        object["TranscodeReasons"] = reasons
        object["TranscodingUrl"] = transcodingURL
        let source = try JSONDecoder().decode(PlaybackMediaSource.self,
                                              from: JSONSerialization.data(withJSONObject: object))
        return try #require(source.offeredLive(itemID: "1").liveRoute)
    }

    /// Every case of the transcode-reason tests, with the answers the player's own heuristics gave
    /// for it before they moved. Each row reads (video re-encode, real re-encode, audio offer, reasons).
    @Test func liveRouteFactsMatchTheOldHeuristics() throws {
        typealias Case = (reasons: [String]?, url: String?, video: Bool, real: Bool, audio: Bool, listed: [String])
        let cases: [Case] = [
            (["AudioCodecNotSupported"], url("VideoCodecNotSupported"), true, true, true,
             ["AudioCodecNotSupported", "VideoCodecNotSupported"]),
            (nil, url("ContainerNotSupported"), false, false, false, ["ContainerNotSupported"]),
            (nil, nil, false, false, false, []),
            (["AudioCodecNotSupported"], nil, false, true, false, ["AudioCodecNotSupported"]),
            (nil, url("AudioCodecNotSupported"), false, true, true, ["AudioCodecNotSupported"]),
            (["VideoCodecNotSupported"], nil, true, true, false, ["VideoCodecNotSupported"]),
            (nil, url("AudioCodecNotSupported,VideoCodecNotSupported"), true, true, true,
             ["AudioCodecNotSupported", "VideoCodecNotSupported"]),
            (["ContainerNotSupported"], url("ContainerNotSupported"), false, false, false, ["ContainerNotSupported"]),
            (["ContainerBitrateExceedsLimit"], url("ContainerBitrateExceedsLimit"), false, false, false,
             ["ContainerBitrateExceedsLimit"]),
            (["SubtitleCodecNotSupported"], url("SubtitleCodecNotSupported"), false, false, false,
             ["SubtitleCodecNotSupported"]),
            (["AudioChannelsNotSupported"], url("AudioChannelsNotSupported"), false, false, false,
             ["AudioChannelsNotSupported"]),
            (["AudioCodecNotSupported"], url("AudioCodecNotSupported"), false, true, true, ["AudioCodecNotSupported"]),
            (["VideoCodecNotSupported"], url("VideoCodecNotSupported"), true, true, false, ["VideoCodecNotSupported"]),
        ]
        for c in cases {
            let f = try facts(c.reasons, c.url)
            #expect(f.needsVideoReencode == c.video, "\(c)")
            #expect(f.isRealReencode == c.real, "\(c)")
            #expect(f.offersAudioReencode == c.audio, "\(c)")
            #expect(f.diagnosticReasons == c.listed, "\(c)")
        }
    }

    @Test("the reasons are read from the field and the URL, since neither is reliable alone")
    func reasonsComeFromBothPlaces() {
        #expect(JellyfinLiveRoute.transcodeReasons(["AudioCodecNotSupported"], transcodingURL: url("VideoCodecNotSupported"))
            == ["AudioCodecNotSupported", "VideoCodecNotSupported"])
        #expect(JellyfinLiveRoute.transcodeReasons(nil, transcodingURL: url("ContainerNotSupported"))
            == ["ContainerNotSupported"])
        #expect(JellyfinLiveRoute.transcodeReasons(nil, transcodingURL: nil).isEmpty)
    }

    /// An audio-only mismatch is a real re-encode for the ROUTE: the tuner file carries the original
    /// audio, which is the one thing the server was told we cannot play.
    @Test("an audio codec the server cannot copy makes the TranscodingUrl worth taking")
    func audioReasonIsARealReencode() {
        #expect(JellyfinLiveRoute.isRealReencode(["AudioCodecNotSupported"], transcodingURL: nil))
        #expect(JellyfinLiveRoute.isRealReencode(nil, transcodingURL: url("AudioCodecNotSupported")))
        #expect(JellyfinLiveRoute.isRealReencode(["VideoCodecNotSupported"], transcodingURL: nil))
    }

    /// The guard on the split. The bitrate re-negotiation re-requests the whole source at a 12 Mbps
    /// 1080p video target, so letting an audio-only reason reach it would push a 20 Mbps HEVC
    /// broadcast through a video encode for the sake of its soundtrack.
    @Test("an audio-only mismatch never triggers the bitrate re-negotiation")
    func audioReasonIsNotAVideoReencode() {
        #expect(!JellyfinLiveRoute.needsVideoReencode(["AudioCodecNotSupported"], transcodingURL: nil))
        #expect(!JellyfinLiveRoute.needsVideoReencode(nil, transcodingURL: url("AudioCodecNotSupported")))
        #expect(JellyfinLiveRoute.needsVideoReencode(nil, transcodingURL: url("AudioCodecNotSupported,VideoCodecNotSupported")))
    }

    @Test("a reason that is neither codec keeps the copy-remux ranking", arguments: [
        "ContainerNotSupported", "ContainerBitrateExceedsLimit", "SubtitleCodecNotSupported",
        "AudioChannelsNotSupported",
    ])
    func unrelatedReasonsAreStillACopy(_ reason: String) {
        #expect(!JellyfinLiveRoute.isRealReencode([reason], transcodingURL: url(reason)))
    }

    /// The offer is only worth anything with a URL to consume it from: a reason without a
    /// TranscodingUrl leaves the route ranking with nothing but the tuner file, which carries the
    /// original soundtrack and is therefore silence for this channel.
    @Test("an audio re-encode counts only when there is a URL to take it from")
    func audioReencodeNeedsATranscodingURL() {
        #expect(JellyfinLiveRoute.offersAudioReencode(["AudioCodecNotSupported"], transcodingURL: url("AudioCodecNotSupported")))
        #expect(!JellyfinLiveRoute.offersAudioReencode(["AudioCodecNotSupported"], transcodingURL: nil))
    }

    @Test("a picture-only re-encode is not an offer to rebuild the sound")
    func videoReasonIsNotAnAudioOffer() {
        #expect(!JellyfinLiveRoute.offersAudioReencode(["VideoCodecNotSupported"], transcodingURL: url("VideoCodecNotSupported")))
    }

    @Test("the reason may arrive in the URL alone, as it does on some channels")
    func audioReencodeFromURLAlone() {
        #expect(JellyfinLiveRoute.offersAudioReencode(nil, transcodingURL: url("AudioCodecNotSupported")))
    }

    // MARK: - Paths

    @Test func aPathIsClassifiedOnce() {
        #expect(JellyfinLiveRoute.sourcePath("http://192.168.1.50:8096/LiveTv/LiveStreamFiles/8a26baf2/stream.ts")
            == .tunerFile(streamID: "8a26baf2"))
        #expect(JellyfinLiveRoute.sourcePath("http://192.168.1.50:8096/jellyfin/LiveTv/LiveStreamFiles/ab/stream.ts?x=1")
            == .tunerFile(streamID: "ab"))
        #expect(JellyfinLiveRoute.sourcePath("https://iptv.example/live/u/p/42.m3u8")
            == .upstream(URL(string: "https://iptv.example/live/u/p/42.m3u8")!))
        #expect(JellyfinLiveRoute.sourcePath("/media/tv/channel.ts") == .other)
        #expect(JellyfinLiveRoute.sourcePath("rtsp://cam.example/stream") == .other)
        #expect(JellyfinLiveRoute.sourcePath(nil) == .other)
        #expect(PlayerViewModel.liveTunerStreamID(.tunerFile(streamID: "8a26baf2")) == "8a26baf2")
        #expect(PlayerViewModel.liveTunerStreamID(.other) == nil)
    }

    // MARK: - The leftover sweep (#147)

    private func scratchDefaults() -> UserDefaults {
        let suite = "test.livePlaybackMapping.\(UUID().uuidString)"
        UserDefaults().removePersistentDomain(forName: suite)
        return UserDefaults(suiteName: suite)!
    }

    private func leftover(channel: String) -> OpenLiveStreamRecord {
        OpenLiveStreamRecord(userID: "u1", itemID: channel, tuner: LiveTunerHandle(rawValue: "live-\(channel)"),
                             mediaSourceID: "src-\(channel)", session: PlaybackSessionHandle(rawValue: "ps-\(channel)"),
                             openedAt: Date())
    }

    private func sweep(sessions: (String) -> String) async -> [String] {
        let defaults = scratchDefaults()
        LiveTunerLedger(defaults: defaults).remember(leftover(channel: "A"))
        let http = LiveRequestRecorder()
        let (client, playback, live) = services(http)
        http.responses["/Sessions"] = Data(sessions(client.deviceID).utf8)
        await LiveTunerLedger(defaults: defaults).sweep(targets: [.init(userID: "u1", playback: playback, live: live)])
        return http.sent.map { "\($0.method) \($0.url.path())" }
    }

    @Test func sweepLeavesAnotherDevicesChannel() async {
        let sent = await sweep { _ in #"[{"DeviceId":"phone-1","NowPlayingItem":{"Id":"A"}}]"# }
        #expect(sent == [
            "GET /jellyfin/Sessions",
            "DELETE /jellyfin/Videos/ActiveEncodings",
        ])
    }

    /// Our own session still listed as playing is the stop report that never arrived. The stop goes
    /// out first and the close after it, both inside the gate.
    @Test func sweepClosesOurOwnLeftover() async {
        let sent = await sweep { ours in #"[{"DeviceId":"\#(ours)","NowPlayingItem":{"Id":"A"}}]"# }
        #expect(sent == [
            "GET /jellyfin/Sessions",
            "DELETE /jellyfin/Videos/ActiveEncodings",
            "POST /jellyfin/Sessions/Playing/Stopped",
            "POST /jellyfin/LiveStreams/Close",
        ])
    }

    @Test func sessionWithoutDeviceIsNotThisDevice() async throws {
        let http = LiveRequestRecorder()
        let (client, _, live) = services(http)
        http.responses["/Sessions"] = Data(#"""
        [{"NowPlayingItem":{"Id":"A"}},
         {"DeviceId":"\#(client.deviceID)","NowPlayingItem":{"Id":"B"}},
         {"DeviceId":"phone-1"}]
        """#.utf8)
        let onAir = try await live.streamsOnAir()
        #expect(onAir.map(\.itemID) == ["A", "B", nil])
        #expect(onAir.map(\.isThisDevice) == [false, true, false])
        #expect(!LiveStreamSweep.mayClose(leftover(channel: "A"), onAir: onAir))
        #expect(LiveStreamSweep.mayClose(leftover(channel: "B"), onAir: onAir))
    }

    // MARK: - Ledger records (`sodalite.openLiveStreams`)

    /// The record exactly as it was stored before tuner handles were typed.
    private struct RecordBeforeHandles: Codable, Equatable {
        let userID: String
        let itemID: String
        let liveStreamID: String
        let mediaSourceID: String?
        let playSessionID: String?
        let openedAt: Date
    }

    @Test func ledgerRecordsFromThisBuildDecodeInTheOldShape() throws {
        let opened = Date(timeIntervalSince1970: 1_790_000_000)
        let now = OpenLiveStreamRecord(userID: "u1", itemID: "A", tuner: LiveTunerHandle(rawValue: "live-A"),
                                       mediaSourceID: "src-A", session: PlaybackSessionHandle(rawValue: "ps-A"),
                                       openedAt: opened)
        let old = RecordBeforeHandles(userID: "u1", itemID: "A", liveStreamID: "live-A", mediaSourceID: "src-A",
                                      playSessionID: "ps-A", openedAt: opened)

        #expect(try JSONDecoder().decode(RecordBeforeHandles.self, from: JSONEncoder().encode(now)) == old)
        let read = try JSONDecoder().decode(OpenLiveStreamRecord.self, from: JSONEncoder().encode(old))
        #expect(read == now)
        #expect(read.tuner == LiveTunerHandle(rawValue: "live-A"))
        #expect(read.session == PlaybackSessionHandle(rawValue: "ps-A"))

        let noSession = RecordBeforeHandles(userID: "u1", itemID: "A", liveStreamID: "live-A", mediaSourceID: nil,
                                            playSessionID: nil, openedAt: opened)
        #expect(try JSONDecoder().decode(OpenLiveStreamRecord.self, from: JSONEncoder().encode(noSession)).session == nil)

        // And through the ledger's own store, as a killed run left it.
        let defaults = scratchDefaults()
        defaults.set(try JSONEncoder().encode([old]), forKey: LiveTunerLedger.storageKey)
        #expect(LiveTunerLedger(defaults: defaults).orphans(userID: "u1") == [now])
    }
}

/// Records every request as `HTTPClient` would build it, and answers by path.
final class LiveRequestRecorder: HTTPClientProtocol, @unchecked Sendable {
    struct Sent: Sendable {
        let method: String
        let url: URL
        /// The body with `DeviceProfile` taken out, as sorted-key JSON.
        let bodyWithoutProfile: String?
        /// The `DeviceProfile` alone, as sorted-key JSON.
        let profile: Data?
    }

    private let lock = NSLock()
    private var _sent: [Sent] = []
    var responses: [String: Data] = [:]
    var defaultResponse = Data("{}".utf8)
    var sent: [Sent] { lock.withLock { _sent } }

    private func note(_ baseURL: URL, _ endpoint: APIEndpoint, _ headers: [String: String]) throws -> Data {
        let request = try HTTPClient().buildRequest(baseURL: baseURL, endpoint: endpoint, headers: headers)
        var bodyText: String?
        var profile: Data?
        if let body = request.httpBody,
           var object = try JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let p = object.removeValue(forKey: "DeviceProfile") {
                profile = try JSONSerialization.data(withJSONObject: p, options: [.sortedKeys])
            }
            bodyText = String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
                              as: UTF8.self)
        }
        return lock.withLock {
            _sent.append(Sent(method: request.httpMethod ?? "", url: request.url!, bodyWithoutProfile: bodyText,
                              profile: profile))
            return responses[endpoint.path] ?? defaultResponse
        }
    }

    func request<T: Decodable>(baseURL: URL, endpoint: APIEndpoint, headers: [String: String],
                               responseType: T.Type) async throws -> T {
        try JSONDecoder().decode(T.self, from: try note(baseURL, endpoint, headers))
    }

    func request(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws {
        _ = try note(baseURL, endpoint, headers)
    }

    func requestData(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
        let data = try note(baseURL, endpoint, headers)
        return (data, HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

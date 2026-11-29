import Foundation
import Testing
@testable import Sodalite

/// A Jellyfin PlaybackInfo answer into the offer the player, downloads and music negotiate with. The
/// URL literals are what the player opened before the offer existed.
@Suite("Playback offer mapping")
@MainActor
struct PlaybackOfferMappingTests {
    private func service(_ base: String = "https://jf.example/jellyfin") -> JellyfinPlaybackService {
        let client = JellyfinClient()
        client.baseURL = URL(string: base)
        client.accessToken = "tok"
        return JellyfinPlaybackService(client: client)
    }

    private func offer(_ sources: String, itemID: String = "item1") throws -> PlaybackOffer {
        let response = try JSONDecoder().decode(
            PlaybackInfoResponse.self, from: Data(#"{"MediaSources":[\#(sources)],"PlaySessionId":"ps-9"}"#.utf8))
        return JellyfinPlaybackRoute.offer(from: response, itemID: itemID)
    }

    private func source(_ json: String) throws -> OfferedSource {
        try #require(try offer(json).sources.first)
    }

    /// The route as the service builds it when asked, the way the launch and the warm ask.
    private func route(_ json: String, service: JellyfinPlaybackService? = nil) throws -> PlaybackRoute? {
        (service ?? self.service()).route(for: try source(json))
    }

    @Test func directPlayRouteURLUnchanged() throws {
        let offer = try offer(#"{"Id":"src9","Container":"mkv","SupportsDirectPlay":true}"#)
        let first = try #require(offer.sources.first)
        let route = try #require(service().route(for: first))
        #expect(route.method == .directPlay)
        #expect(route.url.absoluteString
            == "https://jf.example/jellyfin/Videos/item1/stream.mkv?MediaSourceId=src9&api_key=tok&ApiKey=tok&Static=true")
        #expect(route.isWarmable)
        #expect(offer.session == PlaybackSessionHandle(rawValue: "ps-9"))
        #expect(offer.sources.first?.version.id == "src9")
    }

    @Test func directStreamRouteURLUnchanged() throws {
        let route = try #require(try route(
            #"{"Id":"src1","Container":"mkv","SupportsDirectPlay":false,"SupportsDirectStream":true}"#))
        #expect(route.method == .directStream)
        #expect(route.url.absoluteString
            == "https://jf.example/jellyfin/Videos/item1/stream.mkv?MediaSourceId=src1&api_key=tok&ApiKey=tok")
        #expect(route.isWarmable)
    }

    @Test func transcodeRouteURLUnchanged() throws {
        let json = #"{"Id":"src1","Container":"mkv","SupportsTranscoding":true,"TranscodingUrl":"/videos/item1/master.m3u8?MediaSourceId=src1&AudioStreamIndex=1&ApiKey=tok"}"#
        for base in ["https://jf.example/jellyfin", "https://jf.example/jellyfin/"] {
            let offered = try source(json)
            let route = try #require(service(base).route(for: offered))
            #expect(route.method == .transcode)
            #expect(route.url.absoluteString
                == "https://jf.example/jellyfin/videos/item1/master.m3u8?MediaSourceId=src1&AudioStreamIndex=1&ApiKey=tok")
            #expect(!route.isWarmable, "warming a transcode URL would start a transcode nobody asked for")
            #expect(offered.transcodeDelivery == .playlist)
            #expect(service(base).transcodeURL(for: offered) == route.url)
        }
        let rootRoute = try #require(try route(json, service: service("http://10.0.0.5:8096/")))
        #expect(rootRoute.url.absoluteString
            == "http://10.0.0.5:8096/videos/item1/master.m3u8?MediaSourceId=src1&AudioStreamIndex=1&ApiKey=tok")
    }

    @Test func noRouteWhenNothingOffered() throws {
        let offered = try source(#"{"Id":"src1","Container":"mkv","SupportsDirectPlay":false,"SupportsDirectStream":false}"#)
        #expect(service().route(for: offered) == nil)
        #expect(offered.transcodeDelivery == nil)
        // Direct play without a token builds no URL, and the transcode is not tried instead.
        let client = JellyfinClient()
        client.baseURL = URL(string: "https://jf.example")
        let tokenless = try route(
            #"{"Id":"src1","SupportsDirectPlay":true,"TranscodingUrl":"/videos/item1/master.m3u8"}"#,
            service: JellyfinPlaybackService(client: client))
        #expect(tokenless == nil)
        #expect(try offer("").sources.isEmpty)
    }

    @Test func burnInDetectedLikeBefore() throws {
        func burns(_ url: String) throws -> Bool {
            try source(#"{"Id":"s","TranscodingUrl":"\#(url)"}"#).burnsInSubtitle
        }
        #expect(try burns("/master.m3u8?SubtitleStreamIndex=3&SubtitleMethod=Encode"))
        #expect(try burns("/master.m3u8?subtitlestreamindex=0&subtitlemethod=encode"))
        #expect(try !burns("/master.m3u8?SubtitleMethod=External"))
        // Jellyfin writes `SubtitleMethod=Encode` into every transcode URL, subtitle or not.
        #expect(try !burns("/master.m3u8?AudioStreamIndex=1&SubtitleMethod=Encode"))
        #expect(try !burns("/master.m3u8?SubtitleStreamIndex=-1&SubtitleMethod=Encode"))
        #expect(try !source(#"{"Id":"s","SupportsDirectPlay":true}"#).burnsInSubtitle)
    }

    @Test func requestedAudioReadFromTheTranscodeURL() throws {
        func requested(_ url: String?) throws -> Int? {
            let field = url.map { #","TranscodingUrl":"\#($0)""# } ?? ""
            return try source(#"{"Id":"s"\#(field)}"#).requestedAudioTrack
        }
        #expect(try requested("/videos/x/master.m3u8?MediaSourceId=s&AudioStreamIndex=2") == 2)
        #expect(try requested("/videos/x/master.m3u8?audiostreamindex=1") == 1)
        #expect(try requested("/videos/x/master.m3u8?MediaSourceId=s") == nil)
        #expect(try requested(nil) == nil)
    }

    @Test func playMethodEncodesTheSameStrings() throws {
        #expect([PlayMethod.directPlay, .directStream, .transcode].map(\.jellyfinValue)
            == ["DirectPlay", "DirectStream", "Transcode"])
        #expect([PlayMethod.directPlay, .directStream, .transcode].map(\.label)
            == ["DirectPlay", "DirectStream", "Transcode"])
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let start = JellyfinPlaybackStartDTO(itemId: "i", mediaSourceId: "m", playSessionId: "ps", positionTicks: 10,
                                        canSeek: true, playMethod: .transcode, audioStreamIndex: 1, subtitleStreamIndex: nil)
        #expect(String(decoding: try encoder.encode(start), as: UTF8.self)
            == #"{"AudioStreamIndex":1,"CanSeek":true,"ItemId":"i","MediaSourceId":"m","PlayMethod":"Transcode","PlaySessionId":"ps","PositionTicks":10}"#)
        let progress = JellyfinPlaybackProgressDTO(itemId: "i", mediaSourceId: "m", playSessionId: nil, positionTicks: 20,
                                              isPaused: false, canSeek: true, playMethod: .directStream,
                                              audioStreamIndex: nil, subtitleStreamIndex: 3)
        #expect(String(decoding: try encoder.encode(progress), as: UTF8.self)
            == #"{"CanSeek":true,"IsPaused":false,"ItemId":"i","MediaSourceId":"m","PlayMethod":"DirectStream","PositionTicks":20,"SubtitleStreamIndex":3}"#)
    }

    /// The transcode a download fetches is the source's transcode path on the verified base, built
    /// at plan time, without its token. Without a base path that is the URL the planner built before.
    /// With one (`/jellyfin`) the path is kept now, where `URL(relativeTo:)` dropped it and 404'd.
    @Test func downloadPlannerPicksTheSameRoute() throws {
        func plan(_ json: String, quality: StreamingQuality, base: String) throws -> DownloadPlanner.Plan {
            let source = try source(json)
            let base = try #require(URL(string: base))
            return DownloadPlanner.plan(itemID: "item1", source: source,
                                        transcodeURL: service(base.absoluteString).transcodeURL(for: source),
                                        quality: quality, runtime: Duration(jellyfinTicks: 36_000_000_000), audioStreamIndex: nil, baseURL: base)
        }
        let transcodeJSON = #"{"Id":"src1","Container":"mkv","Bitrate":40000000,"Size":9000000000,"SupportsTranscoding":true,"TranscodingUrl":"/videos/item1/master.m3u8?MediaSourceId=src1&api_key=tok&ApiKey=tok"}"#
        for base in ["https://jf.example", "https://jf.example/"] {
            let transcode = try plan(transcodeJSON, quality: .mbps4, base: base)
            #expect(transcode.route == .transcode)
            #expect(transcode.url.absoluteString == "https://jf.example/videos/item1/master.m3u8?MediaSourceId=src1")
            #expect(transcode.mediaFileExtension == "mp4")
        }
        let subpath = try plan(transcodeJSON, quality: .mbps4, base: "https://jf.example/jellyfin")
        #expect(subpath.url.absoluteString == "https://jf.example/jellyfin/videos/item1/master.m3u8?MediaSourceId=src1")

        // Under the cap the original is fetched, whatever the server offered.
        let kept = try plan(transcodeJSON, quality: .original, base: "https://jf.example")
        #expect(kept.route == .original)
        #expect(kept.url.absoluteString == "https://jf.example/Items/item1/Download")

        // A direct-play verdict next to a transcode path still downloads the transcode at a capped
        // rung, as the planner did when it read the path itself.
        let mixed = try plan(#"{"Id":"src1","Container":"mkv","Bitrate":40000000,"SupportsDirectPlay":true,"TranscodingUrl":"/videos/item1/master.m3u8?MediaSourceId=src1&ApiKey=tok"}"#,
                             quality: .mbps4, base: "https://jf.example")
        #expect(mixed.route == .transcode)
        #expect(mixed.url.absoluteString == "https://jf.example/videos/item1/master.m3u8?MediaSourceId=src1")

        // Direct play and no transcode path is the original, even at a rung that would cap the file.
        let direct = try plan(#"{"Id":"src1","Container":"mkv","Bitrate":40000000,"SupportsDirectPlay":true}"#,
                              quality: .mbps4, base: "https://jf.example")
        #expect(direct.route == .original)
        #expect(direct.mediaFileExtension == "mkv")
    }

    /// An offer holds no URL. Its route is built when asked, from the address and token as they
    /// stand, so an offer kept across a network change opens the new address, and none while the
    /// address has not proved itself (audit NET-201).
    @Test func aKeptOfferBuildsItsRouteFromTheAddressOfTheMoment() throws {
        let offered = try source(#"{"Id":"src9","Container":"mkv","SupportsDirectPlay":true}"#)
        #expect(!String(describing: offered).contains("http"))
        #expect(!String(describing: offered).contains("tok"))

        let client = JellyfinClient()
        client.baseURL = URL(string: "https://a.example")
        client.accessToken = "tok"
        let service = JellyfinPlaybackService(client: client)
        #expect(service.route(for: offered)?.url.host() == "a.example")

        client.baseURL = URL(string: "https://b.example")
        #expect(service.route(for: offered)?.url.absoluteString
            == "https://b.example/Videos/item1/stream.mkv?MediaSourceId=src9&api_key=tok&ApiKey=tok&Static=true")
    }

    /// A LAN address gets no token before it answered as this server, so no route either. A proof
    /// that the gate dropped again (a network change) takes the route away with it.
    @Test func aRouteAskedWhileTheAddressIsUnprovedIsNil() throws {
        let lan = try #require(URL(string: "http://192.168.1.20:8096"))
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        let client = JellyfinClient()
        client.routeGate = gate
        client.baseURL = lan
        client.accessToken = "tok"
        let service = JellyfinPlaybackService(client: client)
        let direct = try source(#"{"Id":"src9","Container":"mkv","SupportsDirectPlay":true}"#)
        #expect(service.route(for: direct) == nil)
        #expect(service.route(for: try source(#"{"Id":"src9","SupportsDirectStream":true}"#)) == nil)

        gate.record(lan, identity: .matches, epoch: gate.epoch)
        #expect(service.route(for: direct)?.url.host() == "192.168.1.20")

        gate.reset()
        #expect(service.route(for: direct) == nil)

        // A transcode path carries the server's ApiKey, and the tuner file URL our token, so both
        // wait for the proof like the direct routes.
        let transcode = try source(#"{"Id":"src9","TranscodingUrl":"/videos/x/master.m3u8?ApiKey=srv"}"#)
        // The tuner file as the live player gets it, through `liveServerRoutes(for:)`.
        let live = JellyfinLiveTvService(client: client)
        let tuner = try JSONDecoder().decode(PlaybackMediaSource.self, from: Data(
            #"{"Id":"src9","Path":"http://10.0.0.5:8096/LiveTv/LiveStreamFiles/abc/stream.ts"}"#.utf8)).offeredLive(itemID: "item1")
        #expect(service.route(for: transcode) == nil)
        #expect(service.transcodeURL(for: transcode) == nil)
        #expect(live.liveServerRoutes(for: tuner).tunerFile == nil)

        gate.record(lan, identity: .matches, epoch: gate.epoch)
        #expect(service.route(for: transcode)?.url.absoluteString
            == "http://192.168.1.20:8096/videos/x/master.m3u8?ApiKey=srv")
        #expect(live.liveServerRoutes(for: tuner).tunerFile?.absoluteString
            == "http://192.168.1.20:8096/LiveTv/LiveStreamFiles/abc/stream.ts?api_key=tok&ApiKey=tok")

        gate.reset()
        #expect(service.route(for: transcode) == nil)
        #expect(live.liveServerRoutes(for: tuner).tunerFile == nil)
    }

    /// The launch from a kept offer waits here for the proof, the way a request waits at the gate,
    /// and gets the request's refusal when the address never proves itself.
    @Test func awaitRouteProofWaitsLikeARequest() async throws {
        let lan = try #require(URL(string: "http://192.168.1.20:8096"))
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        let client = JellyfinClient()
        client.routeGate = gate
        client.baseURL = lan
        client.accessToken = "tok"
        let service = JellyfinPlaybackService(client: client)
        let transcode = try source(#"{"Id":"src9","TranscodingUrl":"/videos/x/master.m3u8?ApiKey=srv"}"#)
        #expect(service.route(for: transcode) == nil)

        let waiting = Task { try await service.awaitRouteProof() }
        for _ in 0..<5 { await Task.yield() }
        gate.record(lan, identity: .matches, epoch: gate.epoch)
        try await waiting.value
        #expect(service.route(for: transcode)?.url.absoluteString == "http://192.168.1.20:8096/videos/x/master.m3u8?ApiKey=srv")

        gate.reset()
        gate.settle(epoch: gate.epoch)
        await #expect(throws: APIError.self) { try await service.awaitRouteProof() }
        await #expect(throws: APIError.self) { _ = try await client.admittedBaseURL() }
    }

    /// An empty `TranscodingUrl` offers no transcode. The recipe already said so; the delivery and
    /// the download URL now agree, so a capped download keeps the original instead of fetching the
    /// server root.
    @Test func anEmptyTranscodingUrlOffersNoTranscode() throws {
        let json = #"{"Id":"src1","Container":"mkv","Bitrate":40000000,"Size":9000000000,"SupportsTranscoding":true,"TranscodingUrl":""}"#
        let offered = try source(json)
        #expect(offered.recipe.method == nil)
        #expect(offered.transcodeDelivery == nil)
        #expect(!offered.offersTranscode)
        #expect(service().transcodeURL(for: offered) == nil)
        let base = try #require(URL(string: "https://jf.example"))
        let plan = DownloadPlanner.plan(itemID: "item1", source: offered, transcodeURL: service(base.absoluteString).transcodeURL(for: offered),
                                        quality: .mbps4, runtime: Duration(jellyfinTicks: 36_000_000_000),
                                        audioStreamIndex: nil, baseURL: base)
        #expect(plan.route == .original)
        #expect(plan.url.absoluteString == "https://jf.example/Items/item1/Download")
    }

    @Test func transcodeDeliveryTellsAPlaylistFromAProgressiveFile() throws {
        #expect(try source(#"{"Id":"s","TranscodingUrl":"/videos/x/master.m3u8?a=1"}"#).transcodeDelivery == .playlist)
        #expect(try source(#"{"Id":"s","TranscodingUrl":"/videos/x/stream.mkv?VideoCodec=copy"}"#).transcodeDelivery == .progressive)
        #expect(try source(#"{"Id":"s","SupportsDirectPlay":true}"#).transcodeDelivery == nil)
    }

    @Test func musicAudioURLUnchanged() throws {
        let url = try #require(service().audioStreamURL(itemID: "t1", versionID: "s1", container: "flac"))
        #expect(url.absoluteString == "https://jf.example/jellyfin/Audio/t1/stream.flac?MediaSourceId=s1&api_key=tok&ApiKey=tok&Static=true")
        let fallback = try #require(service().audioStreamURL(itemID: "t1", versionID: "s1", container: nil))
        #expect(fallback.absoluteString == "https://jf.example/jellyfin/Audio/t1/stream.mp3?MediaSourceId=s1&api_key=tok&ApiKey=tok&Static=true")
    }

    /// A Live TV source handed in without routes still carries what the transcode URL says.
    @Test func aLiveSourceKeepsItsTranscodeFacts() throws {
        let live = try JSONDecoder().decode(PlaybackMediaSource.self, from: Data(
            #"{"Id":"live","TranscodingUrl":"/videos/live/master.m3u8?AudioStreamIndex=3"}"#.utf8))
            .offered(itemID: "live")
        #expect(live.requestedAudioTrack == 3)
    }
}

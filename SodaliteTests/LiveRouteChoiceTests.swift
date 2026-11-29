import Foundation
import Testing
@testable import Sodalite

/// Sodalite#70, second round: the reporter's build entered the HLS direct ingest with Jellyfin's own
/// tuner-file URL, failed there, and fell back onto the copy-remux the issue exists to remove. Both
/// decisions used to be observable only as a log line on a device, which is why a whole retest round
/// went by without either one being visible. They are pure functions now, and these hold them.
@Suite("Live route choice")
@MainActor
struct LiveRouteChoiceTests {

    private let tunerPath = "http://192.168.1.50:8096/LiveTv/LiveStreamFiles/8a26baf2/stream.ts"
    private let providerPath = "https://iptv.example/live/user/pass/42.m3u8"
    private let transcodeURL = URL(string: "https://jf.example/videos/1/master.m3u8")!
    private let tunerFileURL = URL(string: "https://jf.example/LiveTv/LiveStreamFiles/8a26baf2/stream.ts")!
    private let staticURL = URL(string: "https://jf.example/Videos/1/stream.ts?Static=true")!

    /// The decision as the player takes it, from a source the live mapping built out of this answer.
    private func eligibility(transcodingURL: String?, sourcePath: String?,
                             audioNeedsServerReencode: Bool = false) throws -> PlayerViewModel.LiveDirectEligibility {
        let source = try Self.liveSource(transcodingURL: transcodingURL, path: sourcePath)
        return PlayerViewModel.liveDirectIngestEligibility(
            offersTranscode: source.offersTranscode, path: source.liveRoute?.path,
            audioNeedsServerReencode: audioNeedsServerReencode)
    }

    private func unopenedUpstream(_ sourcePath: String?) throws -> URL? {
        PlayerViewModel.liveUnopenedDirectUpstream(
            path: try Self.liveSource(transcodingURL: nil, path: sourcePath).liveRoute?.path)
    }

    static func liveSource(transcodingURL: String?, path: String?) throws -> OfferedSource {
        var object: [String: Any] = ["Id": "src"]
        object["TranscodingUrl"] = transcodingURL
        object["Path"] = path
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(PlaybackMediaSource.self, from: data).offeredLive(itemID: "1")
    }

    // MARK: - Direct ingest eligibility

    @Test("Jellyfin's own tuner file never goes to the HLS ingest, TranscodingUrl or not")
    func tunerFileIsNotAnUpstream() throws {
        #expect(try eligibility(
            transcodingURL: "/videos/1/master.m3u8", sourcePath: tunerPath) == .pathIsJellyfinTunerFile)
    }

    @Test("a provider playlist on a remux channel is eligible")
    func providerPlaylistIsEligible() throws {
        #expect(try eligibility(
            transcodingURL: "/videos/1/master.m3u8", sourcePath: providerPath)
            == .eligible(URL(string: providerPath)!))
    }

    @Test("no TranscodingUrl is not a remux channel")
    func noTranscodingURL() throws {
        #expect(try eligibility(
            transcodingURL: nil, sourcePath: providerPath) == .notARemuxChannel)
    }

    @Test("a path that is not an http(s) URL is not an upstream")
    func nonHTTPPath() throws {
        #expect(try eligibility(
            transcodingURL: "/videos/1/master.m3u8", sourcePath: "/media/tv/channel.ts")
            == .pathNotAnUpstreamURL)
        #expect(try eligibility(
            transcodingURL: "/videos/1/master.m3u8", sourcePath: nil) == .pathNotAnUpstreamURL)
    }

    @Test("every ineligibility names itself, so the HUD line says which one happened")
    func reasonsAreDistinct() {
        let reasons = [
            PlayerViewModel.LiveDirectEligibility.notARemuxChannel.logReason,
            PlayerViewModel.LiveDirectEligibility.pathIsJellyfinTunerFile.logReason,
            PlayerViewModel.LiveDirectEligibility.pathNotAnUpstreamURL.logReason,
        ]
        #expect(Set(reasons).count == reasons.count)
    }

    // MARK: - Unopened answer (#204)

    @Test("an unopened answer naming a provider playlist goes direct, query and case aside")
    func unopenedProviderPlaylist() throws {
        #expect(try unopenedUpstream(providerPath)
            == URL(string: providerPath)!)
        let pluto = "https://service-stitcher.example/stitch/hls/channel/5f1/master.M3U8?deviceId=x&sid=y"
        #expect(try unopenedUpstream(pluto) == URL(string: pluto)!)
    }

    @Test("HDHomeRun, a raw-TS entry, a tuner file or a local path keep the open")
    func unopenedNonPlaylistOpens() throws {
        #expect(try unopenedUpstream("http://192.168.1.60:5004/auto/v5.1") == nil)
        #expect(try unopenedUpstream("http://iptv.example/live/u/p/42.ts") == nil)
        #expect(try unopenedUpstream("http://iptv.example/play?ch=42.m3u8") == nil)
        #expect(try unopenedUpstream(tunerPath) == nil)
        #expect(try unopenedUpstream("/media/tv/channel.m3u8") == nil)
        #expect(try unopenedUpstream(nil) == nil)
    }

    // MARK: - Server route ranking

    @Test("a copy-remux TranscodingUrl loses to the tuner file it would have copied")
    func tunerFileBeatsCopyRemux() {
        #expect(PlayerViewModel.chooseLiveServerRoute(
            transcodeURL: transcodeURL, tunerFileURL: tunerFileURL, staticURL: staticURL,
            transcodeIsReencode: false) == .tunerFile(tunerFileURL))
    }

    @Test("a real re-encode wins: the engine cannot get that stream from the tuner file")
    func reencodeBeatsTunerFile() {
        #expect(PlayerViewModel.chooseLiveServerRoute(
            transcodeURL: transcodeURL, tunerFileURL: tunerFileURL, staticURL: staticURL,
            transcodeIsReencode: true) == .transcode(transcodeURL))
    }

    @Test("with the tuner file abandoned, the copy-remux is still preferred over static")
    func retreatPrefersTranscode() {
        #expect(PlayerViewModel.chooseLiveServerRoute(
            transcodeURL: transcodeURL, tunerFileURL: nil, staticURL: staticURL,
            transcodeIsReencode: false) == .transcode(transcodeURL))
    }

    @Test("a channel with neither transcode nor tuner file takes the static route")
    func staticIsTheFallback() {
        #expect(PlayerViewModel.chooseLiveServerRoute(
            transcodeURL: nil, tunerFileURL: nil, staticURL: staticURL,
            transcodeIsReencode: false) == .staticStream(staticURL))
    }

    @Test("a tuner channel with no TranscodingUrl and no static support still reads the tuner file")
    func tunerFileWithoutAnyServerRoute() {
        #expect(PlayerViewModel.chooseLiveServerRoute(
            transcodeURL: nil, tunerFileURL: tunerFileURL, staticURL: nil,
            transcodeIsReencode: false) == .tunerFile(tunerFileURL))
    }

    @Test("nothing offered is nothing to play")
    func noRouteAtAll() {
        #expect(PlayerViewModel.chooseLiveServerRoute(
            transcodeURL: nil, tunerFileURL: nil, staticURL: nil, transcodeIsReencode: false) == nil)
    }

    /// An audio-only mismatch is a real re-encode for the ROUTE, so the transcode beats the tuner
    /// file it used to lose to.
    @Test("an audio-only re-encode now beats the tuner file it used to lose to")
    func audioReencodeWinsTheRoute() {
        let isReencode = JellyfinLiveRoute.isRealReencode(["AudioCodecNotSupported"], transcodingURL: nil)
        #expect(PlayerViewModel.chooseLiveServerRoute(
            transcodeURL: transcodeURL, tunerFileURL: tunerFileURL, staticURL: staticURL,
            transcodeIsReencode: isReencode) == .transcode(transcodeURL))
    }

    /// A provider playlist is the original stream, AC-4 and all. Ingesting it directly would be the
    /// one route that ends in silence for exactly the channel we kept alive for the server's sake.
    @Test("a channel whose sound only the server can build never goes to the direct ingest")
    func audioReencodeBlocksDirectIngest() throws {
        #expect(try eligibility(
            transcodingURL: "/videos/1/master.m3u8", sourcePath: providerPath,
            audioNeedsServerReencode: true) == .audioNeedsServerReencode)
        #expect(try eligibility(
            transcodingURL: "/videos/1/master.m3u8", sourcePath: providerPath,
            audioNeedsServerReencode: false) == .eligible(URL(string: providerPath)!))
    }

    @Test("that refusal names itself in the line too")
    func audioReencodeReasonIsDistinct() {
        #expect(PlayerViewModel.LiveDirectEligibility.audioNeedsServerReencode.logReason
            == "audio=needs_server_reencode")
    }

}

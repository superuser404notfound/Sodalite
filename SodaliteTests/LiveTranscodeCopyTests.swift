import Foundation
import Testing
@testable import Sodalite

/// Sodalite#262: a live remux whose only reason is `AudioCodecNotSupported` copies plain AAC, so it
/// must lose to the tuner file. A reconnect to the remux replays it from the moment of the tune; the
/// tuner file joins near live.
@Suite("Live transcode copy (#262)")
@MainActor
struct LiveTranscodeCopyTests {

    /// The shape of the reporter's TranscodingUrl (Jellyfin 12.1, M3U tuner behind Dispatcharr).
    nonisolated private static func remuxURL(_ extra: String = "", audioCodecs: String = "aac,ac3,eac3,mp3,mp2") -> String {
        "/videos/ch1/stream.ts?DeviceId=dev&MediaSourceId=src&VideoCodec=h264,hevc,mpeg2video,vc1,mpeg4"
            + "&AudioCodec=\(audioCodecs)&AudioStreamIndex=-1&VideoBitrate=199808000&AudioBitrate=192000"
            + "&PlaySessionId=ps1&ApiKey=srv&LiveStreamId=live-ch1&TranscodingMaxAudioChannels=2"
            + "&TranscodeReasons=AudioCodecNotSupported,DirectPlayError" + extra
    }

    nonisolated struct Audio: Sendable, CustomTestStringConvertible {
        var codec: String?
        var channels: Int?
        var bitRate: Int?
        var testDescription: String { "\(codec ?? "?") \(channels.map(String.init) ?? "?")ch" }

        var json: [String: Any] {
            var object: [String: Any] = ["Type": "Audio", "Index": -1]
            object["Codec"] = codec
            object["Channels"] = channels
            object["BitRate"] = bitRate
            return object
        }
    }

    private static func source(transcodingURL: String?, audio: [Audio]) throws -> OfferedSource {
        var streams: [[String: Any]] = [["Type": "Video", "Codec": "h264", "Index": -1]]
        streams += audio.map(\.json)
        var object: [String: Any] = [
            "Id": "src", "Container": "ts", "LiveStreamId": "live-ch1",
            "Path": "http://192.168.1.50:8096/LiveTv/LiveStreamFiles/8a26baf2/stream.ts",
            "SupportsTranscoding": true, "MediaStreams": streams,
            "TranscodeReasons": ["AudioCodecNotSupported", "DirectPlayError"],
        ]
        object["TranscodingUrl"] = transcodingURL
        let decoded = try JSONDecoder().decode(PlaybackMediaSource.self,
                                               from: JSONSerialization.data(withJSONObject: object))
        return decoded.offeredLive(itemID: "ch1")
    }

    private static let stereoAAC = Audio(codec: "aac", channels: 2, bitRate: 128_000)

    @Test("the reporter's channel: AAC stereo that the job copies is not a re-encode")
    func aacCopyIsNotAReencode() throws {
        let facts = try #require(try Self.source(transcodingURL: Self.remuxURL(), audio: [Self.stereoAAC]).liveRoute)
        #expect(!facts.isRealReencode)
        #expect(!facts.needsVideoReencode)
        #expect(!facts.offersAudioReencode)
        #expect(facts.diagnosticReasons == ["AudioCodecNotSupported", "DirectPlayError"])
    }

    @Test("so the tuner file wins over the remux")
    func tunerFileWinsOverTheCopy() throws {
        let facts = try #require(try Self.source(transcodingURL: Self.remuxURL(), audio: [Self.stereoAAC]).liveRoute)
        let transcode = try #require(URL(string: "https://jf.example/videos/ch1/stream.ts"))
        let tuner = try #require(URL(string: "https://jf.example/LiveTv/LiveStreamFiles/8a26baf2/stream.ts"))
        #expect(PlayerViewModel.chooseLiveServerRoute(
            transcodeURL: transcode, tunerFileURL: tuner, staticURL: nil,
            transcodeIsReencode: facts.isRealReencode) == .tunerFile(tuner))
    }

    @Test("anything the copy check cannot vouch for keeps the re-encode verdict", arguments: [
        // A codec outside the URL's list (the AC-4 case of #100).
        (remuxURL(), [Audio(codec: "ac4", channels: 2, bitRate: nil)]),
        // More channels than the cap.
        (remuxURL(), [Audio(codec: "ac3", channels: 6, bitRate: nil)]),
        // Channels unknown while a cap is set.
        (remuxURL(), [Audio(codec: "aac", channels: nil, bitRate: nil)]),
        // Codec unknown.
        (remuxURL(), [Audio(codec: nil, channels: 2, bitRate: nil)]),
        // A known bitrate over the cap.
        (remuxURL(), [Audio(codec: "aac", channels: 2, bitRate: 320_000)]),
        // A second track the job may map that it cannot copy.
        (remuxURL(), [Audio(codec: "aac", channels: 2, bitRate: nil), Audio(codec: "ac4", channels: 2, bitRate: nil)]),
        // The server forbids the copy outright.
        (remuxURL("&allowAudioStreamCopy=false"), [Audio(codec: "aac", channels: 2, bitRate: nil)]),
        // A sample rate cap, against a rate the answer does not carry.
        (remuxURL("&AudioSampleRate=44100"), [Audio(codec: "aac", channels: 2, bitRate: nil)]),
        // The codec's own channel option overrides the general cap.
        (remuxURL("&aac-audiochannels=1"), [Audio(codec: "aac", channels: 2, bitRate: nil)]),
        // No audio codec list at all.
        ("/videos/ch1/stream.ts?TranscodeReasons=AudioCodecNotSupported&PlaySessionId=ps1", [Audio(codec: "aac", channels: 2, bitRate: nil)]),
        // No audio stream reported.
        (remuxURL(), []),
    ] as [(String, [Audio])])
    func uncertainStaysAReencode(_ url: String, _ audio: [Audio]) throws {
        let facts = try #require(try Self.source(transcodingURL: url, audio: audio).liveRoute)
        #expect(facts.isRealReencode)
    }

    @Test("a video reason stays a re-encode whatever the audio does")
    func videoReasonStillCounts() {
        #expect(JellyfinLiveRoute.isRealReencode(["VideoCodecNotSupported"], transcodeCopiesAudio: true))
        #expect(!JellyfinLiveRoute.isRealReencode(["AudioCodecNotSupported"], transcodeCopiesAudio: true))
        #expect(JellyfinLiveRoute.isRealReencode(["AudioCodecNotSupported"], transcodeCopiesAudio: false))
    }
}

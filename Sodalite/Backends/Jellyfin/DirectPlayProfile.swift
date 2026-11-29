import Foundation
import AetherEngine

/// Builds the Jellyfin device profile from what the engine can play. The server transcodes only
/// what the capabilities leave out.
@MainActor
enum DirectPlayProfile {

    /// The profile a PlaybackInfo request carries for `purpose`.
    static func deviceProfile(_ caps: PlaybackCapabilities, purpose: PlaybackPurpose) -> [String: Any] {
        #if DEBUG
        let display = AetherEngine.displayCapabilities
        print("[Profile] Display: HDR=\(display.supportsHDR) DV=\(display.supportsDolbyVision) HDR10=\(display.supportsHDR10) HLG=\(display.supportsHLG)")
        #endif
        switch purpose {
        case .stream, .music:
            return baseProfile(caps)
        case .download:
            return downloadProfile(caps)
        case .live:
            return liveProfile(caps)
        }
    }

    /// Sodalite#81: what a download asks for. The cap is the rung; a source above it comes back as a
    /// PROGRESSIVE mp4 transcode. Context stays Streaming on purpose: Jellyfin matches transcoding
    /// profiles by the request's context (PlaybackInfo's is Streaming), and only a Streaming mp4 is
    /// written with `frag_keyframe+empty_moov`, which a file served while ffmpeg still writes it
    /// needs. Audio is AAC alone so the one track a transcode keeps plays on every output.
    private static func downloadProfile(_ caps: PlaybackCapabilities) -> [String: Any] {
        var profile = baseProfile(caps)
        profile["TranscodingProfiles"] = [
            ["Type": "Video", "Container": "mp4", "Protocol": "http",
             "VideoCodec": "hevc,h264", "AudioCodec": "aac", "Context": "Streaming"],
        ] as [[String: Any]]
        return profile
    }

    /// Live TV profile. Protocol=http/Container=ts: progressive MPEG-TS (not
    /// HLS) consumed by AetherEngine's AVIOReader; engine demuxes + dispatches
    /// every live codec with no server re-encode. Full copy codec list + high
    /// MaxStreamingBitrate keep Jellyfin stream-copying instead of downscaling.
    private static func liveProfile(_ caps: PlaybackCapabilities) -> [String: Any] {
        var profile = baseProfile(caps)
        profile["MaxStreamingBitrate"] = PlaybackCapabilities.liveCopyCeilingBitrate
        profile["MaxStaticBitrate"] = PlaybackCapabilities.liveCopyCeilingBitrate
        // VideoCodec = every engine-decodable codec MPEG-TS can legally carry.
        // Do NOT add av1/vp9/vp8: ffmpeg's mpegts muxer rejects them and
        // Jellyfin then answers HTTP 400 on every transcode URL, breaking all
        // non-DirectPlay channels (device-verified: NBC 1 400'd the moment
        // av1,vp9,vp8 were added). Such channels need a SEPARATE
        // TranscodingProfile (e.g. matroska); a codec outside this list reports
        // VideoCodecNotSupported and takes the 12 Mbps re-encode in loadLiveStream.
        profile["TranscodingProfiles"] = [
            [
                "Type": "Video",
                "Container": "ts",
                "Protocol": "http",
                "VideoCodec": "h264,hevc,mpeg2video,vc1,mpeg4",
                "AudioCodec": "aac,ac3,eac3,mp3,mp2",
                "Context": "Streaming",
            ],
        ] as [[String: Any]]
        return profile
    }

    // MARK: - Base profile

    private static func baseProfile(_ caps: PlaybackCapabilities) -> [String: Any] {
        [
            "MaxStreamingBitrate": caps.maxStreamingBitrate,
            "MaxStaticBitrate": caps.maxStaticBitrate,
            "MusicStreamingTranscodingBitrate": caps.musicTranscodeBitrate,

            "DirectPlayProfiles": [
                [
                    "Container": caps.videoContainers.joined(separator: ","),
                    "Type": "Video",
                    "VideoCodec": caps.videoCodecs.joined(separator: ","),
                    "AudioCodec": caps.audioCodecs.joined(separator: ","),
                ],
                [
                    "Container": caps.audioContainers.joined(separator: ","),
                    "Type": "Audio",
                ],
            ] as [[String: Any]],

            // A transcode is Jellyfin HLS, played by AVPlayer through the engine's nativeRemoteHLS
            // route, so a seek fetches segments instead of restarting a progressive encode. fMP4, not
            // TS: AVFoundation plays HEVC over HLS only in fMP4. av1 and vp9 are left out because
            // AVPlayer, which plays this route, does not decode them over HLS on every device
            // (Sodalite#87). HEVC first: Jellyfin encodes the first listed codec the server may encode
            // and moves hevc to the end itself when HEVC encoding is off, so this buys the better picture
            // per bit at the low rungs where allowed and changes nothing elsewhere.
            "TranscodingProfiles": [
                [
                    "Type": "Video",
                    "Container": "mp4",
                    "Protocol": "hls",
                    "VideoCodec": "hevc,h264",
                    "AudioCodec": "aac,ac3,eac3",
                    "Context": "Streaming",
                ],
                [
                    "Type": "Audio",
                    "Container": "mp3",
                    "Protocol": "http",
                    "AudioCodec": "mp3",
                    "Context": "Streaming",
                ],
            ] as [[String: Any]],

            "ContainerProfiles": [] as [Any],
            "CodecProfiles": [] as [[String: Any]],
            "SubtitleProfiles": caps.subtitleFormats.map { ["Format": $0, "Method": "External"] } as [[String: Any]],
        ]
    }
}

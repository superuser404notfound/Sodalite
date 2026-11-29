import Foundation

/// What the player can decode and demux, in ffmpeg's names. A backend turns it into whatever its
/// server wants to hear (Jellyfin builds a DeviceProfile from it).
nonisolated struct PlaybackCapabilities: Sendable, Hashable {
    var videoContainers: [String]
    var videoCodecs: [String]
    var audioCodecs: [String]
    var audioContainers: [String]
    var subtitleFormats: [String]
    var maxStreamingBitrate: Int
    var maxStaticBitrate: Int
    var musicTranscodeBitrate: Int

    static let directPlayCeilingBitrate = 200_000_000

    /// Live stream-copy ceiling: kept at the VOD direct-play ceiling so any
    /// broadcast H.264/HEVC stays under it and Jellyfin copies the bitstream.
    /// Doubles as the encoder target for genuinely incompatible channels (e.g.
    /// MPEG-2 OTA), which would need a separate per-codec re-encode cap.
    static let liveCopyCeilingBitrate = 200_000_000

    /// Bounded encoder target (re-encode) for channels whose source codec is
    /// NOT in liveProfile's VideoCodec list (Jellyfin reports
    /// VideoCodecNotSupported). MaxStreamingBitrate doubles as the encoder
    /// target, so probing at the 200 Mbps ceiling makes the server answer
    /// HTTP 500 (device-verified on "Infomercial"). 12 Mbps = sane 1080p H.264.
    static let liveReencodeCapBitrate = 12_000_000
}

/// What a PlaybackInfo request is for. The purpose decides which transcode the server may pick.
nonisolated enum PlaybackPurpose: Sendable, Hashable {
    case stream, download, live, music
}

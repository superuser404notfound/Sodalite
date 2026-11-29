import Foundation

extension PlaybackCapabilities {

    /// What AetherEngine plays on Apple TV. The engine demuxes MKV/MP4/AVI/TS/VOB/3GP/M2TS/ASF
    /// via FFmpeg and dispatches to native AVPlayer HLS (HEVC, H.264, AV1+HW) or its software
    /// pipeline (AV1 no-HW, VP9, MPEG-4 Part 2, MPEG-2, VC-1). HDR/SDR is not part of this: that
    /// split lives at the engine's `displayCapabilities`, and HDR direct-plays on SDR panels.
    ///
    /// `maxStreamingBitrate` is the viewer's rung (Sodalite#87); nil keeps the direct-play ceiling.
    static func aetherEngine(maxStreamingBitrate: Int? = nil) -> PlaybackCapabilities {
        PlaybackCapabilities(
            videoContainers: ["mp4", "m4v", "mov", "mkv", "matroska", "avi", "mpegts", "ts", "m2ts", "mts", "3gp", "3g2", "vob", "ogg", "ogv", "webm", "flv", "asf", "wmv", "rm", "rmvb"],

            // VideoCodec list mirrors what FFmpegBuild compiles a decoder for,
            // not the engine dispatch table: since AetherEngine 6.18.0 the
            // engine routes every non-native codec to libavcodec, so the
            // question is no longer "does the table name it" but "can the
            // bundled build decode it". Listing them stops Jellyfin transcoding
            // XVID/DivX, MPEG-2 remuxes, VC-1 BD rips and qtrle screen grabs.
            // The msmpeg4 / wmv family arrived with FFmpegBuild 2.4.3, its own
            // container and the WMA decoders with 3.1.0, so asf / wmv sit in the
            // Container list and every WMA flavour in AudioCodec below. They move
            // together or not at all: a container offered without its audio codecs
            // is a film that direct-plays silently (the engine's bridge finds no
            // decoder for the id and serves the session video-only), which is a
            // worse answer than letting the server transcode.
            // DirectPlayProfileWMVTests pins that.
            // FFmpegBuild 3.2.0 does the same for Flash: the flv container was
            // always listed and a modern .flv (H.264 + AAC) direct-played on it,
            // while the legacy tail went to the server for a transcode. flv1
            // (Sorenson Spark) and the VP6 family below, plus Nellymoser,
            // ADPCM-SWF, Speex and FLV's G.711 / big-endian PCM, close it.
            // Requested in the Discord.
            // FFmpegBuild 3.8.0 (FFmpegBuild#7) adds the 2000s tail on the same terms:
            // RealMedia (rm / rmvb, RealVideo 1-4 with every RealAudio), the 3GP of a
            // feature phone (h263 with AMR), Theora and DVD LPCM.
            // DirectPlayProfileLegacyFormatTests pins that.
            videoCodecs: ["h264", "hevc", "av1", "vp9", "vp8", "mpeg4", "mpeg2video", "vc1", "qtrle", "msmpeg4v1", "msmpeg4v2", "msmpeg4v3", "wmv1", "wmv2", "wmv3", "flv1", "flv", "vp6", "vp6f", "vp6a", "rv10", "rv20", "rv30", "rv40", "h263", "theora"],

            // DTS spelled every way Jellyfin reports it (dts/dca/dts-hd
            // vary by build) so it won't transcode DTS-HD MA over a
            // string mismatch. mp2 pairs with MPEG-2 (broadcast/VOB).
            // aac_latm is its own ffprobe codec name, not a spelling of
            // aac, and it is how DVB carries AAC on most European HD
            // channels; the decoder has always been in the build, so
            // leaving it out only ever made the server answer
            // AudioCodecNotSupported for audio we decode natively.
            // pcm_bluray is the same story for M2TS/Blu-ray LPCM.
            // The PCM line covers FLV's shapes too: big-endian S16,
            // unsigned 8-bit and G.711 A-law / mu-law. AudioCodecCompat
            // already routed those ids to the bridge, but no decoder was
            // compiled in before 3.2.0, so the bridge had nothing to open.
            audioCodecs: ["aac", "aac_latm", "ac3", "eac3", "mp3", "mp2", "flac", "opus", "vorbis", "alac", "truehd", "mlp", "dts", "dca", "dts-hd", "dtshd", "pcm_s16le", "pcm_s24le", "pcm_f32le", "pcm_s16be", "pcm_u8", "pcm_alaw", "pcm_mulaw", "pcm_bluray", "wmav1", "wmav2", "wmapro", "wmalossless", "wmavoice", "nellymoser", "adpcm_swf", "speex", "cook", "atrac3", "sipr", "ralf", "ra_144", "ra_288", "amr_nb", "amr_wb", "pcm_dvd"],

            audioContainers: ["mp3", "aac", "m4a", "m4b", "flac", "alac", "wav", "opus", "ogg"],

            // Every format is fetched as a sidecar from the server, so an "unsupported"
            // subtitle codec never forces a video transcode.
            subtitleFormats: ["vtt", "webvtt", "srt", "subrip", "ass", "ssa", "pgssub", "pgs", "dvdsub", "dvbsub"],

            maxStreamingBitrate: maxStreamingBitrate ?? directPlayCeilingBitrate,
            maxStaticBitrate: directPlayCeilingBitrate,
            musicTranscodeBitrate: 384_000
        )
    }
}

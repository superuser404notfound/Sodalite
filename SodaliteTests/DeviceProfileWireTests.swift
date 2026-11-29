import Testing
import Foundation
@testable import Sodalite

/// The wire bytes of the device profile and of the PlaybackInfo bodies, captured from the encoders
/// before the profile was built from `PlaybackCapabilities`. A change here is a request change.
@MainActor
struct DeviceProfileWireTests {
    private func wire(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    @Test func streamProfileUnchanged() throws {
        let profile = DirectPlayProfile.deviceProfile(.aetherEngine(), purpose: .stream)
        #expect(try wire(profile) == Self.stream)
    }

    @Test func streamProfileWithRungUnchanged() throws {
        let profile = DirectPlayProfile.deviceProfile(.aetherEngine(maxStreamingBitrate: 8_000_000), purpose: .stream)
        #expect(try wire(profile) == Self.rung)
    }

    @Test func downloadProfileUnchanged() throws {
        let profile = DirectPlayProfile.deviceProfile(.aetherEngine(maxStreamingBitrate: 4_000_000), purpose: .download)
        #expect(try wire(profile) == Self.download)
    }

    @Test func liveProfileUnchanged() throws {
        let profile = DirectPlayProfile.deviceProfile(.aetherEngine(), purpose: .live)
        #expect(try wire(profile) == Self.live)
    }

    @Test func vodBodyUnchanged() throws {
        let profile = DirectPlayProfile.deviceProfile(.aetherEngine(maxStreamingBitrate: 8_000_000), purpose: .stream)
        let body = JellyfinPlaybackService.vodPlaybackInfoBody(profile: profile, mediaSourceID: "src1", audioStreamIndex: 2)
        #expect(try wire(body) == Self.vodBody)
    }

    @Test func liveBodyUnchanged() throws {
        let profile = DirectPlayProfile.deviceProfile(.aetherEngine(), purpose: .live)
        let body = JellyfinPlaybackService.playbackInfoBody(profile: profile, maxStreamingBitrate: nil, enableDirectPlay: false)
        #expect(try wire(body) == Self.liveBody)
    }

    @Test func staticBitratesMovedWithTheirValues() {
        #expect(PlaybackCapabilities.directPlayCeilingBitrate == 200_000_000)
        #expect(PlaybackCapabilities.liveCopyCeilingBitrate == 200_000_000)
        #expect(PlaybackCapabilities.liveReencodeCapBitrate == 12_000_000)
    }

    private static let stream = #"{"CodecProfiles":[],"ContainerProfiles":[],"DirectPlayProfiles":[{"AudioCodec":"aac,aac_latm,ac3,eac3,mp3,mp2,flac,opus,vorbis,alac,truehd,mlp,dts,dca,dts-hd,dtshd,pcm_s16le,pcm_s24le,pcm_f32le,pcm_s16be,pcm_u8,pcm_alaw,pcm_mulaw,pcm_bluray,wmav1,wmav2,wmapro,wmalossless,wmavoice,nellymoser,adpcm_swf,speex,cook,atrac3,sipr,ralf,ra_144,ra_288,amr_nb,amr_wb,pcm_dvd","Container":"mp4,m4v,mov,mkv,matroska,avi,mpegts,ts,m2ts,mts,3gp,3g2,vob,ogg,ogv,webm,flv,asf,wmv,rm,rmvb","Type":"Video","VideoCodec":"h264,hevc,av1,vp9,vp8,mpeg4,mpeg2video,vc1,qtrle,msmpeg4v1,msmpeg4v2,msmpeg4v3,wmv1,wmv2,wmv3,flv1,flv,vp6,vp6f,vp6a,rv10,rv20,rv30,rv40,h263,theora"},{"Container":"mp3,aac,m4a,m4b,flac,alac,wav,opus,ogg","Type":"Audio"}],"MaxStaticBitrate":200000000,"MaxStreamingBitrate":200000000,"MusicStreamingTranscodingBitrate":384000,"SubtitleProfiles":[{"Format":"vtt","Method":"External"},{"Format":"webvtt","Method":"External"},{"Format":"srt","Method":"External"},{"Format":"subrip","Method":"External"},{"Format":"ass","Method":"External"},{"Format":"ssa","Method":"External"},{"Format":"pgssub","Method":"External"},{"Format":"pgs","Method":"External"},{"Format":"dvdsub","Method":"External"},{"Format":"dvbsub","Method":"External"}],"TranscodingProfiles":[{"AudioCodec":"aac,ac3,eac3","Container":"mp4","Context":"Streaming","Protocol":"hls","Type":"Video","VideoCodec":"hevc,h264"},{"AudioCodec":"mp3","Container":"mp3","Context":"Streaming","Protocol":"http","Type":"Audio"}]}"#
    private static let rung = #"{"CodecProfiles":[],"ContainerProfiles":[],"DirectPlayProfiles":[{"AudioCodec":"aac,aac_latm,ac3,eac3,mp3,mp2,flac,opus,vorbis,alac,truehd,mlp,dts,dca,dts-hd,dtshd,pcm_s16le,pcm_s24le,pcm_f32le,pcm_s16be,pcm_u8,pcm_alaw,pcm_mulaw,pcm_bluray,wmav1,wmav2,wmapro,wmalossless,wmavoice,nellymoser,adpcm_swf,speex,cook,atrac3,sipr,ralf,ra_144,ra_288,amr_nb,amr_wb,pcm_dvd","Container":"mp4,m4v,mov,mkv,matroska,avi,mpegts,ts,m2ts,mts,3gp,3g2,vob,ogg,ogv,webm,flv,asf,wmv,rm,rmvb","Type":"Video","VideoCodec":"h264,hevc,av1,vp9,vp8,mpeg4,mpeg2video,vc1,qtrle,msmpeg4v1,msmpeg4v2,msmpeg4v3,wmv1,wmv2,wmv3,flv1,flv,vp6,vp6f,vp6a,rv10,rv20,rv30,rv40,h263,theora"},{"Container":"mp3,aac,m4a,m4b,flac,alac,wav,opus,ogg","Type":"Audio"}],"MaxStaticBitrate":200000000,"MaxStreamingBitrate":8000000,"MusicStreamingTranscodingBitrate":384000,"SubtitleProfiles":[{"Format":"vtt","Method":"External"},{"Format":"webvtt","Method":"External"},{"Format":"srt","Method":"External"},{"Format":"subrip","Method":"External"},{"Format":"ass","Method":"External"},{"Format":"ssa","Method":"External"},{"Format":"pgssub","Method":"External"},{"Format":"pgs","Method":"External"},{"Format":"dvdsub","Method":"External"},{"Format":"dvbsub","Method":"External"}],"TranscodingProfiles":[{"AudioCodec":"aac,ac3,eac3","Container":"mp4","Context":"Streaming","Protocol":"hls","Type":"Video","VideoCodec":"hevc,h264"},{"AudioCodec":"mp3","Container":"mp3","Context":"Streaming","Protocol":"http","Type":"Audio"}]}"#
    private static let download = #"{"CodecProfiles":[],"ContainerProfiles":[],"DirectPlayProfiles":[{"AudioCodec":"aac,aac_latm,ac3,eac3,mp3,mp2,flac,opus,vorbis,alac,truehd,mlp,dts,dca,dts-hd,dtshd,pcm_s16le,pcm_s24le,pcm_f32le,pcm_s16be,pcm_u8,pcm_alaw,pcm_mulaw,pcm_bluray,wmav1,wmav2,wmapro,wmalossless,wmavoice,nellymoser,adpcm_swf,speex,cook,atrac3,sipr,ralf,ra_144,ra_288,amr_nb,amr_wb,pcm_dvd","Container":"mp4,m4v,mov,mkv,matroska,avi,mpegts,ts,m2ts,mts,3gp,3g2,vob,ogg,ogv,webm,flv,asf,wmv,rm,rmvb","Type":"Video","VideoCodec":"h264,hevc,av1,vp9,vp8,mpeg4,mpeg2video,vc1,qtrle,msmpeg4v1,msmpeg4v2,msmpeg4v3,wmv1,wmv2,wmv3,flv1,flv,vp6,vp6f,vp6a,rv10,rv20,rv30,rv40,h263,theora"},{"Container":"mp3,aac,m4a,m4b,flac,alac,wav,opus,ogg","Type":"Audio"}],"MaxStaticBitrate":200000000,"MaxStreamingBitrate":4000000,"MusicStreamingTranscodingBitrate":384000,"SubtitleProfiles":[{"Format":"vtt","Method":"External"},{"Format":"webvtt","Method":"External"},{"Format":"srt","Method":"External"},{"Format":"subrip","Method":"External"},{"Format":"ass","Method":"External"},{"Format":"ssa","Method":"External"},{"Format":"pgssub","Method":"External"},{"Format":"pgs","Method":"External"},{"Format":"dvdsub","Method":"External"},{"Format":"dvbsub","Method":"External"}],"TranscodingProfiles":[{"AudioCodec":"aac","Container":"mp4","Context":"Streaming","Protocol":"http","Type":"Video","VideoCodec":"hevc,h264"}]}"#
    private static let live = #"{"CodecProfiles":[],"ContainerProfiles":[],"DirectPlayProfiles":[{"AudioCodec":"aac,aac_latm,ac3,eac3,mp3,mp2,flac,opus,vorbis,alac,truehd,mlp,dts,dca,dts-hd,dtshd,pcm_s16le,pcm_s24le,pcm_f32le,pcm_s16be,pcm_u8,pcm_alaw,pcm_mulaw,pcm_bluray,wmav1,wmav2,wmapro,wmalossless,wmavoice,nellymoser,adpcm_swf,speex,cook,atrac3,sipr,ralf,ra_144,ra_288,amr_nb,amr_wb,pcm_dvd","Container":"mp4,m4v,mov,mkv,matroska,avi,mpegts,ts,m2ts,mts,3gp,3g2,vob,ogg,ogv,webm,flv,asf,wmv,rm,rmvb","Type":"Video","VideoCodec":"h264,hevc,av1,vp9,vp8,mpeg4,mpeg2video,vc1,qtrle,msmpeg4v1,msmpeg4v2,msmpeg4v3,wmv1,wmv2,wmv3,flv1,flv,vp6,vp6f,vp6a,rv10,rv20,rv30,rv40,h263,theora"},{"Container":"mp3,aac,m4a,m4b,flac,alac,wav,opus,ogg","Type":"Audio"}],"MaxStaticBitrate":200000000,"MaxStreamingBitrate":200000000,"MusicStreamingTranscodingBitrate":384000,"SubtitleProfiles":[{"Format":"vtt","Method":"External"},{"Format":"webvtt","Method":"External"},{"Format":"srt","Method":"External"},{"Format":"subrip","Method":"External"},{"Format":"ass","Method":"External"},{"Format":"ssa","Method":"External"},{"Format":"pgssub","Method":"External"},{"Format":"pgs","Method":"External"},{"Format":"dvdsub","Method":"External"},{"Format":"dvbsub","Method":"External"}],"TranscodingProfiles":[{"AudioCodec":"aac,ac3,eac3,mp3,mp2","Container":"ts","Context":"Streaming","Protocol":"http","Type":"Video","VideoCodec":"h264,hevc,mpeg2video,vc1,mpeg4"}]}"#
    private static let vodBody = #"{"AudioStreamIndex":2,"DeviceProfile":{"CodecProfiles":[],"ContainerProfiles":[],"DirectPlayProfiles":[{"AudioCodec":"aac,aac_latm,ac3,eac3,mp3,mp2,flac,opus,vorbis,alac,truehd,mlp,dts,dca,dts-hd,dtshd,pcm_s16le,pcm_s24le,pcm_f32le,pcm_s16be,pcm_u8,pcm_alaw,pcm_mulaw,pcm_bluray,wmav1,wmav2,wmapro,wmalossless,wmavoice,nellymoser,adpcm_swf,speex,cook,atrac3,sipr,ralf,ra_144,ra_288,amr_nb,amr_wb,pcm_dvd","Container":"mp4,m4v,mov,mkv,matroska,avi,mpegts,ts,m2ts,mts,3gp,3g2,vob,ogg,ogv,webm,flv,asf,wmv,rm,rmvb","Type":"Video","VideoCodec":"h264,hevc,av1,vp9,vp8,mpeg4,mpeg2video,vc1,qtrle,msmpeg4v1,msmpeg4v2,msmpeg4v3,wmv1,wmv2,wmv3,flv1,flv,vp6,vp6f,vp6a,rv10,rv20,rv30,rv40,h263,theora"},{"Container":"mp3,aac,m4a,m4b,flac,alac,wav,opus,ogg","Type":"Audio"}],"MaxStaticBitrate":200000000,"MaxStreamingBitrate":8000000,"MusicStreamingTranscodingBitrate":384000,"SubtitleProfiles":[{"Format":"vtt","Method":"External"},{"Format":"webvtt","Method":"External"},{"Format":"srt","Method":"External"},{"Format":"subrip","Method":"External"},{"Format":"ass","Method":"External"},{"Format":"ssa","Method":"External"},{"Format":"pgssub","Method":"External"},{"Format":"pgs","Method":"External"},{"Format":"dvdsub","Method":"External"},{"Format":"dvbsub","Method":"External"}],"TranscodingProfiles":[{"AudioCodec":"aac,ac3,eac3","Container":"mp4","Context":"Streaming","Protocol":"hls","Type":"Video","VideoCodec":"hevc,h264"},{"AudioCodec":"mp3","Container":"mp3","Context":"Streaming","Protocol":"http","Type":"Audio"}]},"MaxStreamingBitrate":8000000,"MediaSourceId":"src1","SubtitleStreamIndex":-1}"#
    private static let liveBody = #"{"DeviceProfile":{"CodecProfiles":[],"ContainerProfiles":[],"DirectPlayProfiles":[{"AudioCodec":"aac,aac_latm,ac3,eac3,mp3,mp2,flac,opus,vorbis,alac,truehd,mlp,dts,dca,dts-hd,dtshd,pcm_s16le,pcm_s24le,pcm_f32le,pcm_s16be,pcm_u8,pcm_alaw,pcm_mulaw,pcm_bluray,wmav1,wmav2,wmapro,wmalossless,wmavoice,nellymoser,adpcm_swf,speex,cook,atrac3,sipr,ralf,ra_144,ra_288,amr_nb,amr_wb,pcm_dvd","Container":"mp4,m4v,mov,mkv,matroska,avi,mpegts,ts,m2ts,mts,3gp,3g2,vob,ogg,ogv,webm,flv,asf,wmv,rm,rmvb","Type":"Video","VideoCodec":"h264,hevc,av1,vp9,vp8,mpeg4,mpeg2video,vc1,qtrle,msmpeg4v1,msmpeg4v2,msmpeg4v3,wmv1,wmv2,wmv3,flv1,flv,vp6,vp6f,vp6a,rv10,rv20,rv30,rv40,h263,theora"},{"Container":"mp3,aac,m4a,m4b,flac,alac,wav,opus,ogg","Type":"Audio"}],"MaxStaticBitrate":200000000,"MaxStreamingBitrate":200000000,"MusicStreamingTranscodingBitrate":384000,"SubtitleProfiles":[{"Format":"vtt","Method":"External"},{"Format":"webvtt","Method":"External"},{"Format":"srt","Method":"External"},{"Format":"subrip","Method":"External"},{"Format":"ass","Method":"External"},{"Format":"ssa","Method":"External"},{"Format":"pgssub","Method":"External"},{"Format":"pgs","Method":"External"},{"Format":"dvdsub","Method":"External"},{"Format":"dvbsub","Method":"External"}],"TranscodingProfiles":[{"AudioCodec":"aac,ac3,eac3,mp3,mp2","Container":"ts","Context":"Streaming","Protocol":"http","Type":"Video","VideoCodec":"h264,hevc,mpeg2video,vc1,mpeg4"}]},"EnableDirectPlay":false}"#
}

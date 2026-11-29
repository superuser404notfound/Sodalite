import Foundation
import Testing
@testable import Sodalite

/// Sodalite#87: a Jellyfin transcode drops the stream metadata (`-map_metadata -1`) and its master has no
/// audio group, so the engine cannot name the language being heard there. Everything that reads it (the
/// skip-back window, the forced fallback, the subtitle auto-pick) then found nothing. The transcode URL
/// names the Jellyfin audio stream it carries, and the source knows that stream's language.
struct TranscodeAudioLanguageTests {
    private func streams() throws -> [MediaTrack] {
        try JSONDecoder().decode([JellyfinMediaStreamDTO].self, from: Data(#"""
        [{"Index":0,"Type":"Video","Codec":"hevc"},
         {"Index":1,"Type":"Audio","Codec":"eac3","Language":"ger"},
         {"Index":2,"Type":"Audio","Codec":"eac3","Language":"eng"},
         {"Index":3,"Type":"Subtitle","Codec":"subrip","Language":"ger"}]
        """#.utf8)).map { $0.toMediaTrack() }
    }

    /// What the offer carries for the URL, read by the backend.
    private func requested(_ transcodingURL: String?) -> Int? {
        JellyfinPlaybackRoute.transcodeAudioStreamIndex(transcodingURL: transcodingURL)
    }

    @Test func theTranscodeURLNamesTheStreamBeingHeard() throws {
        let url = "/videos/x/master.m3u8?MediaSourceId=a&AudioStreamIndex=2&VideoBitrate=3744000"
        #expect(PlayerViewModel.transcodeAudioLanguage(requestedAudioTrack: requested(url), streams: try streams()) == "eng")
    }

    /// Without an index Jellyfin encodes its default stream, the default-flagged one or the first
    /// (Sodalite#253); the menu marks that one as playing, so the language must agree.
    @Test func aURLWithoutAnAudioIndexNamesTheServersDefault() throws {
        #expect(PlayerViewModel.transcodeAudioLanguage(requestedAudioTrack: requested("/videos/x/master.m3u8?VideoBitrate=1"), streams: try streams()) == "ger")
        #expect(PlayerViewModel.transcodeAudioLanguage(requestedAudioTrack: requested(nil), streams: try streams()) == "ger")
        #expect(PlayerViewModel.transcodeAudioLanguage(requestedAudioTrack: requested(nil), streams: []) == nil)
    }

    /// An index that names a subtitle or nothing is not an audio language.
    @Test func anIndexThatIsNoAudioStreamNamesNothing() throws {
        #expect(PlayerViewModel.transcodeAudioLanguage(requestedAudioTrack: requested("/m.m3u8?AudioStreamIndex=3"), streams: try streams()) == nil)
        #expect(PlayerViewModel.transcodeAudioLanguage(requestedAudioTrack: requested("/m.m3u8?audiostreamindex=9"), streams: try streams()) == nil)
    }
}

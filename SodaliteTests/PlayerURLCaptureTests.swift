import Foundation
import Testing
@testable import Sodalite

/// The player's subtitle, trickplay tile and chapter image URLs, now asked of the backend. Every
/// literal was captured from the player's old builders (`buildSubtitleURL`, `buildTrickplayTileURL`,
/// `buildChapterImageURL` on the playback service) at 784425e9, before they moved.
@MainActor
struct PlayerURLCaptureTests {
    private static let bases = ["https://jf.example/jellyfin", "https://jf.example/jellyfin/", "http://10.0.0.5:8096"]

    private func client(_ base: String, token: String? = "tok") -> JellyfinClient {
        let client = JellyfinClient()
        client.baseURL = URL(string: base)
        client.accessToken = token
        return client
    }

    private func track(_ index: Int, codec: String?) -> MediaTrack {
        MediaTrack(index: index, kind: .subtitle, codec: codec, language: "eng",
                   displayTitle: nil, title: nil, isDefault: nil, isForced: nil,
                   isExternal: true, height: nil, width: nil, channels: nil,
                   dynamicRange: nil, averageFrameRate: nil,
                   realFrameRate: nil, profile: nil, bitRate: nil, dvProfile: nil)
    }

    private static let chapter = ArtworkRef.chapter(itemID: "ep-0101", index: 2, tag: "chtag2")

    @Test func subtitleURLUnchanged() {
        let formats = ["subrip": "srt", "SubRip": "srt", "webvtt": "vtt", "ass": "ass", "srt": "srt"]
        for base in Self.bases {
            let service = JellyfinPlaybackService(client: client(base))
            let root = base.hasSuffix("/") ? String(base.dropLast()) : base
            for (format, ext) in formats {
                let url = service.subtitleURL(itemID: "ep-0101", versionID: "src-1",
                                              track: track(3, codec: format), format: format)
                #expect(url?.absoluteString == "\(root)/Videos/ep-0101/src-1/Subtitles/3/0/Stream.\(ext)?api_key=tok&ApiKey=tok",
                        "\(base) \(format)")
            }
        }
        #expect(JellyfinPlaybackService(client: client(Self.bases[0], token: nil))
            .subtitleURL(itemID: "e", versionID: "s", track: track(3, codec: "srt"), format: "srt") == nil)
    }

    @Test func trickplayTileURLUnchanged() {
        let captured = [
            "https://jf.example/jellyfin": "https://jf.example/jellyfin/Videos/ep-0101/Trickplay/320/4.jpg?api_key=tok&ApiKey=tok",
            "https://jf.example/jellyfin/": "https://jf.example/jellyfin/Videos/ep-0101/Trickplay/320/4.jpg?api_key=tok&ApiKey=tok",
            "http://10.0.0.5:8096": "http://10.0.0.5:8096/Videos/ep-0101/Trickplay/320/4.jpg?api_key=tok&ApiKey=tok",
        ]
        for (base, expected) in captured {
            let url = JellyfinPlaybackService(client: client(base))
                .trickplayTileURL(itemID: "ep-0101", width: 320, tileIndex: 4)
            #expect(url?.absoluteString == expected)
        }
        #expect(JellyfinPlaybackService(client: client(Self.bases[0], token: nil))
            .trickplayTileURL(itemID: "e", width: 320, tileIndex: 4) == nil)
    }

    @Test func chapterImageThroughTheBackendUnchanged() {
        let captured = [
            "https://jf.example/jellyfin": "https://jf.example/jellyfin/Items/ep-0101/Images/Chapter/2?tag=chtag2&maxWidth=320&quality=90&api_key=tok&ApiKey=tok",
            "https://jf.example/jellyfin/": "https://jf.example/jellyfin/Items/ep-0101/Images/Chapter/2?tag=chtag2&maxWidth=320&quality=90&api_key=tok&ApiKey=tok",
            "http://10.0.0.5:8096": "http://10.0.0.5:8096/Items/ep-0101/Images/Chapter/2?tag=chtag2&maxWidth=320&quality=90&api_key=tok&ApiKey=tok",
        ]
        for (base, expected) in captured {
            let url = JellyfinBackend(client: client(base)).artworkURL(Self.chapter, maxWidth: 320, maxHeight: nil)
            #expect(url?.absoluteString == expected)
        }
    }

    /// The old builder answered nil without a token, and it never built one without a width.
    @Test func aChapterImageNeedsATokenAndAWidth() {
        #expect(JellyfinBackend(client: client(Self.bases[0], token: nil))
            .artworkURL(Self.chapter, maxWidth: 320, maxHeight: nil) == nil)
        #expect(JellyfinBackend(client: client(Self.bases[0]))
            .artworkURL(Self.chapter, maxWidth: nil, maxHeight: nil) == nil)
    }

    /// A LAN address that has not proved which server it is gets none of the three (audit NET-201).
    @Test func anUnprovedAddressGetsNoPlayerURL() {
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        let lan = client("http://10.0.0.5:8096")
        lan.routeGate = gate
        let service = JellyfinPlaybackService(client: lan)
        #expect(service.subtitleURL(itemID: "e", versionID: "s", track: track(3, codec: "srt"), format: "srt") == nil)
        #expect(service.trickplayTileURL(itemID: "e", width: 320, tileIndex: 4) == nil)
        #expect(JellyfinBackend(client: lan).artworkURL(Self.chapter, maxWidth: 320, maxHeight: nil) == nil)
    }
}

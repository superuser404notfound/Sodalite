import CoreGraphics
import Foundation
import Testing
@testable import Sodalite

/// Jellyfin's stream, source, chapter and trickplay JSON into the Domain types every reader takes.
@Suite("Jellyfin media mapping")
struct JellyfinMediaMappingTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    @Test func streamMapsEveryField() throws {
        let streams = try decode([JellyfinMediaStreamDTO].self, #"""
        [{"Index":0,"Type":"Video","Codec":"hevc","Width":3840,"Height":2160,"VideoRange":"HDR","VideoRangeType":"DOVIWithHDR10","DvProfile":8,"AverageFrameRate":23.976,"RealFrameRate":24.0,"Profile":"Main 10","BitRate":18000000,"IsInterlaced":false,"IsDefault":true,"DisplayTitle":"4K HEVC Dolby Vision","Title":"Feature"},
         {"Index":1,"Type":"Audio","Codec":"truehd","Language":"eng","Channels":8,"IsDefault":true,"DisplayTitle":"English - TrueHD - 7.1","BitRate":4000000},
         {"Index":4,"Type":"Subtitle","Codec":"srt","Language":"spa","IsForced":true,"IsExternal":true,"IsHearingImpaired":false,"DisplayTitle":"Spanish - Forced"}]
        """#).map { $0.toMediaTrack() }

        #expect(streams[0] == MediaTrack(
            index: 0, kind: .video, codec: "hevc", displayTitle: "4K HEVC Dolby Vision", title: "Feature",
            isDefault: true, height: 2160, width: 3840, dynamicRange: .dolbyVision, averageFrameRate: 23.976,
            realFrameRate: 24.0, profile: "Main 10", bitRate: 18_000_000, dvProfile: 8, isInterlaced: false))
        #expect(streams[1] == MediaTrack(
            index: 1, kind: .audio, codec: "truehd", language: "eng", displayTitle: "English - TrueHD - 7.1",
            isDefault: true, channels: 8, bitRate: 4_000_000))
        #expect(streams[2] == MediaTrack(
            index: 4, kind: .subtitle, codec: "srt", language: "spa", displayTitle: "Spanish - Forced",
            isForced: true, isExternal: true, isHearingImpaired: false))
        #expect(streams.map(\.id) == [0, 1, 4])
    }

    /// Every range type the badges and the tech line tell apart, and the label the rest keep.
    @Test func rangeTypesMapToTheRangesReadersTellApart() {
        let cases: [(String?, String?, DynamicRange?)] = [
            ("DOVIWithHDR10Plus", "HDR", .dolbyVisionHDR10Plus), ("DOVIWithELHDR10Plus", nil, .dolbyVisionHDR10Plus),
            ("HDR10Plus", "HDR", .hdr10Plus), ("hdr10", nil, .hdr10), ("HLG", nil, .hlg),
            ("DOVI", nil, .dolbyVision), ("DOVIWithHDR10", nil, .dolbyVision), ("DOVIWithHLG", nil, .dolbyVision),
            ("DOVIWithSDR", nil, .dolbyVision), ("DOVIWithEL", nil, .dolbyVision), ("SDR", "HDR", .sdr),
            ("Unknown", "HDR", .other("HDR")), (nil, "SDR", .other("SDR")), ("Unknown", nil, nil), (nil, nil, nil),
        ]
        for (type, range, expected) in cases {
            #expect(DynamicRange(jellyfinRangeType: type, range: range) == expected, "\(String(describing: type))")
        }
    }

    /// A download snapshot stores both, so their JSON is a format on disk.
    @Test func dynamicRangeAndTrackKindKeepTheirStoredShape() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        func stored<T: Encodable>(_ value: T) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
        #expect(try stored(DynamicRange.other("HDR")) == #"{"other":{"_0":"HDR"}}"#)
        #expect(try stored(DynamicRange.dolbyVision) == #"{"dolbyVision":{}}"#)
        #expect(try stored(DynamicRange.hdr10Plus) == #"{"hdr10Plus":{}}"#)
        #expect([TrackKind.video, .audio, .subtitle, .embeddedImage, .unknown].map(\.rawValue)
            == ["video", "audio", "subtitle", "embeddedImage", "unknown"])
        #expect(try stored([TrackKind.embeddedImage]) == #"["embeddedImage"]"#)
    }

    /// The Emby stream `EmbyDialectTests` decodes. Its extended types land on the same range as
    /// Jellyfin's `VideoRangeType` would.
    @Test func embyExtendedVideoTypeMapsToTheSameRange() throws {
        let emby = try decode(JellyfinMediaStreamDTO.self,
            #"{"Index":0,"Type":"Video","Codec":"hevc","VideoRange":"HDR","ExtendedVideoType":"DolbyVision","ExtendedVideoSubType":"DoviProfile81"}"#)
            .toMediaTrack()
        let jellyfin = try decode(JellyfinMediaStreamDTO.self,
            #"{"Index":0,"Type":"Video","Codec":"hevc","VideoRange":"HDR","VideoRangeType":"DOVIWithHDR10","DvProfile":8}"#)
            .toMediaTrack()
        #expect(emby == jellyfin)
        #expect(emby.dynamicRange == .dolbyVision)
        #expect(emby.dvProfile == 8)
    }

    @Test func unknownStreamTypeReadsUnknown() throws {
        let track = try decode(JellyfinMediaStreamDTO.self, #"{"Index":7,"Type":"Data","Codec":"bin_data"}"#).toMediaTrack()
        #expect(track.kind == .unknown)
        #expect(try JSONDecoder().decode(TrackKind.self, from: Data(#""lyrics""#.utf8)) == .unknown)
    }

    @Test func sourceMapsToVersionWithTracks() throws {
        let source = try decode(JellyfinMediaSourceDTO.self, #"""
        {"Id":"ms-1","Name":"4K","Path":"/media/m.mkv","Container":"mkv","Size":7800000000,"Bitrate":21000000,"SupportsDirectPlay":true,"Type":"Default","VideoType":"BluRay","MediaStreams":[{"Index":0,"Type":"Video","Codec":"hevc"},{"Index":1,"Type":"Audio","Codec":"ac3","Language":"ger"}]}
        """#)
        let version = source.toMediaVersion()
        #expect(version == MediaVersion(
            id: "ms-1", name: "4K", path: "/media/m.mkv", container: "mkv", size: 7_800_000_000, bitrate: 21_000_000,
            tracks: [MediaTrack(index: 0, kind: .video, codec: "hevc"),
                     MediaTrack(index: 1, kind: .audio, codec: "ac3", language: "ger")],
            isPlaceholder: false, isDiscFolder: true))

        let placeholder = try decode(JellyfinMediaSourceDTO.self, #"{"Id":"p","Type":"Placeholder"}"#).toMediaVersion()
        #expect(placeholder.isPlaceholder)
        #expect(placeholder.tracks == nil)
        #expect(try decode(JellyfinMediaSourceDTO.self, #"{"Id":"e","MediaStreams":[]}"#).toMediaVersion().tracks == [])

        let playback = try decode(PlaybackMediaSource.self, #"""
        {"Id":"ms-1","Name":"4K","Path":"/media/m.mkv","Container":"mkv","Size":7800000000,"Bitrate":21000000,"TranscodingUrl":"/x","VideoType":"BluRay","MediaStreams":[{"Index":0,"Type":"Video","Codec":"hevc"},{"Index":1,"Type":"Audio","Codec":"ac3","Language":"ger"}]}
        """#)
        #expect(playback.version == version)
        #expect(playback.tracks == version.tracks)
    }

    @Test func chapterTicksBecomeDurations() throws {
        let chapters = try decode([JellyfinChapterDTO].self, #"""
        [{"StartPositionTicks":3000000000,"Name":"Two","ImageTag":"t2"},{"StartPositionTicks":12345678,"Name":"Odd"},
         {"StartPositionTicks":900,"MarkerType":"IntroStart","ChapterIndex":4,"ImageTag":"m"}]
        """#).toChapters(itemID: "it")
        #expect(chapters[0] == Chapter(index: nil, start: .seconds(300), name: "Two",
                                       image: .chapter(itemID: "it", index: 0, tag: "t2"), isMarker: false))
        #expect(chapters[1].start.inSeconds == Double(12_345_678) / 10_000_000)
        #expect(chapters[1].image == nil)
        #expect(chapters[2] == Chapter(index: 4, start: Duration(jellyfinTicks: 900), name: nil,
                                       image: .chapter(itemID: "it", index: 4, tag: "m"), isMarker: true))
    }

    /// Captured from `buildChapterImageURL` at 826deff8 for these three addresses.
    @Test func chapterImageURLUnchanged() throws {
        let ref = ArtworkRef.chapter(itemID: "ep-0101", index: 2, tag: "chtag2")
        let captured = [
            "https://jf.example/jellyfin": "https://jf.example/jellyfin/Items/ep-0101/Images/Chapter/2?tag=chtag2&maxWidth=320&quality=90&api_key=tok&ApiKey=tok",
            "https://jf.example/jellyfin/": "https://jf.example/jellyfin/Items/ep-0101/Images/Chapter/2?tag=chtag2&maxWidth=320&quality=90&api_key=tok&ApiKey=tok",
            "http://10.0.0.5:8096": "http://10.0.0.5:8096/Items/ep-0101/Images/Chapter/2?tag=chtag2&maxWidth=320&quality=90&api_key=tok&ApiKey=tok",
        ]
        for (base, expected) in captured {
            let url = JellyfinArtworkResolver.url(for: ref, base: try #require(URL(string: base)), token: "tok",
                                                  maxWidth: 320, maxHeight: nil)
            #expect(url?.absoluteString == expected)
        }
        #expect(ref.tag == "chtag2")
        #expect(JellyfinArtworkResolver.playerURL(for: ref, base: "https://jf.example", maxWidth: 320, quality: 90) == nil)
    }

    @Test func trickplayIntervalBecomesDuration() throws {
        let manifest = try decode([String: [String: JellyfinTrickplayDTO]].self, #"""
        {"ms-1":{"480":{"Width":480,"Height":270,"TileWidth":10,"TileHeight":10,"ThumbnailCount":348,"Interval":10000,"Bandwidth":301000},
                 "320":{"Width":320,"Height":180,"TileWidth":10,"TileHeight":10,"ThumbnailCount":348,"Interval":1500},
                 "x":{"Width":1,"Height":1,"TileWidth":1,"TileHeight":1,"ThumbnailCount":1,"Interval":1}}}
        """#)
        let renditions = try #require(jellyfinTrickplayRenditions(manifest)?["ms-1"])
        #expect(renditions == [
            TrickplayRendition(width: 320, height: 180, tileWidth: 10, tileHeight: 10, thumbnailCount: 348,
                               interval: .milliseconds(1500), bandwidth: nil),
            TrickplayRendition(width: 480, height: 270, tileWidth: 10, tileHeight: 10, thumbnailCount: 348,
                               interval: .seconds(10), bandwidth: 301_000),
        ])
        #expect(jellyfinTrickplayRenditions(nil) == nil)
    }

    /// The pick, the tile and the crop follow the same arithmetic as the Jellyfin-keyed tile set.
    /// A tie between two widths used to go to whichever the dictionary listed first; the sorted
    /// renditions now give it to the smaller one every time.
    @Test func tileSetPicksTheSameRendition() throws {
        let manifest = try decode([String: [String: JellyfinTrickplayDTO]].self, #"""
        {"ms-1":{"480":{"Width":480,"Height":270,"TileWidth":10,"TileHeight":10,"ThumbnailCount":348,"Interval":10000},
                 "160":{"Width":160,"Height":90,"TileWidth":10,"TileHeight":10,"ThumbnailCount":348,"Interval":10000},
                 "320":{"Width":320,"Height":180,"TileWidth":10,"TileHeight":10,"ThumbnailCount":348,"Interval":10000}},
         "ms-2":{"240":{"Width":240,"Height":135,"TileWidth":5,"TileHeight":4,"ThumbnailCount":50,"Interval":2500}}}
        """#)
        let trickplay = jellyfinTrickplayRenditions(manifest)

        let wide = try #require(TrickplayTileSet(trickplay: trickplay, mediaSourceID: "ms-1", targetWidth: 400))
        #expect(wide.width == 320)
        let set = try #require(TrickplayTileSet(trickplay: trickplay, mediaSourceID: "ms-1", targetWidth: 300))
        #expect(set.width == 320)
        #expect(set.tileCount == 4)
        let tile = try #require(set.tile(forSeconds: 1234.5))
        #expect(tile.tileIndex == 1)
        #expect(tile.crop == CGRect(x: 960, y: 360, width: 320, height: 180))
        #expect(set.tile(forSeconds: 99_999)?.tileIndex == 3)
        #expect(set.tileOrder(nearestTo: 1234.5) == [1, 2, 0, 3])

        let other = try #require(TrickplayTileSet(trickplay: trickplay, mediaSourceID: "ms-2", targetWidth: 320))
        #expect(other.width == 240)
        let small = try #require(other.tile(forSeconds: 61.2))
        #expect(small.tileIndex == 1)
        #expect(small.crop == CGRect(x: 960, y: 0, width: 240, height: 135))
        #expect(TrickplayTileSet(trickplay: trickplay, mediaSourceID: "none", targetWidth: 320) != nil)
        #expect(TrickplayTileSet(trickplay: [:], mediaSourceID: "ms-1", targetWidth: 320) == nil)
    }
}

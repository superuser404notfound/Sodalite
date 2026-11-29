import Testing
import Foundation
@testable import Sodalite

/// Small arithmetic/fallback units a refactor breaks silently: resume clamp (issue #24), tmdbID fallback chain, tick conversion.
@MainActor
struct JellyfinItemTests {
    private func decodeItem(_ json: String) throws -> MediaItem {
        try JSONDecoder().decodeJellyfinItem(from: Data(json.utf8))
    }

    @Test func setResumePositionComputesPercentageFromRuntime() throws {
        var item = try decodeItem(#"{"Id":"m","Name":"M","Type":"Movie","RunTimeTicks":1000}"#)
        item.setResumePosition(500)
        #expect(item.userState?.position.jellyfinTicks == 500)
        #expect(item.userState?.playedPercentage == 50)
    }

    @Test func setResumePositionClampsAtHundred() throws {
        var item = try decodeItem(#"{"Id":"m","Name":"M","Type":"Movie","RunTimeTicks":1000}"#)
        item.setResumePosition(5000)
        #expect(item.userState?.playedPercentage == 100)
    }

    @Test func setResumePositionWithZeroRuntimeDoesNotDivide() throws {
        var item = try decodeItem(#"{"Id":"m","Name":"M","Type":"Movie","RunTimeTicks":0}"#)
        item.setResumePosition(500)
        #expect(item.userState?.position.jellyfinTicks == 500)
        #expect(item.userState?.playedPercentage == nil)
    }

    @Test func setResumePositionWithNilRuntimeKeepsPercentageNil() {
        var item = MediaItem(seriesStub: "s", name: "S")
        item.setResumePosition(500)
        #expect(item.userState?.position.jellyfinTicks == 500)
        #expect(item.userState?.playedPercentage == nil)
    }

    /// Past Jellyfin's resume threshold the server stores "watched, no resume position". Patching the
    /// raw end position instead left the detail page offering to resume the episode that just finished,
    /// and that patch is re-applied on top of the server refresh, so it won the reconciliation
    /// (Sodalite#67).
    @Test func setResumePositionPastTheThresholdMarksPlayed() throws {
        var item = try decodeItem(#"{"Id":"e","Name":"E","Type":"Episode","RunTimeTicks":1000}"#)
        item.setResumePosition(1000)
        #expect(item.userState?.position.jellyfinTicks == 0)
        #expect(item.userState?.playedPercentage == 100)
        #expect(item.userState?.played == true)
    }

    @Test func setResumePositionJustUnderTheThresholdStaysResumable() throws {
        var item = try decodeItem(#"{"Id":"e","Name":"E","Type":"Episode","RunTimeTicks":1000}"#)
        item.setResumePosition(899)
        #expect(item.userState?.position.jellyfinTicks == 899)
        #expect(item.userState?.playedPercentage == 89.9)
        #expect(item.userState?.played == false)

        // Short of the threshold the stop leaves the watched flag as stored, also when it was set.
        var rewatch = try decodeItem(#"{"Id":"e","Name":"E","Type":"Episode","RunTimeTicks":1000,"UserData":{"Played":true}}"#)
        rewatch.setResumePosition(899)
        #expect(rewatch.userState?.played == true)
    }

    /// The threshold reads the percentage computed from THIS stop, never a stale server one: an item
    /// without a runtime would otherwise inherit a previous watch's 95% and drop a fresh position.
    @Test func setResumePositionWithoutRuntimeIgnoresAStalePercentage() throws {
        var item = try decodeItem(#"""
        {"Id":"e","Name":"E","Type":"Episode",
         "UserData":{"PlaybackPositionTicks":0,"PlayedPercentage":95,"Played":false}}
        """#)
        item.setResumePosition(500)
        #expect(item.userState?.position.jellyfinTicks == 500)
        #expect(item.userState?.played == false)
    }

    @Test func tmdbIDReadsCaseVariantKeys() throws {
        #expect(try decodeItem(#"{"Id":"a","Name":"A","Type":"Movie","ProviderIds":{"Tmdb":"603"}}"#).tmdbID == 603)
        #expect(try decodeItem(#"{"Id":"a","Name":"A","Type":"Movie","ProviderIds":{"tmdb":"55"}}"#).tmdbID == 55)
        #expect(try decodeItem(#"{"Id":"a","Name":"A","Type":"Movie","ProviderIds":{"TMDB":"7"}}"#).tmdbID == 7)
    }

    @Test func tmdbIDIsNilWhenMissingOrNonNumeric() throws {
        #expect(try decodeItem(#"{"Id":"a","Name":"A","Type":"Movie"}"#).tmdbID == nil)
        #expect(try decodeItem(#"{"Id":"a","Name":"A","Type":"Movie","ProviderIds":{"Tmdb":"abc"}}"#).tmdbID == nil)
    }

    @Test func unknownItemTypeDecodesToUnknown() throws {
        #expect(try decodeItem(#"{"Id":"a","Name":"A","Type":"Hologram"}"#).kind == .unknown)
    }

    @Test func chapterStartSecondsConvertsTicks() {
        #expect([JellyfinChapterDTO(startPositionTicks: 10_000_000, name: nil, imageTag: nil)]
            .toChapters(itemID: "x").first?.start.inSeconds == 1.0)
    }

    // MARK: - Multi-version source resolution (issue #37)

    /// Two versions: primary (item-level + first source) is AV1, second is HEVC/x265.
    private static let multiVersionJSON = #"""
    {"Id":"m","Name":"TRON","Type":"Movie",
     "MediaStreams":[{"Index":0,"Type":"Video","Codec":"av1"}],
     "MediaSources":[
       {"Id":"srcAV1","Name":"AV1","Container":"mp4","MediaStreams":[{"Index":0,"Type":"Video","Codec":"av1"}]},
       {"Id":"srcX265","Name":"x265","Container":"mkv","MediaStreams":[{"Index":0,"Type":"Video","Codec":"hevc"}]}
     ]}
    """#

    @Test func effectiveSourceResolvesPickedVersionNotFirst() throws {
        let item = try decodeItem(Self.multiVersionJSON)
        let source = try #require(item.version(id: "srcX265"))
        #expect(source.id == "srcX265")
        #expect(source.primaryVideoStream?.codec == "hevc")
    }

    @Test func effectiveSourceFallsBackToFirstForNilEmptyOrUnmatchedID() throws {
        let item = try decodeItem(Self.multiVersionJSON)
        for id in [nil, "", "does-not-exist"] as [String?] {
            #expect(item.version(id: id)?.id == "srcAV1")
        }
    }

    @Test func effectiveStreamsReflectPickedVersion() throws {
        let item = try decodeItem(Self.multiVersionJSON)
        let streams = try #require(item.tracks(versionID: "srcX265"))
        #expect(streams.first(where: { $0.kind == .video })?.codec == "hevc")
    }

    @Test func effectiveStreamsFallBackToItemLevelWhenSourceCarriesNone() throws {
        let item = try decodeItem(#"""
        {"Id":"m","Name":"M","Type":"Movie",
         "MediaStreams":[{"Index":0,"Type":"Video","Codec":"av1"}],
         "MediaSources":[{"Id":"only","Name":"Only"}]}
        """#)
        let streams = try #require(item.tracks(versionID: "only"))
        #expect(streams.first(where: { $0.kind == .video })?.codec == "av1")
    }

    @Test func effectiveSourceReturnsLoneSourceRegardlessOfID() throws {
        let item = try decodeItem(#"""
        {"Id":"m","Name":"M","Type":"Movie",
         "MediaSources":[{"Id":"only","Name":"Only","MediaStreams":[{"Index":0,"Type":"Video","Codec":"hevc"}]}]}
        """#)
        #expect(item.version(id: "whatever")?.id == "only")
    }

    @Test func decodesTrickplayManifest() throws {
        let item = try decodeItem(#"""
        {"Id":"abc","Name":"X","Type":"Movie",
         "Trickplay":{"src1":{"320":{"Width":320,"Height":180,"TileWidth":10,"TileHeight":10,
                      "ThumbnailCount":240,"Interval":10000,"Bandwidth":1000}}}}
        """#)
        let info = try #require(item.trickplay?["src1"]?.first { $0.width == 320 })
        #expect(info.width == 320)
        #expect(info.tileWidth == 10)
        #expect(info.tileHeight == 10)
        #expect(info.thumbnailCount == 240)
        #expect(info.interval == .milliseconds(10000))
    }
}

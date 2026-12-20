import Foundation
import Testing
@testable import Sodalite

@Suite("Skip segments mapping")
struct SkipSegmentsMappingTests {
    private func wire(_ items: String) throws -> [MediaSegment] {
        let json = #"{"Items":[\#(items)],"TotalRecordCount":0}"#
        return try JSONDecoder().decode(MediaSegmentsResponse.self, from: Data(json.utf8)).items
    }

    private func seg(_ type: String, _ start: Int64, _ end: Int64, id: String = "1") -> String {
        #"{"Id":"\#(id)","ItemId":"x","Type":"\#(type)","StartTicks":\#(start),"EndTicks":\#(end)}"#
    }

    @Test func outroBecomesCredits() throws {
        let mapped = SkipSegments(segments: try wire(seg("Outro", 8_000_000_000, 9_000_000_000)))
        #expect(mapped.credits == Duration.seconds(800)..<Duration.seconds(900))
        #expect(mapped.intro == nil)
    }

    @Test func commercialsSortedByStart() throws {
        let mapped = SkipSegments(segments: try wire(
            seg("Commercial", 15_000_000_000, 16_800_000_000, id: "2") + "," + seg("Commercial", 6_000_000_000, 7_800_000_000)))
        #expect(mapped.commercials.map(\.startSeconds) == [600, 1500])
    }

    @Test func previewAndUnknownAreDropped() throws {
        let mapped = SkipSegments(segments: try wire(
            seg("Preview", 0, 100, id: "a") + "," + seg("Brand New Kind", 0, 100, id: "b")))
        #expect(mapped == .none)
    }

    @Test func ticksBecomeDurations() throws {
        let mapped = SkipSegments(segments: try wire(seg("Intro", 50_000_000, 123_456_789)))
        #expect(mapped.intro?.lowerBound == .seconds(5))
        #expect(mapped.intro?.upperBound == Duration(secondsComponent: 12, attosecondsComponent: 345_678_900_000_000_000))
    }

    @Test func firstSegmentOfAKindWins() throws {
        let mapped = SkipSegments(segments: try wire(
            seg("Intro", 0, 100_000_000, id: "a") + "," + seg("Intro", 200_000_000, 300_000_000, id: "b")))
        #expect(mapped.intro == Duration.seconds(0)..<Duration.seconds(10))
    }

    /// The credits that end the file are the ones the next-episode flow wants.
    @Test func lastOutroWins() throws {
        let mapped = SkipSegments(segments: try wire(
            seg("Outro", 20_000_000_000, 21_000_000_000, id: "b") + "," + seg("Outro", 12_000_000_000, 13_000_000_000, id: "a")))
        #expect(mapped.credits == Duration.seconds(2000)..<Duration.seconds(2100))
    }

    @Test func aSegmentEndingBeforeItStartsKeepsItsStart() throws {
        let mapped = SkipSegments(segments: try wire(
            seg("Intro", 300, 100, id: "a") + "," + seg("Outro", 8_000_000_000, 100, id: "b")))
        let intro = try #require(mapped.intro)
        #expect(intro.isEmpty)
        #expect(SkipSegmentResolver.active(intro: intro, recap: nil, time: 0.00003) == nil)
        #expect(mapped.credits?.startSeconds == 800)
        #expect(mapped.credits?.isEmpty == true)
    }

    @Test func secondsMatchTheOldTickMath() {
        for ticks: Int64 in [1, 9_999_999, 36_000_000_001, 72_000_123_457, 0, 123_456_789] {
            #expect(Duration(jellyfinTicks: ticks).inSeconds == Double(ticks) / 1e7)
        }
    }

    @Test func embyChapterMarkersMapToTheSameSegments() throws {
        let chapters = try JSONDecoder().decode([JellyfinChapterDTO].self, from: Data(EmbyDialectTests.markerChapters.utf8))
        let mapped = SkipSegments(embyChapters: chapters, runTimeTicks: 900_230_000)
        #expect(mapped.intro == Duration.seconds(5)..<Duration.seconds(20))
        #expect(mapped.credits == Duration.seconds(80)..<Duration(jellyfinTicks: 900_230_000))
        #expect(mapped.recap == nil)
        #expect(mapped.commercials.isEmpty)
    }

    @Test func remoteSubtitleMapsEveryField() throws {
        let json = #"{"Id":"a/b","ProviderName":"OpenSubtitles","Name":"Movie.srt","Format":"srt","ThreeLetterISOLanguageName":"eng","DownloadCount":42,"IsHashMatch":true,"Comment":"synced"}"#
        let info = try JSONDecoder().decode(RemoteSubtitleInfo.self, from: Data(json.utf8))
        #expect(RemoteSubtitleCandidate(info) == RemoteSubtitleCandidate(
            id: "a/b", provider: "OpenSubtitles", name: "Movie.srt", format: "srt", language: "eng",
            downloads: 42, isHashMatch: true, comment: "synced"))
        let bare = try JSONDecoder().decode(RemoteSubtitleInfo.self, from: Data(#"{"Id":"z"}"#.utf8))
        #expect(RemoteSubtitleCandidate(bare).isHashMatch == false)
        #expect(RemoteSubtitleCandidate(bare).downloads == nil)
    }
}

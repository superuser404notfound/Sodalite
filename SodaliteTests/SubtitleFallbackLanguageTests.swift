import Foundation
import Testing
@testable import Sodalite

/// Fallback Subtitle Language, "Swedish, else English".
@Suite("Fallback subtitle language", .serialized)
@MainActor
struct SubtitleFallbackLanguageTests {
    private func prefs(_ name: String) -> PlaybackPreferences {
        let suite = "subtitleFallback.\(name)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return PlaybackPreferences(store: defaults)
    }

    private func stream(_ index: Int, _ lang: String, title: String? = nil, forced: Bool? = nil) -> MediaTrack {
        MediaTrack(index: index, kind: .subtitle, codec: "subrip", language: lang,
                   displayTitle: nil, title: title, isDefault: nil, isForced: forced,
                   isExternal: false, height: nil, width: nil, channels: nil,
                   dynamicRange: nil, averageFrameRate: nil,
                   realFrameRate: nil, profile: nil, bitRate: nil, dvProfile: nil)
    }

    @Test func orderIsPreferredThenFallback() {
        let p = prefs("order")
        p.preferredSubtitleLanguage = "swe"
        p.fallbackSubtitleLanguage = "eng"
        #expect(p.subtitleLanguageOrder == ["swe", "eng"])
        #expect(p.activeFallbackSubtitleLanguage == "eng")
    }

    /// A fallback alone would quietly turn subtitles on for someone who chose Auto.
    @Test func fallbackNeedsAPreferredLanguage() {
        let p = prefs("noPreferred")
        p.fallbackSubtitleLanguage = "eng"
        #expect(p.subtitleLanguageOrder.isEmpty)
        #expect(p.activeFallbackSubtitleLanguage == nil)
    }

    @Test func sameLanguageTwiceIsOneEntry() {
        let p = prefs("same")
        p.preferredSubtitleLanguage = "eng"
        p.fallbackSubtitleLanguage = "eng"
        #expect(p.subtitleLanguageOrder == ["eng"])
        #expect(p.activeFallbackSubtitleLanguage == nil)
    }

    @Test func storedValueSurvivesARelaunch() {
        let suite = "subtitleFallback.relaunch"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        PlaybackPreferences(store: defaults).fallbackSubtitleLanguage = "eng"
        #expect(PlaybackPreferences(store: defaults).fallbackSubtitleLanguage == "eng")
    }

    @Test func skipBackWindowTriesTheFallbackBeforeTheAudio() {
        let streams = [stream(2, "de"), stream(3, "en")]
        #expect(SkipBackSubtitleWindow.resolveTrack(
            streams: streams, preferredSubtitleLanguage: "sv", fallbackSubtitleLanguage: "en",
            audioLanguage: "deu") == 3)
    }

    @Test func systemCaptionWindowTriesTheFallbackBeforeTheAppLanguage() {
        let streams = [stream(2, "de"), stream(3, "en")]
        #expect(SystemCaptionWindow.resolveTrack(
            streams: streams, requestedLanguage: nil, preferredSubtitleLanguage: "sv",
            fallbackSubtitleLanguage: "en", preferredLanguage: "de", audioLanguage: "deu") == 3)
    }

    @Test func logNamesTheFallback() {
        let line = SubtitleAutoPickLog.ruleLine(.fallbackLanguage("eng", picked: stream(3, "eng")))
        #expect(line.contains("Fallback Subtitle Language eng"))
        #expect(SubtitleAutoPickLog.ruleLine(.fallbackLanguage("eng", picked: nil)).contains("either"))
    }

    // MARK: - Sync

    @Test func syncCarriesTheFallback() throws {
        let source = prefs("syncSource")
        source.preferredSubtitleLanguage = "swe"
        source.fallbackSubtitleLanguage = "eng"
        let target = prefs("syncTarget")
        ProfilePlaybackPayload(collecting: source, stamp: .now).apply(to: target)
        #expect(target.fallbackSubtitleLanguage == "eng")
    }

    /// nil in the record means an older build wrote it, so the local value stays. "" is an explicit None.
    @Test func syncTellsNoneApartFromAnOlderRecord() throws {
        let cleared = prefs("syncCleared")
        cleared.preferredSubtitleLanguage = "swe"
        let target = prefs("syncClearedTarget")
        target.preferredSubtitleLanguage = "swe"
        target.fallbackSubtitleLanguage = "eng"
        ProfilePlaybackPayload(collecting: cleared, stamp: .now).apply(to: target)
        #expect(target.fallbackSubtitleLanguage == nil)

        var older = ProfilePlaybackPayload(collecting: cleared, stamp: .now)
        older.fallbackSubtitleLanguage = nil
        target.fallbackSubtitleLanguage = "eng"
        older.apply(to: target)
        #expect(target.fallbackSubtitleLanguage == "eng")
    }

    // MARK: - Review follow-ups

    /// "Swedish, else English" means readable subtitles: a Swedish signs track is not that.
    @Test func aFullFallbackTrackBeatsAPartialPreferredOne() {
        let streams = [stream(2, "swe", title: "Signs & Songs"), stream(3, "swe", forced: true), stream(4, "eng")]
        let pick = SkipBackSubtitleWindow.bestTrack(streams: streams, languages: ["swe", "eng"])
        #expect(pick?.track.index == 4)
        #expect(pick?.language == "eng")
        #expect(SkipBackSubtitleWindow.resolveTrack(
            streams: streams, preferredSubtitleLanguage: "swe", fallbackSubtitleLanguage: "eng",
            audioLanguage: "deu") == 4)
    }

    @Test func aPartialPreferredTrackStillWinsWithoutAFullAlternative() {
        let streams = [stream(3, "swe", forced: true), stream(4, "eng", forced: true)]
        #expect(SkipBackSubtitleWindow.bestTrack(streams: streams, languages: ["swe", "eng"])?.track.index == 3)
    }

    @Test func aFullPreferredTrackWins() {
        let streams = [stream(3, "swe"), stream(4, "eng")]
        #expect(SkipBackSubtitleWindow.bestTrack(streams: streams, languages: ["swe", "eng"])?.track.index == 3)
    }

    @Test func clearingThePreferredLanguageClearsTheFallback() {
        let p = prefs("clear")
        p.preferredSubtitleLanguage = "swe"
        p.fallbackSubtitleLanguage = "eng"
        p.preferredSubtitleLanguage = nil
        #expect(p.fallbackSubtitleLanguage == nil)
    }

    @Test func choosingTheFallbackAsPreferredClearsTheFallback() {
        let p = prefs("promote")
        p.preferredSubtitleLanguage = "swe"
        p.fallbackSubtitleLanguage = "eng"
        p.preferredSubtitleLanguage = "eng"
        #expect(p.fallbackSubtitleLanguage == nil)
    }

    @Test func fallbackChoicesLeaveOutThePreferredLanguage() {
        let codes = PlaybackPreferences.fallbackSubtitleLanguageChoices(excluding: "swe").map(\.code)
        #expect(codes.first == .some(nil))
        #expect(!codes.contains("swe"))
        #expect(codes.contains("eng"))
    }
}

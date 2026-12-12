import Testing
import Foundation
@testable import Sodalite

@MainActor
struct ThemeSongVolumeTests {
    private func scratch(_ name: String) -> PlaybackPreferences {
        PlaybackPreferences(store: UserDefaults(suiteName: "test.themeSongVolume.\(name).\(UUID())")!)
    }

    @Test("an existing setup keeps the level it always had")
    func defaultsToTheOldLevel() {
        #expect(scratch("default").themeSongVolume == .loud)
        #expect(ThemeSongVolume.loud.gain == 0.5)
    }

    @Test("each step is half the one above")
    func stepsAreSixDecibelsApart() {
        #expect(ThemeSongVolume.medium.gain == ThemeSongVolume.loud.gain / 2)
        #expect(ThemeSongVolume.quiet.gain == ThemeSongVolume.medium.gain / 2)
    }

    @Test("the level persists in its own key")
    func persists() {
        let defaults = UserDefaults(suiteName: "test.themeSongVolume.persist.\(UUID())")!
        PlaybackPreferences(store: defaults).themeSongVolume = .quiet
        #expect(PlaybackPreferences(store: defaults).themeSongVolume == .quiet)
    }

    @Test("the profile record carries the level to another device")
    func roundTrips() {
        let source = scratch("source")
        source.themeSongVolume = .medium
        let payload = ProfilePlaybackPayload(collecting: source, stamp: .now)
        #expect(payload.themeSongVolume == "medium")
        let target = scratch("target")
        payload.apply(to: target)
        #expect(target.themeSongVolume == .medium)
    }

    @Test("a record from an older build or with an unknown level keeps the local value")
    func missingOrUnknownKeepsLocal() {
        let target = scratch("local")
        target.themeSongVolume = .quiet
        var payload = ProfilePlaybackPayload(collecting: scratch("old"), stamp: .now)
        payload.themeSongVolume = nil
        payload.apply(to: target)
        #expect(target.themeSongVolume == .quiet)
        payload.themeSongVolume = "whisper"
        payload.apply(to: target)
        #expect(target.themeSongVolume == .quiet)
    }
}

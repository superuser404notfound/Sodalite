import Testing
import Foundation
@testable import Sodalite

/// Sodalite#281: the ring jog moves a pending scrub by seconds, adding to where it stands.
@MainActor
struct JogScrubTests {

    private func makeVM() throws -> PlayerViewModel {
        // 7200 s runtime.
        let item = try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"m1","Name":"Movie","Type":"Movie","RunTimeTicks":72000000000}"#.utf8))
        let prefs = PlaybackPreferences(store: UserDefaults(suiteName: "test.jogscrub.\(UUID())")!)
        return PlayerViewModel(item: item, startFromBeginning: false, playbackService: RecordingPlaybackService(),
                               userID: "u", preferences: prefs)
    }

    @Test func firstJogOpensAScrubFromThePlayhead() throws {
        let vm = try makeVM()
        vm.progress = 0.5
        vm.jogScrub(seconds: 72)
        #expect(vm.isScrubbing)
        #expect(vm.showControls)
        #expect(abs(vm.scrubProgress - 0.51) < 0.0001)
    }

    @Test func jogsAddUp() throws {
        let vm = try makeVM()
        vm.progress = 0.5
        vm.jogScrub(seconds: 72)
        vm.jogScrub(seconds: 72)
        vm.jogScrub(seconds: -36)
        #expect(abs(vm.scrubProgress - 0.515) < 0.0001)
    }

    /// Review finding: Up from an open scrub cancels its 5 s lapse, and the bar then closed over a scrub
    /// that the next click on the picture still committed.
    @Test func closingTheControlsDropsAForgottenScrub() throws {
        let vm = try makeVM()
        vm.jogScrub(seconds: 60)
        #expect(vm.isScrubbing)
        vm.hideControls()
        #expect(!vm.isScrubbing)
    }

    @Test func jogStopsAtTheEnds() throws {
        let vm = try makeVM()
        vm.progress = 0.01
        vm.jogScrub(seconds: -600)
        #expect(vm.scrubProgress == 0)
        vm.jogScrub(seconds: 100_000)
        #expect(vm.scrubProgress == 1)
    }

    @Test func aSwipeAfterAJogContinuesFromTheJog() throws {
        let vm = try makeVM()
        vm.progress = 0.5
        vm.jogScrub(seconds: 720)
        vm.scrubPanEnded()
        vm.scrub(delta: 0)
        #expect(abs(vm.scrubProgress - 0.6) < 0.0001)
    }

    @Test func aJogTakesOverAPendingSkip() throws {
        let vm = try makeVM()
        vm.progress = 0.5
        vm.seekJump(seconds: 72)
        #expect(vm.skipCommitTask != nil)
        vm.jogScrub(seconds: 72)
        #expect(vm.skipCommitTask == nil, "the skip would seek mid-jog")
        #expect(vm.isScrubbing)
        #expect(abs(vm.scrubProgress - 0.52) < 0.0001)
    }

    /// #115: a swipe takes over a pending press-skip the way the jog does. Left pending, the skip
    /// committed mid-swipe, and its `.press` readout made the click that ends the swipe count as one
    /// more edge press instead of the swipe's confirm.
    @Test func aSwipeTakesOverAPendingSkip() throws {
        let vm = try makeVM()
        vm.progress = 0.5
        vm.seekJump(seconds: 72)
        vm.scrub(delta: 0)
        #expect(vm.skipCommitTask == nil, "the skip would seek mid-swipe")
        #expect(vm.seekReadout == nil)
        #expect(vm.isScrubbing)
        #expect(abs(vm.scrubProgress - 0.51) < 0.0001, "the swipe starts where the skip landed")
    }

    /// Measured from the playhead, so lifting the thumb (which moves `scrubStartProgress` to the
    /// target) does not make a swipe look like drift to the edge-click rule.
    @Test func swipedSecondsSurvivesTheLift() throws {
        let vm = try makeVM()
        vm.progress = 0.5
        #expect(vm.swipedSeconds == 0)
        vm.scrub(delta: 0.1)
        #expect(abs(vm.swipedSeconds - 216) < 0.01)
        vm.scrubPanEnded()
        #expect(abs(vm.swipedSeconds - 216) < 0.01)
    }
}

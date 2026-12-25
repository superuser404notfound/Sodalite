import SwiftUI
import Testing
@testable import Sodalite

/// Sodalite#290: a reordered Home row slides, everything else is painted at once.
struct HomeRowMotionTests {
    @Test func aSwapAndANewCardMove() {
        #expect(HomeRowMotion.moves(from: ["a", "b", "c"], to: ["b", "a", "c"]))
        #expect(HomeRowMotion.moves(from: ["a", "b"], to: ["new", "a", "b"]))
        #expect(HomeRowMotion.moves(from: ["a", "b"], to: ["b"]))
    }

    @Test func anUnchangedOrUnrelatedRowDoesNot() {
        #expect(!HomeRowMotion.moves(from: ["a", "b"], to: ["a", "b"]))
        #expect(!HomeRowMotion.moves(from: [], to: ["a", "b"]))
        #expect(!HomeRowMotion.moves(from: ["a", "b"], to: ["x", "y"]))
    }

    @Test func theMoveWaitsForTheCoverToLeave() {
        let revealed = ContinuousClock.now
        #expect(HomeRowMotion.delay(revealedAt: nil) == 0)
        #expect(abs(HomeRowMotion.delay(revealedAt: revealed, now: revealed + .milliseconds(200)) - 0.4) < 0.001)
        #expect(HomeRowMotion.delay(revealedAt: revealed, now: revealed + .seconds(5)) == 0)
    }

    @Test func reduceMotionPaintsAtOnce() {
        #expect(HomeRowMotion.animation(from: ["a", "b"], to: ["b", "a"], revealedAt: nil, reduceMotion: true) == nil)
        #expect(HomeRowMotion.animation(from: ["a", "b"], to: ["b", "a"], revealedAt: nil, reduceMotion: false) != nil)
    }
}

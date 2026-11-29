import Foundation
import Testing
@testable import Sodalite

/// A playhead turned into a position must land on the tick the old `Int64(seconds * 10_000_000)`
/// sent, for a rewind, a restart at 0, a fractional playhead and the long tail of a day.
@Suite("Playhead ticks")
struct PlayheadTicksTests {

    @Test func aTruncatedPlayheadRoundTripsThroughDurationToTheSameJellyfinTicks() {
        let fixed: [(Double, Int64)] = [
            (0, 0),
            (0.1, 1_000_000),
            (1234.5678, 12_345_678_000),
            (5400.0000001, 54_000_000_001),
            (86399.99999, 863_999_999_900),
        ]
        for (seconds, ticks) in fixed {
            #expect(Duration.playhead(seconds: seconds).jellyfinTicks == ticks, "\(seconds)")
            #expect(Duration.playhead(seconds: seconds).jellyfinTicks == Int64(seconds * 10_000_000), "\(seconds)")
        }

        var rng = SplitMix64(seed: 0x5EED_0005)
        var mismatches: [Double] = []
        for _ in 0..<10_000 {
            let seconds = Double.random(in: 0...30_000, using: &rng)
            if Duration.playhead(seconds: seconds).jellyfinTicks != Int64(seconds * 10_000_000) {
                mismatches.append(seconds)
            }
        }
        #expect(mismatches.isEmpty, "\(mismatches.prefix(5))")
    }

    /// The position comes back out as exactly the seconds the old tick value stood for.
    @Test func aPlayheadReadsBackThroughWholeTicks() {
        let position = Duration.playhead(seconds: 1234.5678)
        #expect(position.inSeconds == Double(12_345_678_000) / 10_000_000)
        #expect(Duration(hundredNanoseconds: 12_345_678_000) == position)
        #expect(Duration(hundredNanoseconds: 12_345_678_000) == Duration(jellyfinTicks: 12_345_678_000))
    }

    /// The fallback to the resume point happens exactly where the old `ticks > 0` did.
    @Test func aPlayheadUnderOneTickFallsBackToTheResumePoint() {
        let resume = Duration(jellyfinTicks: 24_000_000_000)
        #expect(PlayerViewModel.reportedPosition(playbackTime: 0, resume: resume) == resume)
        #expect(PlayerViewModel.reportedPosition(playbackTime: 0.00000001, resume: resume) == resume)
        #expect(PlayerViewModel.reportedPosition(playbackTime: 12, resume: resume) == .seconds(12))
    }
}

/// A small seeded generator, so the random set is the same set on every run.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

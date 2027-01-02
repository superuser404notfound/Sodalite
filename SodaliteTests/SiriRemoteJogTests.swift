import Testing
import Foundation
@testable import Sodalite

#if os(tvOS)
/// Sodalite#281: circling the clickpad ring scrubs. The model sees only absolute pad readings
/// (-1...1, y up) with a timestamp, so every rule is testable without the remote.
struct SiriRemoteJogTests {

    private let hour = 3600.0

    /// A point on a circle of `radius`, at `degrees` measured anticlockwise from the right edge.
    private func point(_ degrees: Double, radius: Double = 0.95) -> (Float, Float) {
        let r = degrees * .pi / 180
        return (Float(cos(r) * radius), Float(sin(r) * radius))
    }

    /// Rests on the ring at `degrees` until the jog arms. Returns the time it armed at.
    @discardableResult
    private func arm(_ jog: inout SiriRemoteJog, at degrees: Double = 90, from t0: Double = 0) -> Double {
        let (x, y) = point(degrees)
        _ = jog.ingest(x: x, y: y, at: t0, durationSeconds: 2 * hour)
        let armed = t0 + SiriRemoteJog.armDwell
        #expect(jog.ingest(x: x, y: y, at: armed, durationSeconds: 2 * hour) == .began)
        return armed
    }

    /// Feeds a sweep from `start` to `end` degrees in `steps` samples over `seconds`, summing the
    /// scrub seconds it produced.
    private func sweep(_ jog: inout SiriRemoteJog, from start: Double, to end: Double,
                       steps: Int = 20, over seconds: Double = 1, startingAt t0: Double,
                       duration: Double = 7200) -> Double {
        var total = 0.0
        for i in 1...steps {
            let deg = start + (end - start) * Double(i) / Double(steps)
            let (x, y) = point(deg)
            if case .moved(let s) = jog.ingest(x: x, y: y, at: t0 + seconds * Double(i) / Double(steps),
                                               durationSeconds: duration) {
                total += s
            }
        }
        return total
    }

    @Test func clickShorterThanDwellNeverArms() {
        var jog = SiriRemoteJog()
        let (x, y) = point(0)
        #expect(jog.ingest(x: x, y: y, at: 0, durationSeconds: 7200) == nil)
        #expect(jog.ingest(x: x, y: y, at: 0.1, durationSeconds: 7200) == nil)
        #expect(jog.ingest(x: 0, y: 0, at: 0.15, durationSeconds: 7200) == nil)
        #expect(!jog.isEngaged)
    }

    @Test func restOnRingArmsAfterDwell() {
        var jog = SiriRemoteJog()
        arm(&jog)
        #expect(jog.isEngaged)
    }

    @Test func centreTouchNeverArms() {
        var jog = SiriRemoteJog()
        for i in 0...20 {
            #expect(jog.ingest(x: 0.3, y: 0.2, at: Double(i) * 0.1, durationSeconds: 7200) == nil)
        }
        #expect(!jog.isEngaged)
    }

    @Test func clockwiseIsForward() {
        var jog = SiriRemoteJog()
        let t = arm(&jog, at: 90)
        // A quarter turn clockwise from the top to the right edge.
        #expect(sweep(&jog, from: 90, to: 0, startingAt: t) > 0)
    }

    @Test func anticlockwiseIsBackward() {
        var jog = SiriRemoteJog()
        let t = arm(&jog, at: 90)
        #expect(sweep(&jog, from: 90, to: 180, startingAt: t) < 0)
    }

    @Test func unwrapsAcrossPi() {
        var jog = SiriRemoteJog()
        // The left edge is where atan2 flips from +pi to -pi. A slow quarter turn across it must read
        // as a quarter turn, not as three quarters the other way.
        let t = arm(&jog, at: 135)
        let seconds = sweep(&jog, from: 135, to: 225, steps: 40, over: 2, startingAt: t)
        // Anticlockwise, slow: a quarter of the fine 60 s turn.
        #expect(seconds < 0)
        #expect(abs(seconds + 15) < 1)
    }

    @Test func hysteresisKeepsJogAlive() {
        var jog = SiriRemoteJog()
        let t = arm(&jog, at: 90)
        let (x, y) = point(80, radius: 0.7)
        _ = jog.ingest(x: x, y: y, at: t + 0.05, durationSeconds: 7200)
        #expect(jog.isEngaged)
    }

    @Test func dropsBelowReleaseEnds() {
        var jog = SiriRemoteJog()
        let t = arm(&jog, at: 90)
        let (x, y) = point(80, radius: 0.4)
        #expect(jog.ingest(x: x, y: y, at: t + 0.05, durationSeconds: 7200) == .ended)
        #expect(!jog.isEngaged)
    }

    @Test func liftEnds() {
        var jog = SiriRemoteJog()
        let t = arm(&jog)
        #expect(jog.ingest(x: 0, y: 0, at: t + 0.05, durationSeconds: 7200) == .ended)
        #expect(!jog.isEngaged)
    }

    @Test func restingThumbProducesNoScrub() {
        var jog = SiriRemoteJog()
        let t = arm(&jog, at: 90)
        // Sensor jitter of a fraction of a degree on a still thumb.
        var moved = false
        for i in 1...30 {
            let (x, y) = point(90 + (i.isMultiple(of: 2) ? 3 : -3))
            if case .moved = jog.ingest(x: x, y: y, at: t + Double(i) * 0.016, durationSeconds: 7200) {
                moved = true
            }
        }
        #expect(!moved)
    }

    @Test func slowTurnIsFine() {
        #expect(SiriRemoteJog.secondsPerTurn(turnsPerSecond: 0.2, durationSeconds: 7200) == 60)
    }

    @Test func fastTurnIsCoarse() {
        #expect(SiriRemoteJog.secondsPerTurn(turnsPerSecond: 1.25, durationSeconds: 7200) == 1440)
    }

    /// A comment on #281: crossing a film took too many circles. One turn a second is a brisk thumb.
    @Test func aBriskTurnCrossesAFilmAndAGentleOneStaysFine() {
        #expect(SiriRemoteJog.secondsPerTurn(turnsPerSecond: 1, durationSeconds: 7200) > 600)
        #expect(SiriRemoteJog.secondsPerTurn(turnsPerSecond: 0.65, durationSeconds: 7200) < 130)
    }

    @Test func shortItemNeverBelowFine() {
        #expect(SiriRemoteJog.secondsPerTurn(turnsPerSecond: 3, durationSeconds: 300) == 60)
    }

    @Test func fasterTurnCoversMoreTimePerTurn() {
        var slow = SiriRemoteJog()
        let ts = arm(&slow, at: 90)
        let slowSeconds = sweep(&slow, from: 90, to: -270, steps: 120, over: 4, startingAt: ts)
        var fast = SiriRemoteJog()
        let tf = arm(&fast, at: 90)
        // Three turns a second at the pad's roughly 60 Hz: about 20 readings per turn.
        let fastSeconds = sweep(&fast, from: 90, to: -270, steps: 20, over: 0.33, startingAt: tf)
        #expect(slowSeconds > 50 && slowSeconds < 70)
        #expect(fastSeconds > 400)
    }

    /// Review finding: the reference angle used to grow by every delta, and the wrap fixes only one
    /// turn, so from the second circle on each crossing of the left edge jumped a whole turn the
    /// other way.
    @Test(arguments: [1.0, -1.0])
    func threeTurnsKeepOneDirection(sign: Double) {
        var jog = SiriRemoteJog()
        let t = arm(&jog, at: 90)
        var total = 0.0
        // Three slow turns, 60 readings each (6 degrees apart) at 15 Hz: 0.25 turns a second.
        for i in 1...180 {
            let (x, y) = point(90 - sign * 6 * Double(i))
            if case .moved(let s) = jog.ingest(x: x, y: y, at: t + Double(i) / 15, durationSeconds: 7200) {
                #expect(s * sign > 0, "reading \(i) moved \(s) s the wrong way")
                total += s
            }
        }
        #expect(abs(total - sign * 180) < 5)
    }

    @Test func aSmallTurnDoesNotOpenAScrub() {
        var jog = SiriRemoteJog()
        let t = arm(&jog, at: 90)
        let (x, y) = point(85)
        #expect(jog.ingest(x: x, y: y, at: t + 0.1, durationSeconds: 7200) == nil)
    }

    @Test func passingTheStartAngleKeepsTheWholeTurn() {
        var jog = SiriRemoteJog()
        let t = arm(&jog, at: 90)
        let (x, y) = point(72)
        // 18 degrees clockwise, slow: 18/360 of the fine 60 s turn.
        guard case .moved(let s) = jog.ingest(x: x, y: y, at: t + 1, durationSeconds: 7200) else {
            Issue.record("no move past the start angle")
            return
        }
        #expect(abs(s - 3) < 0.01)
    }

    @Test func resetForgetsAnUnfinishedRest() {
        var jog = SiriRemoteJog()
        let (x, y) = point(0)
        _ = jog.ingest(x: x, y: y, at: 0, durationSeconds: 7200)
        #expect(jog.reset() == nil)
        // A quick ring click long after must not count the old rest towards the dwell.
        #expect(jog.ingest(x: x, y: y, at: 5, durationSeconds: 7200) == nil)
        #expect(!jog.isEngaged)
    }

    /// Device test: circling straight away, without the rest, never armed, because a thumb circling by
    /// feel dips inside the ring for a reading or two and each dip restarted the dwell.
    @Test func circlingWithoutRestArms() {
        var jog = SiriRemoteJog()
        var events: [SiriRemoteJog.Event] = []
        var total = 0.0
        // A slow half turn clockwise from the top, one reading in four dipping to 0.7.
        for i in 0...60 {
            let (x, y) = point(90 - 3 * Double(i), radius: i.isMultiple(of: 4) ? 0.7 : 0.9)
            if let event = jog.ingest(x: x, y: y, at: Double(i) / 30, durationSeconds: 7200) {
                events.append(event)
                if case .moved(let s) = event { total += s }
            }
        }
        #expect(events.first == .began)
        // The arming sweep counts: half a fine turn.
        #expect(abs(total - 30) < 1)
    }

    @Test func swipeAcrossThePadNeverArms() {
        var jog = SiriRemoteJog()
        // Top edge to bottom edge through the middle.
        for i in 0...30 {
            let y = Float(0.95 - 1.9 * Double(i) / 30)
            #expect(jog.ingest(x: 0.1, y: y, at: Double(i) / 60, durationSeconds: 7200) == nil)
        }
        #expect(!jog.isEngaged)
    }

    /// Review finding: a straight swipe off centre changes angle too, and armed the jog.
    @Test(arguments: [(Float(0.7), true), (Float(0.75), false)])
    func straightSwipeNearTheEdgeNeverArms(offset: Float, vertical: Bool) {
        var jog = SiriRemoteJog()
        for i in 0...40 {
            let along = Float(-0.65 + 1.3 * Double(i) / 40)
            let (x, y) = vertical ? (offset, along) : (along, offset)
            #expect(jog.ingest(x: x, y: y, at: Double(i) / 60, durationSeconds: 7200) == nil)
        }
        #expect(!jog.isEngaged)
    }

    @Test func clickOnTheRingNeverArms() {
        var jog = SiriRemoteJog()
        // A press wobbles a few degrees in place.
        for i in 0...10 {
            let (x, y) = point(i.isMultiple(of: 2) ? 2 : -2)
            #expect(jog.ingest(x: x, y: y, at: Double(i) / 60, durationSeconds: 7200) == nil)
        }
        #expect(!jog.isEngaged)
    }

    @Test func aRestOnTheRingDoesNotArmFromTheButtons() {
        var jog = SiriRemoteJog()
        let (x, y) = point(0)
        for i in 0...60 {
            #expect(jog.ingest(x: x, y: y, at: Double(i) / 30, durationSeconds: 7200, fromButtonRow: true) == nil)
        }
        #expect(!jog.isEngaged)
    }

    /// A bent swipe between the buttons covers less than a quarter of the ring, a circle covers more.
    @Test(arguments: [(70, false), (95, true)])
    func aCircleFromTheButtonsArmsAfterAQuarter(degrees: Int, arms: Bool) {
        var jog = SiriRemoteJog()
        var total = 0.0
        for i in 0...(degrees / 5) {
            let (x, y) = point(90 - 5 * Double(i))
            if case .moved(let s) = jog.ingest(x: x, y: y, at: Double(i) / 30, durationSeconds: 7200,
                                               fromButtonRow: true) { total += s }
        }
        #expect(jog.isEngaged == arms)
        // The quarter circle that armed it does not move the timeline by itself.
        #expect(total == 0)
    }

    @Test func resetEndsAnEngagedJog() {
        var jog = SiriRemoteJog()
        arm(&jog)
        #expect(jog.reset() == .ended)
        #expect(!jog.isEngaged)
    }
}
#endif

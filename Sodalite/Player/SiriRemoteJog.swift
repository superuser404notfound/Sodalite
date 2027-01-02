#if os(tvOS)
import Foundation

/// Sodalite#281: the system player's jog gesture. Rest a thumb on the clickpad's outer ring, then
/// circle it, clockwise to scrub forward, anticlockwise to scrub back.
///
/// Apple offers no API for it. GameController reports the thumb's absolute position on the pad
/// (`GCMicroGamepad.reportsAbsoluteDpadValues`, -1...1 with y up), and this turns that stream into
/// scrub seconds. Kept free of the framework so it is testable without the remote.
///
/// The numbers below are first guesses for the device test. Every engage is logged with them, so they
/// can be retuned from a real thumb instead of from taste.
struct SiriRemoteJog {

    enum Event: Equatable {
        case began
        case moved(seconds: Double)
        case ended
    }

    /// How far out a touch has to be to count as on the ring. The ring is the pad's outer band, and a
    /// swipe that only grazes the edge stays below this for most of its path.
    static let ringRadius: Float = 0.8
    /// Once engaged, the thumb may drift inward to here before the jog ends. Circling a ring by feel is
    /// not a perfect circle, and ending at the arm radius dropped the jog mid-turn.
    static let releaseRadius: Float = 0.6
    /// How long a thumb rests on the ring before circling counts. A click on the ring (the 2nd-gen
    /// remote's left and right presses) touches it for far less. Same value as the resting-touch reveal
    /// (Sodalite#167), so one rest raises the transport and arms the jog together.
    static let armDwell: TimeInterval = 0.35
    /// Angle (radians, about 10 degrees) the thumb has to turn after arming before anything moves. A
    /// thumb resting on the ring drifts by a few degrees, and a scrub opened by that drift took the
    /// next click: it committed the scrub instead of resuming playback. Nothing is lost, the first
    /// move carries the whole turn.
    static let startAngle: Double = 0.17
    /// Circling straight away arms too, without the rest: the thumb travels this far (radians, about
    /// 35 degrees) along the outer band. On the device most first circles never armed by rest, because
    /// a thumb circling by feel dips inward for a reading or two and every dip restarted the dwell. A
    /// click or a swipe across the pad does not travel along the band.
    static let armSweep: Double = 0.6
    /// The sweep that arms while a button above the timeline is focused (radians, a quarter circle).
    /// Longer than `armSweep`, and the rest does not arm there at all, because the same thumb swipes
    /// between the buttons and its swipes bend too.
    static let buttonRowArmSweep: Double = .pi / 2
    /// The band an arming sweep has to stay in. Wider than `ringRadius` for the same reason as
    /// `releaseRadius`.
    static let sweepRadius: Float = 0.65
    /// Once moving, the angle a reading has to cover before it counts, against sensor jitter. Below it
    /// the reference angle stays put, so a very slow turn still adds up.
    static let deadband: Double = 0.03

    /// A slow turn covers this much time per full circle, for finding a line of dialogue.
    static let fineSecondsPerTurn: Double = 60
    /// A fast turn covers this share of the runtime per full circle, so a long film is quick to cross.
    static let coarseFractionPerTurn: Double = 0.2
    /// At or below this speed the jog is fully fine, at or above `fastTurnsPerSecond` fully coarse. A
    /// thumb on this small ring hardly gets past one and a half turns a second, so with the fast end at
    /// 2.0 the coarse rate was out of reach.
    static let slowTurnsPerSecond: Double = 0.5
    static let fastTurnsPerSecond: Double = 1.25

    private(set) var isEngaged = false
    private var hasMoved = false
    private var ringSince: TimeInterval?
    private var sweepStart: (angle: Double, time: TimeInterval)?
    private var sweepLast: Double = 0
    private var swept: Double = 0
    /// Where the sweep was halfway to `armSweep`, for the curve check.
    private var sweepPoints: (start: SIMD2<Float>, mid: SIMD2<Float>?) = (.zero, nil)
    private var lastAngle: Double = 0
    private var lastTime: TimeInterval = 0
    /// Smoothed turning speed. One sample's speed is noisy (a 60 Hz stream on a hand-held surface),
    /// and the raw value made the rate jump between fine and coarse within one turn.
    private var speed: Double = 0

    /// How much time one full circle covers at `turnsPerSecond`. Never below the fine rate, so a short
    /// episode does not get a jog that is coarser when turned slowly than a film turned fast.
    static func secondsPerTurn(turnsPerSecond: Double, durationSeconds: Double) -> Double {
        let coarse = max(fineSecondsPerTurn, coarseFractionPerTurn * durationSeconds)
        let blend = min(max((turnsPerSecond - slowTurnsPerSecond) / (fastTurnsPerSecond - slowTurnsPerSecond), 0), 1)
        // Squared, so a turn only a little faster than the slow one stays close to the fine rate.
        return fineSecondsPerTurn + (coarse - fineSecondsPerTurn) * blend * blend
    }

    /// One pad reading. `durationSeconds` is what the scrub maps across (the item, or a live window).
    /// `fromButtonRow`: the thumb landed while a button was focused, see `buttonRowArmSweep`.
    mutating func ingest(x: Float, y: Float, at time: TimeInterval, durationSeconds: Double,
                         fromButtonRow: Bool = false) -> Event? {
        let armSweep = fromButtonRow ? Self.buttonRowArmSweep : Self.armSweep
        let radius = hypotf(x, y)
        // The pad recentres to exactly 0,0 when the thumb lifts.
        if x == 0, y == 0 {
            return end()
        }
        guard isEngaged else {
            if radius >= Self.sweepRadius {
                let angle = Double(atan2f(y, x))
                let here = SIMD2(x, y)
                if let start = sweepStart {
                    swept += remainder(angle - sweepLast, 2 * .pi)
                    sweepLast = angle
                    if sweepPoints.mid == nil, abs(swept) >= armSweep / 2 {
                        sweepPoints.mid = here
                    }
                    if abs(swept) >= armSweep {
                        if let mid = sweepPoints.mid, Self.curves(from: sweepPoints.start, via: mid, to: here, like: swept) {
                            // The sweep's own travel counts: the next reading measures from where it
                            // began. Not from the buttons, where a quarter circle at once is a leap.
                            if fromButtonRow {
                                engage(angle: angle, time: time)
                            } else {
                                engage(angle: start.angle, time: start.time)
                            }
                            return .began
                        }
                        // A straight swipe near the edge also changes angle. Start over from here.
                        sweepStart = (angle, time)
                        sweepPoints = (here, nil)
                        swept = 0
                    }
                } else {
                    sweepStart = (angle, time)
                    sweepLast = angle
                    sweepPoints = (here, nil)
                    swept = 0
                }
            } else {
                sweepStart = nil
            }
            guard radius >= Self.ringRadius, !fromButtonRow else {
                ringSince = nil
                return nil
            }
            guard let since = ringSince else {
                ringSince = time
                return nil
            }
            guard time - since >= Self.armDwell else { return nil }
            engage(angle: Double(atan2f(y, x)), time: time)
            return .began
        }
        guard radius >= Self.releaseRadius else { return end() }

        let angle = Double(atan2f(y, x))
        // atan2 jumps by a full turn where the circle crosses the left edge. The reference is always a
        // raw atan2 value, so one correction is enough however many turns came before.
        let delta = remainder(angle - lastAngle, 2 * .pi)
        guard abs(delta) >= (hasMoved ? Self.deadband : Self.startAngle) else { return nil }

        // Only guards a zero interval; the pad reports at roughly 60 Hz.
        let elapsed = max(time - lastTime, 1.0 / 240)
        hasMoved = true
        lastAngle = angle
        lastTime = time
        // atan2 grows anticlockwise, and clockwise is forward.
        let turns = -delta / (2 * .pi)
        speed = speed == 0 ? abs(turns) / elapsed : speed * 0.6 + abs(turns) / elapsed * 0.4
        return .moved(seconds: turns * Self.secondsPerTurn(turnsPerSecond: speed, durationSeconds: durationSeconds))
    }

    /// Forget the touch: an unfinished rest and an engaged jog. Returns `.ended` if a jog was running.
    /// For readings the host may not act on, so a rest from before (a click that opened a menu, say)
    /// cannot count towards the dwell of a later quick click.
    mutating func reset() -> Event? { end() }

    /// Whether the path bends the way it turns around the centre. Along a circle the direction of travel
    /// turns with the angle (by half the swept angle between these three points), along a straight line
    /// it does not turn at all. Half of the circle's bend is required, so a wobbly thumb still passes.
    static func curves(from a: SIMD2<Float>, via b: SIMD2<Float>, to c: SIMD2<Float>, like swept: Double) -> Bool {
        let first = b - a, second = c - b
        let bend = remainder(Double(atan2f(second.y, second.x) - atan2f(first.y, first.x)), 2 * .pi)
        return bend * swept > 0 && abs(bend) >= abs(swept) / 4
    }

    private mutating func engage(angle: Double, time: TimeInterval) {
        isEngaged = true
        hasMoved = false
        lastAngle = angle
        lastTime = time
        speed = 0
        ringSince = nil
        sweepStart = nil
    }

    private mutating func end() -> Event? {
        ringSince = nil
        sweepStart = nil
        guard isEngaged else { return nil }
        isEngaged = false
        return .ended
    }
}
#endif

import CoreGraphics
import Foundation

/// The axis a touchpad pan on the player commits to. A pan commits once its travel passes the
/// threshold AND one axis clearly dominates; a diagonal stays undecided and does nothing, because
/// the cheap mistake there was the expensive one: a down swipe toward the progress bar that drifted
/// sideways committed horizontal and scrubbed (or stepped to the neighbouring button) instead.
enum PlayerPanAxis: Equatable {
    case undetermined, horizontal, vertical

    /// Travel (pt) before a pan may commit; low enough to feel responsive.
    static let commitThreshold: CGFloat = 40
    /// How many times longer the winning axis must be than the other (2 = within ~27 degrees of it).
    static let dominance: CGFloat = 2

    static func resolve(translation t: CGPoint) -> PlayerPanAxis {
        let absX = abs(t.x)
        let absY = abs(t.y)
        guard max(absX, absY) >= commitThreshold else { return .undetermined }
        if absX >= absY * dominance { return .horizontal }
        if absY >= absX * dominance { return .vertical }
        return .undetermined
    }
}

/// When a vertical swipe may move between the timeline and the buttons above it (Sodalite#281).
///
/// A thumb that scrubs is rarely level, and a thumb on its way to a click travels too. Both used to
/// count as a swipe up, which left the timeline mid-scrub and turned the next swipe into button steps.
enum TransportSwipe {

    /// How long around a click on the pad the thumb's travel still belongs to that click.
    static let pressGrace: TimeInterval = 0.5

    /// False while a scrub waits on the timeline, where only a click leaves it, and right after an up
    /// or down click, when the thumb is moving back to the middle.
    static func stepsFocus(onTimeline: Bool, scrubOpen: Bool, sinceVerticalPress: TimeInterval?) -> Bool {
        if onTimeline && scrubOpen { return false }
        return sinceVerticalPress.map { $0 >= pressGrace } ?? true
    }

    /// Whether a down click is the end of the swipe that just brought focus down to the timeline. Taken
    /// as a second step it closed the controls.
    static func downPressWasTheSwipe(sinceSwipeToTimeline: TimeInterval?) -> Bool {
        sinceSwipeToTimeline.map { $0 < pressGrace } ?? false
    }
}

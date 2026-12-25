import SwiftUI

/// Cards slide to their new slot when a reload reorders a row, instead of jumping (Sodalite#290).
enum HomeRowMotion {
    /// Home reloads the moment a detail page or the player starts to close, and a fast server
    /// answers while that cover is still sliding away. The move waits until it is gone.
    static let coverSettle: Duration = .milliseconds(600)
    static let duration: TimeInterval = 0.45

    /// True when cards changed their slot or joined next to cards that stay. A row with nothing in
    /// common with the old one is another feed (first load, other servers) and is just painted.
    static func moves(from old: [String], to new: [String]) -> Bool {
        old != new && !Set(old).isDisjoint(with: new)
    }

    static func delay(revealedAt: ContinuousClock.Instant?, now: ContinuousClock.Instant = .now) -> TimeInterval {
        guard let revealedAt else { return 0 }
        let remaining = coverSettle - (now - revealedAt)
        return max(0, remaining / .seconds(1))
    }

    @MainActor static var systemReducesMotion: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }

    /// nil paints the row at once.
    static func animation(
        from old: [String], to new: [String],
        revealedAt: ContinuousClock.Instant?,
        reduceMotion: Bool
    ) -> Animation? {
        guard !reduceMotion, moves(from: old, to: new) else { return nil }
        return .smooth(duration: duration).delay(delay(revealedAt: revealedAt))
    }
}

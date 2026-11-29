import Foundation

/// What the player may offer to skip in one item. Every range is a span of the item's own timeline.
/// Backends fill what they know and leave the rest empty.
nonisolated struct SkipSegments: Sendable, Equatable {
    var intro: Range<Duration>?
    /// The closing credits. Jellyfin calls this segment "Outro".
    var credits: Range<Duration>?
    var recap: Range<Duration>?
    /// Every break, sorted by start: a recording has one per break.
    var commercials: [Range<Duration>] = []

    static let none = SkipSegments()
}

extension Range where Bound == Duration {
    nonisolated var startSeconds: Double { lowerBound.inSeconds }
    nonisolated var endSeconds: Double { upperBound.inSeconds }
}

extension Duration {
    nonisolated var inSeconds: Double {
        // Through whole 100 ns ticks, so a Jellyfin position comes back as Double(ticks) / 1e7 exactly.
        let parts = components
        return Double(parts.seconds * 10_000_000 + parts.attoseconds / 100_000_000_000) / 1e7
    }
}

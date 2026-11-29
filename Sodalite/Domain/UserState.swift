import Foundation

/// What one user has done with one item.
nonisolated struct UserState: Sendable, Hashable {
    var played: Bool
    var favorite: Bool
    /// The resume point. Zero when there is none.
    var position: Duration
    /// 0 to 100. For a playable item how far into it the user is; for a series, season or album the
    /// share of its children watched. nil when the server sent none.
    var playedPercentage: Double?
    var playCount: Int
    var lastPlayed: Date?
    /// The user's own 0 to 10 rating.
    var rating: Double?
    /// For a container, how many of its children are unwatched. nil when the server sent no count.
    var unplayedCount: Int? = nil
}

extension Duration {
    /// `self` as a share of `total`, through whole 100 ns ticks like `inSeconds`, so a Jellyfin
    /// ratio comes out as Double(ticks) / Double(totalTicks) exactly.
    nonisolated func ratio(to total: Duration) -> Double {
        Double(wholeHundredNanoseconds) / Double(total.wholeHundredNanoseconds)
    }

    private nonisolated var wholeHundredNanoseconds: Int64 {
        let parts = components
        return parts.seconds * 10_000_000 + parts.attoseconds / 100_000_000_000
    }
}

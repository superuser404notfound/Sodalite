import Foundation

/// What one user has done with one item.
nonisolated struct UserState: Codable, Sendable, Hashable {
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

extension UserState {
    /// What an item with no user data reads as.
    nonisolated static let none = UserState(
        played: false, favorite: false, position: .zero, playedPercentage: nil, playCount: 0,
        lastPlayed: nil, rating: nil
    )
}

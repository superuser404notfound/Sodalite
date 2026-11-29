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
    /// A stamp the server wrote without a zone reads as UTC here, close enough to order a row by.
    var lastPlayed: Date?
    /// The user's own 0 to 10 rating.
    var rating: Double?
    /// For a container, how many of its children are unwatched. nil when the server sent no count.
    var unplayedCount: Int? = nil
    /// The server wrote `lastPlayed` without a zone, so the moment it names is not known.
    var lastPlayedWithoutZone: Bool = false

    /// The last play as a moment, for anything that writes it elsewhere (Trakt, a download's
    /// manifest). nil for a zoneless stamp: those readers always dropped one, and a guessed zone
    /// could push older progress over newer.
    var lastPlayedInstant: Date? { lastPlayedWithoutZone ? nil : lastPlayed }
}

extension UserState {
    private enum CodingKeys: String, CodingKey {
        case played, favorite, position, playedPercentage, playCount, lastPlayed, rating, unplayedCount
        case lastPlayedWithoutZone
    }

    /// A field a later build dropped reads as what `none` holds.
    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            played: container.lenient(Bool.self, forKey: .played) ?? false,
            favorite: container.lenient(Bool.self, forKey: .favorite) ?? false,
            position: container.lenient(Duration.self, forKey: .position) ?? .zero,
            playedPercentage: container.lenient(Double.self, forKey: .playedPercentage),
            playCount: container.lenient(Int.self, forKey: .playCount) ?? 0,
            lastPlayed: container.lenient(Date.self, forKey: .lastPlayed),
            rating: container.lenient(Double.self, forKey: .rating),
            unplayedCount: container.lenient(Int.self, forKey: .unplayedCount),
            lastPlayedWithoutZone: container.lenient(Bool.self, forKey: .lastPlayedWithoutZone) ?? false
        )
    }

    /// What an item with no user data reads as.
    nonisolated static let none = UserState(
        played: false, favorite: false, position: .zero, playedPercentage: nil, playCount: 0,
        lastPlayed: nil, rating: nil
    )
}

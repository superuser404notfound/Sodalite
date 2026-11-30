import Foundation

/// `PUT ratings/{id}`. Silo takes whole numbers 1 to 10.
nonisolated struct SiloRatingBody: Encodable, Sendable, Equatable {
    let rating: Int
}

/// `PUT home/dismissals/next_up/{id}`. Next Up needs the series the card belongs to; for a drop
/// the series is the item itself.
nonisolated struct SiloDismissalBody: Encodable, Sendable, Equatable {
    let seriesId: String
}

/// The viewer's own writes. Every one is profile-scoped, answers 204 and can be sent twice.
nonisolated enum SiloUserStateEncoding {
    static func favoriteRequest(itemID: String, isFavorite: Bool) -> SiloRequest {
        SiloRequest(isFavorite ? .put : .delete, "favorites/\(itemID)", scope: .profile)
    }

    /// A series or season marks or unmarks every episode; unmarking also clears the resume point.
    static func watchedRequest(itemID: String, isPlayed: Bool) -> SiloRequest {
        SiloRequest(isPlayed ? .post : .delete, "watched/\(itemID)", scope: .profile)
    }

    /// The Domain's 0 to 10 rounds to Silo's whole steps, and anything above zero is at least 1.
    /// nil or zero clears the rating, since Silo has no zero.
    static func ratingRequest(itemID: String, rating: Double?) -> SiloRequest {
        guard let value = siloRating(rating) else {
            return SiloRequest(.delete, "ratings/\(itemID)", scope: .profile)
        }
        return SiloRequest(.put, "ratings/\(itemID)", body: SiloRatingBody(rating: value), scope: .profile)
    }

    static func siloRating(_ rating: Double?) -> Int? {
        guard let rating, rating.isFinite, rating > 0 else { return nil }
        return max(1, min(10, Int(rating.rounded())))
    }

    static func clearPositionRequest(itemID: String) -> SiloRequest {
        SiloRequest(.delete, "progress/\(itemID)/position", scope: .profile)
    }

    /// Dismissing a series from Next Up drops the show on Silo, Continue Watching included
    /// (`docs/architecture/dropped-shows.md`); the DELETE on the same path undoes it.
    static func dropRequest(seriesID: String, dropped: Bool) -> SiloRequest {
        dropped
            ? SiloRequest(.put, "home/dismissals/next_up/\(seriesID)", body: SiloDismissalBody(seriesId: seriesID), scope: .profile)
            : SiloRequest(.delete, "home/dismissals/next_up/\(seriesID)", scope: .profile)
    }
}

/// Sends the viewer's writes. The items service and the library service (for a drop) share it.
@MainActor
final class SiloUserStateService {
    private let client: SiloClient

    init(client: SiloClient) {
        self.client = client
    }

    func setFavorite(itemID: String, isFavorite: Bool) async throws {
        try await client.send(SiloUserStateEncoding.favoriteRequest(itemID: itemID, isFavorite: isFavorite))
    }

    func setPlayed(itemID: String, isPlayed: Bool) async throws {
        try await client.send(SiloUserStateEncoding.watchedRequest(itemID: itemID, isPlayed: isPlayed))
    }

    func setRating(itemID: String, rating: Double?) async throws {
        try await client.send(SiloUserStateEncoding.ratingRequest(itemID: itemID, rating: rating))
    }

    func clearPosition(itemID: String) async throws {
        try await client.send(SiloUserStateEncoding.clearPositionRequest(itemID: itemID))
    }

    func setSeriesDropped(seriesID: String, dropped: Bool) async throws {
        try await client.send(SiloUserStateEncoding.dropRequest(seriesID: seriesID, dropped: dropped))
    }
}

import Foundation

/// The detail behind a request row, as the lists fetched it.
enum SeerrRequestedTitle {
    case movie(SeerrMovieDetail)
    case series(SeerrTVDetail)
}

/// Asks the library about a requested title before the request lists call it "No source found": an import
/// can be in the library minutes before Seerr's next scan sees it.
struct SeerrLibraryLookup {
    let service: ItemsBackend
    let userID: String

    /// A file of the movie, or of any season the request asked for: the detail page keeps such a season on
    /// Processing, and one Processing season keeps the whole request there. Nil when the lookup failed.
    func holdsFile(of request: SeerrRequest, title: SeerrRequestedTitle) async -> Bool? {
        do {
            switch title {
            case .movie(let movie):
                let found = try await find(
                    request, tmdbID: movie.id, ids: movie.externalIds, kind: .movie, name: movie.title
                )
                // The title search carries no media sources (nil): its hit counts as present. A detail read
                // does, and an empty list there is a leftover item without a file.
                return found.map { $0.versions.map { !$0.isEmpty } ?? true } ?? false
            case .series(let show):
                guard let series = try await find(
                    request, tmdbID: show.id, ids: show.externalIds, kind: .series, name: show.name
                ) else { return false }
                return try await service.getSeasons(seriesID: series.id, userID: userID).items.contains { season in
                    guard let n = season.indexNumber, n > 0 else { return false }
                    return request.covers(season: n) && (season.childCount ?? 0) > 0
                }
            }
        } catch {
            return nil
        }
    }

    /// Seerr's own link first, else the title search verified by provider ids, as the detail page does.
    private func find(
        _ request: SeerrRequest, tmdbID: Int, ids: SeerrExternalIds?, kind: MediaKind, name: String?
    ) async throws -> MediaItem? {
        if let linkedID = request.media?.jellyfinMediaId, !linkedID.isEmpty {
            do {
                return try await service.getItemDetail(userID: userID, itemID: linkedID)
            } catch let error as APIError where error.isNotFound {
                return nil
            }
        }
        return try await service.findByProviderIDs(
            userID: userID, tmdbID: tmdbID, tvdbID: ids?.tvdbId, imdbID: ids?.imdbId,
            kinds: [kind], searchTerm: name
        )
    }
}

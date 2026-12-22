import Foundation

/// Asks the library about a requested title before the request lists call it "No source found": Radarr's
/// import can be in the library minutes before Seerr's next scan sees it.
struct SeerrLibraryLookup {
    let service: ItemsBackend
    let userID: String

    /// Nil when the lookup failed. The same reading as the detail page: Seerr's own link first, else the
    /// title search verified by provider ids, whose hits carry no media sources (nil) and count as present.
    func holdsFile(of request: SeerrRequest, movie: SeerrMovieDetail) async -> Bool? {
        do {
            let found: MediaItem?
            if let linkedID = request.media?.jellyfinMediaId, !linkedID.isEmpty {
                do {
                    found = try await service.getItemDetail(userID: userID, itemID: linkedID)
                } catch let error as APIError where error.isNotFound {
                    return false
                }
            } else {
                found = try await service.findByProviderIDs(
                    userID: userID, tmdbID: movie.id, tvdbID: nil, imdbID: movie.externalIds?.imdbId,
                    kinds: [.movie], searchTerm: movie.title
                )
            }
            return found.map { $0.versions.map { !$0.isEmpty } ?? true } ?? false
        } catch {
            return nil
        }
    }
}

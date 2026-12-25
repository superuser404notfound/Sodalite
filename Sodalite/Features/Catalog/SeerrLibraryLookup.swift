import Foundation

/// The detail behind a request, as Seerr returned it.
enum SeerrRequestedTitle {
    case movie(SeerrMovieDetail)
    case series(SeerrTVDetail)
}

/// Finds a requested title in the library, for the request lists and the detail page: an import can be
/// there minutes before Seerr's next scan sees it.
struct SeerrLibraryLookup {
    let service: ItemsBackend
    let userID: String
    /// `UserProfile.seesWholeLibrary`: only then does a 404 prove an item is gone.
    let seesWholeLibrary: Bool

    enum Match {
        case found(MediaItem)
        /// Seerr's link is dead: proven deleted.
        case gone
        /// The title search knows no such title.
        case noMatch
        /// Seerr's link answers 404 to a restricted profile: gone, or only out of its reach.
        case hidden
    }

    /// Seerr's own `jellyfinMediaId` first, an exact link written by its scan. Without one (Overseerr, or an
    /// unmatched title), the title search verified by provider ids.
    func find(_ title: SeerrRequestedTitle, linkedID: String?) async throws -> Match {
        if let linkedID, !linkedID.isEmpty {
            do {
                return .found(try await service.getItemDetail(userID: userID, itemID: linkedID))
            } catch let error as APIError where error.isNotFound {
                return seesWholeLibrary ? .gone : .hidden
            }
        }
        let (tmdbID, ids, kind, names) = switch title {
        case .movie(let movie): (movie.id, movie.externalIds, MediaKind.movie, [movie.title, movie.originalTitle])
        case .series(let show): (show.id, show.externalIds, MediaKind.series, [show.name, show.originalName])
        }
        // The library may keep its titles in another language than Seerr answers in.
        var searched: Set<String> = []
        for case let name? in names where searched.insert(name).inserted {
            if let item = try await service.findByProviderIDs(
                userID: userID, tmdbID: tmdbID, tvdbID: ids?.tvdbId, imdbID: ids?.imdbId, kinds: [kind], searchTerm: name
            ) { return .found(item) }
        }
        return .noMatch
    }

    /// Whether each listed season holds episode files. Jellyfin and Silo count a season's episodes in
    /// `childCount`, Plex in `recursiveItemCount`.
    func seasonsWithFiles(seriesID: String) async throws -> [Int: Bool] {
        var hasFiles: [Int: Bool] = [:]
        for season in try await service.getSeasons(seriesID: seriesID, userID: userID).items {
            if let n = season.indexNumber { hasFiles[n] = (season.childCount ?? season.recursiveItemCount ?? 0) > 0 }
        }
        return hasFiles
    }

    /// The title search carries no media sources (nil), so its hit counts as a file. A detail read does, and
    /// an empty list there is a leftover item.
    static func holdsFile(_ movie: MediaItem) -> Bool {
        movie.versions.map { !$0.isEmpty } ?? true
    }

    /// A file of the movie, or of any season the request asked for. Nil when the library gave no answer.
    func holdsFile(of request: SeerrRequest, title: SeerrRequestedTitle) async -> Bool? {
        do {
            switch try await find(title, linkedID: request.media?.jellyfinMediaId) {
            case .gone: return false
            // A restricted profile also misses what it may not see.
            case .noMatch: return seesWholeLibrary ? false : nil
            case .hidden: return nil
            case .found(let item):
                guard case .series = title else { return Self.holdsFile(item) }
                return try await seasonsWithFiles(seriesID: item.id).contains { n, hasFiles in
                    n > 0 && hasFiles && request.covers(season: n)
                }
            }
        } catch {
            return nil
        }
    }
}

import Foundation

/// When each title was last read with queue entries. Shared by the request lists and the detail page, so a
/// page opened right after a download finished knows the queue has only just emptied.
@MainActor
final class SeerrQueueSightings {
    static let shared = SeerrQueueSightings()

    private var movies: [Int: Date] = [:]
    private var seasons: [Int: [Int: Date]] = [:]

    func noteMovie(_ tmdbID: Int, at now: Date = .now) {
        movies[tmdbID] = now
    }

    func note(seasons numbers: [Int], ofSeries tmdbID: Int, at now: Date = .now) {
        for n in numbers { seasons[tmdbID, default: [:]][n] = now }
    }

    func movie(_ tmdbID: Int) -> Date? { movies[tmdbID] }

    func seasons(ofSeries tmdbID: Int) -> [Int: Date] { seasons[tmdbID] ?? [:] }

    func note(_ request: SeerrRequest, at now: Date) {
        guard let tmdbID = request.media?.tmdbId else { return }
        switch request.type {
        case .movie: noteMovie(tmdbID, at: now)
        case .tv: note(seasons: (request.seasons ?? []).map(\.seasonNumber), ofSeries: tmdbID, at: now)
        case .person, .unknown: break
        }
    }

    /// For a series, the latest sighting of any season the request asked for.
    func lastSeen(_ request: SeerrRequest) -> Date? {
        guard let tmdbID = request.media?.tmdbId else { return nil }
        switch request.type {
        case .movie: return movie(tmdbID)
        case .tv:
            let seen = seasons(ofSeries: tmdbID)
            return (request.seasons ?? []).compactMap { seen[$0.seasonNumber] }.max()
        case .person, .unknown: return nil
        }
    }
}

import Foundation

@Observable
@MainActor
final class WatchStatsViewModel {
    var stats: WatchStats?
    var errorMessage: String?
    /// Items summed so far during the scan, surfaced as live progress.
    var progressCount = 0

    let imageService: ArtworkService

    private let libraryService: LibraryBackend
    private let userID: String

    private let pageSize = 500
    private let scanCap = 20_000

    init(
        libraryService: LibraryBackend,
        imageService: ArtworkService,
        userID: String
    ) {
        self.libraryService = libraryService
        self.imageService = imageService
        self.userID = userID
    }

    func loadStats() async {
        errorMessage = nil
        progressCount = 0
        do {
            async let playedMovies = count(types: [.movie], playedOnly: true)
            async let totalMovies = count(types: [.movie], playedOnly: false)
            async let playedEpisodes = count(types: [.episode], playedOnly: true)
            async let totalEpisodes = count(types: [.episode], playedOnly: false)
            async let rewatched = fetchRail(sort: [.playCount], rewatchedOnly: true)
            async let recent = fetchRail(sort: [.datePlayed], rewatchedOnly: false)

            let scan = try await runScan()

            stats = WatchStats(
                moviesWatched: try await playedMovies,
                totalMovies: try await totalMovies,
                episodesWatched: try await playedEpisodes,
                totalEpisodes: try await totalEpisodes,
                seriesStarted: scan.distinctSeries,
                estimatedSeconds: scan.seconds,
                topGenres: scan.topGenres,
                mostRewatched: try await rewatched,
                recentlyWatched: try await recent,
                scannedItemCount: scan.count,
                scanCapped: scan.capped
            )
        } catch is CancellationError {
            // View went away mid-load; leave state as-is.
        } catch {
            errorMessage = String(localized: "stats.error.generic", defaultValue: "Couldn't load your stats.")
        }
    }

    // MARK: - Cheap count

    private func count(types: [MediaKind], playedOnly: Bool) async throws -> Int {
        var q = MediaQuery(fields: .minimal)  // no per-item payload needed for a count
        q.kinds = types
        q.page = .offset(start: nil, limit: 0)
        if playedOnly { q.states = [.played] }
        let resp = try await libraryService.getItems(userID: userID, query: q)
        return resp.total ?? resp.items.count
    }

    // MARK: - Rails

    private func fetchRail(sort: [ItemSortKey], rewatchedOnly: Bool) async throws -> [MediaItem] {
        var q = MediaQuery(fields: .row)
        q.kinds = [.movie, .episode]
        q.states = [.played]
        q.sort = sort
        q.direction = .descending
        q.page = .first(12)
        let resp = try await libraryService.getItems(userID: userID, query: q)
        if rewatchedOnly {
            // Genuine rewatches only, so the rail isn't just "everything watched".
            return resp.items.filter { ($0.userState?.playCount ?? 0) > 1 }
        }
        return resp.items
    }

    // MARK: - Heavy scan

    private struct ScanResult {
        var seconds: Int64
        var topGenres: [GenreCount]
        var distinctSeries: Int
        var count: Int
        var capped: Bool
    }

    private func runScan() async throws -> ScanResult {
        var seconds: Int64 = 0
        var genreCounts: [String: Int] = [:]
        var seriesIDs = Set<String>()
        var start = 0
        var capped = false
        // A server without offsets (Silo) hands out the next page's cursor instead.
        let byCursor = !libraryService.pagesByOffset
        var cursor: String?

        while true {
            var q = MediaQuery(fields: ItemFields.minimal.adding(.genres))  // runtime / seriesId / userData ride along free
            q.kinds = [.movie, .episode]
            q.states = [.played]
            q.sort = [.datePlayed]
            q.direction = .descending
            q.page = byCursor ? .cursor(cursor, limit: pageSize) : .offset(start: start, limit: pageSize)
            let resp = try await libraryService.getItems(userID: userID, query: q)
            if resp.items.isEmpty { break }

            for item in resp.items {
                let plays = Int64(max(item.userState?.playCount ?? 1, 1))
                if let runtime = item.runtime {
                    seconds += runtime.components.seconds * plays
                }
                if let genres = item.genres {
                    for g in genres { genreCounts[g, default: 0] += 1 }
                }
                if item.kind == .episode, let sid = item.seriesId {
                    seriesIDs.insert(sid)
                }
            }

            start += resp.items.count
            progressCount = start

            if start >= scanCap { capped = true; break }
            if let total = resp.total, start >= total { break }
            if byCursor {
                guard let next = resp.nextCursor else { break }
                cursor = next
            } else if resp.items.count < pageSize {
                break
            }
        }

        let top = genreCounts
            .sorted { $0.value > $1.value }
            .prefix(5)
            .map { GenreCount(name: $0.key, count: $0.value) }

        return ScanResult(
            seconds: seconds,
            topGenres: Array(top),
            distinctSeries: seriesIDs.count,
            count: start,
            capped: capped
        )
    }
}

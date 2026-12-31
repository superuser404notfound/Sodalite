import Foundation

/// Combines one Home row fetched from several servers into the row a combined Home shows
/// (Sodalite#85). Pure: lists in, list out. `lists` arrive in source priority order, active first.
nonisolated enum HomeMerger {
    enum Order: Equatable {
        case lastPlayedDescending, roundRobin, resumeThenRoundRobin, addedDescending
        case premiereDescending, premiereAscending, ratingDescending, sortNameAscending, episodeOrder
    }

    static func order(for type: HomeRowType, mergedContinueWatching: Bool) -> Order {
        switch type {
        case .continueWatching: mergedContinueWatching ? .resumeThenRoundRobin : .lastPlayedDescending
        case .latestMovies, .recentlyAdded: .addedDescending
        case .recentlyReleasedMovies: .premiereDescending
        case .upcoming: .premiereAscending
        case .topRatedMovies, .topRatedShows: .ratingDescending
        case .allMovies, .allSeries, .favorites, .favoriteMovies, .favoriteShows, .collections, .playlists:
            .sortNameAscending
        case .favoriteEpisodes: .episodeOrder
        // Folded rows carry the series' own dates, so a date sort would invent an order.
        case .nextUp, .latestShows, .recentlyReleasedShows, .libraryLatest, .serverSection,
             .myMedia, .genres, .discoverProviders, .traktWatchlist, .traktLists: .roundRobin
        }
    }

    /// The row's own query limit, so a merged row is as long as a single-server one can be.
    static func limit(for type: HomeRowType, mergedContinueWatching: Bool) -> Int {
        switch type {
        case .continueWatching: mergedContinueWatching ? 32 : 16
        case .nextUp, .upcoming, .latestMovies, .latestShows, .recentlyReleasedShows, .libraryLatest, .serverSection: 16
        case .recentlyReleasedMovies, .recentlyAdded, .topRatedMovies, .topRatedShows: 20
        case .allMovies, .allSeries, .favorites, .favoriteEpisodes, .favoriteMovies, .favoriteShows,
             .collections, .playlists: 30
        case .myMedia, .genres, .discoverProviders, .traktWatchlist, .traktLists: 30
        }
    }

    static func dedupes(_ type: HomeRowType) -> Bool {
        type != .collections && type != .playlists
    }

    /// Same title on two servers: type plus the first provider id it carries.
    static func dedupeKey(_ item: MediaItem) -> String? {
        let ids = item.externalIDs
        for provider in ["Tmdb", "Imdb", "Tvdb"] {
            if let value = ids.value(forProviderIgnoringCase: provider),
               !value.isEmpty {
                return "\(item.kind):\(provider.lowercased()):\(value)"
            }
        }
        return nil
    }

    /// One server's resume list with one tile per title. Jellyfin keys a movie's user data by its
    /// provider ids, so a Theatrical and an Extended Cut kept as two items share one position and
    /// Items/Resume returns both. The list is newest first, so the first copy stays.
    static func oneTilePerTitle(_ items: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return items.filter { item in
            guard let key = dedupeKey(item) else { return true }
            return seen.insert(key).inserted
        }
    }

    /// `limit` overrides the row's own, for a grid that merges a whole list.
    static func merge(_ lists: [[MediaItem]], type: HomeRowType, mergedContinueWatching: Bool, limit: Int? = nil) -> [MediaItem] {
        guard lists.count > 1 else { return lists.first ?? [] }
        let limit = limit ?? Self.limit(for: type, mergedContinueWatching: mergedContinueWatching)
        let order = order(for: type, mergedContinueWatching: mergedContinueWatching)
        let ordered = arrange(lists, order: order)
        let result = dedupes(type) ? deduplicate(ordered, newestWins: order == .lastPlayedDescending) : ordered
        return Array(result.map(\.item).prefix(limit))
    }

    /// Search results of several servers, best match of each first. No shared score exists to sort
    /// by, and a title sort would bury the title that was searched for.
    static func mergeByRank(_ lists: [[MediaItem]], limit: Int) -> [MediaItem] {
        Array(deduplicate(arrange(lists, order: .roundRobin), newestWins: false).map(\.item).prefix(limit))
    }

    /// One row from every server's copy of it, and whether titles stay behind it (Sodalite#258): one
    /// server had more than it sent, or the merge cut the joined list to the row's length.
    static func mergeRows(_ rows: [HomeRowData], type: HomeRowType, mergedContinueWatching: Bool) -> (items: [MediaItem], hasMore: Bool) {
        let joined = merge(rows.map(\.items), type: type, mergedContinueWatching: mergedContinueWatching, limit: .max)
        let items = rows.count > 1 ? Array(joined.prefix(limit(for: type, mergedContinueWatching: mergedContinueWatching))) : joined
        return (items, rows.contains(where: \.hasMore) || joined.count > items.count)
    }

    private struct Entry {
        let item: MediaItem
        let source: Int
        let position: Int
    }

    private static func arrange(_ lists: [[MediaItem]], order: Order) -> [Entry] {
        let entries = lists.enumerated().flatMap { source, list in
            list.enumerated().map { Entry(item: $1, source: source, position: $0) }
        }
        switch order {
        case .roundRobin:
            return roundRobin(entries)
        case .resumeThenRoundRobin:
            let resume = entries.filter { ($0.item.userState?.position ?? .zero) > .zero }
            let rest = entries.filter { ($0.item.userState?.position ?? .zero) <= .zero }
            return stableSort(resume) { descending($0.item.userState?.lastPlayed, $1.item.userState?.lastPlayed) }
                + roundRobin(rest)
        case .lastPlayedDescending:
            return stableSort(entries) { descending($0.item.userState?.lastPlayed, $1.item.userState?.lastPlayed) }
        case .addedDescending:
            return stableSort(entries) { descending($0.item.added, $1.item.added) }
        case .premiereDescending:
            return stableSort(entries) { premiere($0.item, $1.item, ascending: false) }
        case .premiereAscending:
            return stableSort(entries) { premiere($0.item, $1.item, ascending: true) }
        case .ratingDescending:
            return stableSort(entries) {
                switch ($0.item.communityRating, $1.item.communityRating) {
                case let (l?, r?): l == r ? nil : l > r
                case (.some, .none): true
                case (.none, .some): false
                case (.none, .none): nil
                }
            }
        case .sortNameAscending:
            return stableSort(entries) { lhs, rhs in
                let result = (lhs.item.sortName ?? lhs.item.name).localizedStandardCompare(rhs.item.sortName ?? rhs.item.name)
                return result == .orderedSame ? nil : result == .orderedAscending
            }
        case .episodeOrder:
            return stableSort(entries) { lhs, rhs in
                let l = (lhs.item.seriesName ?? "", lhs.item.parentIndexNumber ?? 0, lhs.item.indexNumber ?? 0)
                let r = (rhs.item.seriesName ?? "", rhs.item.parentIndexNumber ?? 0, rhs.item.indexNumber ?? 0)
                let byName = l.0.localizedStandardCompare(r.0)
                if byName != .orderedSame { return byName == .orderedAscending }
                if l.1 != r.1 { return l.1 < r.1 }
                if l.2 != r.2 { return l.2 < r.2 }
                return nil
            }
        }
    }

    private static func roundRobin(_ entries: [Entry]) -> [Entry] {
        entries.sorted { ($0.position, $0.source) < ($1.position, $1.source) }
    }

    /// `before` answers nil for a tie, which falls back to source then position, so equal keys keep
    /// the active server first and each server's own order.
    private static func stableSort(_ entries: [Entry], before: (Entry, Entry) -> Bool?) -> [Entry] {
        entries.sorted { lhs, rhs in
            if let decided = before(lhs, rhs) { return decided }
            return (lhs.source, lhs.position) < (rhs.source, rhs.position)
        }
    }

    /// Newest first, nil last. Dates compare as instants, so two servers that write a different
    /// number of fractional digits still interleave in time order.
    private static func descending<T: Comparable>(_ lhs: T?, _ rhs: T?) -> Bool? {
        switch (lhs, rhs) {
        case let (l?, r?): l == r ? nil : l > r
        case (.some, .none): true
        case (.none, .some): false
        case (.none, .none): nil
        }
    }

    /// By the written day first, then by the instant within it. A bare day (a Seerr card's air date)
    /// is the start of its day, so it leads that day's timed stamps going up and trails them going
    /// down, the place it had when these compared as text. Undated still last.
    private static func premiere(_ lhs: MediaItem, _ rhs: MediaItem, ascending: Bool) -> Bool? {
        func day(_ item: MediaItem) -> [Int]? {
            item.premiereDay.map { [$0.year ?? 0, $0.month ?? 0, $0.day ?? 0] }
        }
        switch (day(lhs), day(rhs)) {
        case let (l?, r?):
            if l != r { return ascending ? l.lexicographicallyPrecedes(r) : r.lexicographicallyPrecedes(l) }
            switch (lhs.premiere, rhs.premiere) {
            case let (l?, r?): return l == r ? nil : (ascending ? l < r : l > r)
            case (.none, .some): return ascending
            case (.some, .none): return !ascending
            case (.none, .none): return nil
            }
        case (.some, .none): return true
        case (.none, .some): return false
        case (.none, .none): return nil
        }
    }

    /// One tile per title, at the rank of its first appearance. The copy shown is the one with
    /// progress, else the highest-priority server's; in a last-played timeline the newest wins.
    private static func deduplicate(_ entries: [Entry], newestWins: Bool) -> [Entry] {
        var winners: [String: Entry] = [:]
        for entry in entries {
            guard let key = dedupeKey(entry.item) else { continue }
            guard let current = winners[key] else { winners[key] = entry; continue }
            if newestWins { continue }
            let hasProgress = { (e: Entry) in (e.item.userState?.position ?? .zero) > .zero }
            if hasProgress(entry) != hasProgress(current) {
                if hasProgress(entry) { winners[key] = entry }
            } else if entry.source < current.source {
                winners[key] = entry
            }
        }
        var emitted = Set<String>()
        return entries.compactMap { entry in
            guard let key = dedupeKey(entry.item) else { return entry }
            guard emitted.insert(key).inserted else { return nil }
            return winners[key]
        }
    }
}

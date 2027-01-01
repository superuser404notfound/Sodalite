import SwiftUI

/// How a collection page lays out its members, and which of them it shows.
enum CollectionMembers {
    enum Filter: String, CaseIterable, Identifiable {
        case all, movies, shows

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .all: "library.filter.all"
            case .movies: "detail.collection.filter.movies"
            case .shows: "detail.collection.filter.shows"
            }
        }

        func admits(_ item: MediaItem) -> Bool {
            switch self {
            case .all: true
            case .movies: item.kind == .movie
            case .shows: item.kind == .series
            }
        }
    }

    /// Above this many members the list's overview rows cost more scrolling than they tell.
    static let listLimit = 12

    /// The list reads well for a franchise of a few films. A long collection, one holding further
    /// collections, or one whose covers are not posters is a shelf to browse, so it gets a grid.
    static func usesGrid(_ items: [MediaItem]) -> Bool {
        items.count > listLimit
            || items.contains { $0.kind == .boxSet }
            || gridSections(items, filter: .all).contains { $0.style != .poster }
    }

    /// Columns an adaptive grid would lay out: as many `minimum`-wide columns as fit with `spacing`
    /// between them, at least one.
    static func columnCount(width: CGFloat, minimum: CGFloat, spacing: CGFloat) -> Int {
        guard width > 0, minimum > 0 else { return 1 }
        return max(1, Int(((width + spacing) / (minimum + spacing)).rounded(.down)))
    }

    /// What one of those columns is wide; nil before the grid is measured.
    static func columnWidth(width: CGFloat, columns: Int, spacing: CGFloat) -> CGFloat? {
        guard width > 0, columns > 0 else { return nil }
        return ((width - CGFloat(columns - 1) * spacing) / CGFloat(columns)).rounded(.down)
    }

    /// The first row, built eagerly so focus can reach it below the fold, and the lazy rest.
    static func firstRowSplit(_ items: [MediaItem], columns: Int) -> (head: [MediaItem], tail: [MediaItem]) {
        let count = min(max(columns, 1), items.count)
        return (Array(items.prefix(count)), Array(items.dropFirst(count)))
    }

    /// The Movies / Shows filter only where there is something to tell apart.
    static func offersFilter(_ items: [MediaItem]) -> Bool {
        items.contains { $0.kind == .movie } && items.contains { $0.kind == .series }
    }

    static func visible(_ items: [MediaItem], filter: Filter) -> [MediaItem] {
        offersFilter(items) ? items.filter(filter.admits) : items
    }

    /// One block of the grid, drawn in a single card shape.
    struct GridSection: Identifiable {
        let id: String
        let title: LocalizedStringKey?
        let items: [MediaItem]
        let style: MediaCardStyle
    }

    /// A server can give films and shows different covers (posters for one, landscape for the
    /// other). One shape for a mixed "All" would crop half of them, and it would flip whenever a
    /// later page shifted the majority, so each kind keeps its own shape and, where the shapes
    /// differ, its own block. Where they agree the grid stays one block in server order.
    static func gridSections(_ items: [MediaItem], filter: Filter) -> [GridSection] {
        let shown = visible(items, filter: filter)
        let single = [GridSection(id: "all", title: nil, items: shown,
                                  style: ArtworkShape.style(for: shown, default: .poster))]
        guard filter == .all, offersFilter(items) else { return single }

        let movies = items.filter { $0.kind == .movie }
        let shows = items.filter { $0.kind == .series }
        let rest = items.filter { $0.kind != .movie && $0.kind != .series }
        let groups: [GridSection] = [
            GridSection(id: "other", title: nil, items: rest,
                        style: ArtworkShape.style(for: rest, default: .poster)),
            GridSection(id: "movies", title: Filter.movies.title, items: movies,
                        style: ArtworkShape.style(for: movies, default: .poster)),
            GridSection(id: "shows", title: Filter.shows.title, items: shows,
                        style: ArtworkShape.style(for: shows, default: .poster)),
        ].filter { !$0.items.isEmpty }

        return Set(groups.map(\.style)).count > 1 ? groups : single
    }

    /// Pages until a short one: a server that cannot count ahead reports a guessed total, so the
    /// page size, not `TotalRecordCount`, says when the list is done.
    static let pageSize = 50
    static let memberCap = 600

    static func isLastPage(received: Int, loaded: Int) -> Bool {
        received < pageSize || loaded >= memberCap
    }

    /// The members of a collection in the order the server gives them. No sort key: Jellyfin and
    /// Emby then follow the collection's own display order (release date unless someone changed it),
    /// Plex its collection order. A sort of ours would shuffle a list an addon or the admin curated.
    ///
    /// Not recursive. Asked recursively, Jellyfin 12 follows a linked show down to its seasons and
    /// episodes and lists each of them as a member, so a collection of shows read as loose episodes
    /// (Sodalite#266). Flat, it answers the linked items themselves, as jellyfin-web asks for them.
    ///
    /// The detail field set on purpose: Play and Shuffle queue these members verbatim, and the player
    /// reads chapters, trickplay and media sources off the queue entry with no re-fetch (Sodalite#68).
    static func query(collectionID: String) -> MediaQuery {
        var query = MediaQuery(
            parent: collectionID,
            page: .first(pageSize),
            fields: .detail
        )
        query.recursive = false
        return query
    }

    /// What Play and Shuffle queue when the collection holds a show: every film and episode below it.
    /// Sorted by release, because Jellyfin applies the display order to the members only and answers
    /// this one in no useful order; `CollectionPlaybackQueue.arranged` brings it in line with the page.
    /// Recursive on purpose, the one query here that wants to follow a show down to its episodes.
    static func playbackQuery(collectionID: String) -> MediaQuery {
        var query = query(collectionID: collectionID)
        query.sort = [.premiereDate, .productionYear, .title]
        query.direction = .ascending
        query.kinds = [.movie, .episode]
        query.isMissing = false
        query.recursive = true
        return query
    }
}

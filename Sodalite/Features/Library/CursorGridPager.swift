import Foundation

/// How a library grid fetches its titles.
enum LibraryGridPaging: Equatable {
    /// Fixed slots, a page fetched where it is looked at (Sodalite#86). Needs offsets.
    case sparse
    /// Forward only, one page after the other, for a server that hands out a cursor instead of
    /// offsets. No jumps, so no alphabet rail.
    case cursor
    /// The whole list in memory: combined servers, smart-provider tiles, a grid without a page size.
    case list

    static func mode(
        sources: [HomeSource]?, smartProviderID: Int?, query: MediaQuery, capabilities: BackendCapabilities
    ) -> LibraryGridPaging {
        guard pagesOneServer(sources: sources, smartProviderID: smartProviderID, query: query) else { return .list }
        return capabilities.offsetPaging ? .sparse : .cursor
    }

    /// One server's list with a page size, which is every grid that does not hold its titles in memory.
    static func pagesOneServer(sources: [HomeSource]?, smartProviderID: Int?, query: MediaQuery) -> Bool {
        (sources?.count ?? 0) <= 1 && smartProviderID == nil && query.page.limit != nil
    }

    /// The sparse grid jumps by asking the server how many titles come before a letter, so it
    /// needs that count. The in-memory grids find the letter among what they hold.
    static func showsRail(
        mode: LibraryGridPaging, capabilities: BackendCapabilities, sortKey: LibrarySortKey, total: Int
    ) -> Bool {
        switch mode {
        case .cursor: false
        case .sparse: capabilities.letterIndex && AlphabetIndex.showsRail(sortKey: sortKey, total: total)
        case .list: AlphabetIndex.showsRail(sortKey: sortKey, total: total)
        }
    }
}

/// One server's grid, read forward by cursor.
@MainActor
final class CursorGridPager {
    private let library: JellyfinLibraryServiceProtocol
    private let userID: String
    private let query: MediaQuery
    private var cursor: String?
    private(set) var hasMore = true

    init(library: JellyfinLibraryServiceProtocol, userID: String, query: MediaQuery) {
        self.library = library
        self.userID = userID
        self.query = query
    }

    /// The next page, empty once the list ended. A throw leaves the cursor where it was, so the
    /// same page is asked for again.
    func nextPage() async throws -> [MediaItem] {
        guard hasMore else { return [] }
        var request = query
        request.page = .cursor(cursor, limit: query.page.limit)
        let page = try await library.getItems(userID: userID, query: request)
        cursor = page.nextCursor
        hasMore = page.nextCursor != nil && !page.items.isEmpty
        return page.items
    }

    /// The next page that still shows something after `filter`. A page the filter empties
    /// completely would otherwise end the grid, because nothing new reaches the bottom row that
    /// asks for the next one.
    func nextVisiblePage(filter: ([MediaItem]) -> [MediaItem]) async throws -> [MediaItem] {
        var visible = filter(try await nextPage())
        while visible.isEmpty, hasMore {
            visible = filter(try await nextPage())
        }
        return visible
    }
}

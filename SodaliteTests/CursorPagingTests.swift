import Foundation
import Testing
@testable import Sodalite

/// A backend without offsets pages the library grid forward by cursor; Jellyfin and Emby keep the
/// sparse grid and the alphabet rail.
@MainActor
struct CursorPagingTests {
    /// Serves three pages linked by cursor and refuses to answer an offset.
    final class CursorLibrary: LibraryBackend, @unchecked Sendable {
        var requests: [PageRequest] = []
        var pagesByOffset: Bool { false }
        private let pages: [String: (ids: [String], next: String?)] = [
            "": (["a", "b"], "p2"),
            "p2": (["c", "d"], "p3"),
            "p3": (["e"], nil)
        ]

        func getItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
            requests.append(query.page)
            guard case .cursor(let cursor, _) = query.page, let page = pages[cursor ?? ""] else {
                throw URLError(.badURL)
            }
            let items = try page.ids.map { try jellyfinItem(#"{"Id":"\#($0)","Name":"\#($0)","Type":"Movie"}"#) }
            return Page(items: items, total: nil, nextCursor: page.next)
        }
        func getLibraries(userID: String) async throws -> [MediaLibrary] { [] }
        func getLatestMedia(userID: String, parentID: String?, kinds: [MediaKind]?, limit: Int) async throws -> [MediaItem] { [] }
        func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> Page<MediaItem> { Page(items: [], total: 0) }
        func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> Page<MediaItem> { Page(items: [], total: 0) }
        func getGenres(userID: String) async throws -> [NamedItem] { [] }
    }

    final class CursorBackend: MediaBackend {
        private let inner = JellyfinBackend(client: JellyfinClient(httpClient: HTTPClient()))
        let cursorLibrary = CursorLibrary()

        var kind: BackendKind { inner.kind }
        var connection: any BackendConnection { inner.connection }
        var capabilities: BackendCapabilities {
            var caps = inner.capabilities
            caps.offsetPaging = false
            caps.letterIndex = false
            return caps
        }
        var library: LibraryBackend { cursorLibrary }
        var items: ItemsBackend { inner.items }
        var playback: MediaPlaybackBackend { inner.playback }
        var liveTV: LiveTVBackend? { nil }
        var music: MusicBackend? { nil }
        var auth: AuthBackend { inner.auth }
        var themeSongs: ThemeSongBackend? { nil }
        var baseURL: URL? { nil }
        func imageAuthorization() -> ImageAuthorization? { nil }
        func artworkURL(_ ref: ArtworkRef, maxWidth: Int?, maxHeight: Int?) -> URL? { nil }
        func playerArtworkURL(_ ref: ArtworkRef, maxWidth: Int, quality: Int, allowsTagless: Bool) -> URL? { nil }
    }

    private let gridQuery = MediaQuery(parent: "lib", kinds: [.movie], page: .first(2), fields: .row)

    @Test func gridPagesForwardByCursorWithoutOffsets() async throws {
        let backend = CursorBackend()
        let mode = LibraryGridPaging.mode(
            sources: nil, smartProviderID: nil, query: gridQuery, capabilities: backend.capabilities)
        #expect(mode == .cursor)

        let pager = CursorGridPager(library: backend.library, userID: "u", query: gridQuery)
        var loaded: [MediaItem] = []
        var rounds = 0
        while pager.hasMore, rounds < 10 {
            loaded += try await pager.nextPage()
            rounds += 1
        }
        #expect(loaded.map(\.id) == ["a", "b", "c", "d", "e"])
        #expect(backend.cursorLibrary.requests == [.cursor(nil, limit: 2), .cursor("p2", limit: 2), .cursor("p3", limit: 2)])
        #expect(!pager.hasMore)
        #expect(!LibraryGridPaging.showsRail(mode: mode, capabilities: backend.capabilities, sortKey: .title, total: loaded.count))
    }

    @Test func aPageTheFilterEmptiesDoesNotEndTheGrid() async throws {
        let backend = CursorBackend()
        let pager = CursorGridPager(library: backend.library, userID: "u", query: gridQuery)
        let hidesFirstTwoPages: ([MediaItem]) -> [MediaItem] = { $0.filter { $0.id == "e" } }
        let visible = try await pager.nextVisiblePage(filter: hidesFirstTwoPages)
        #expect(visible.map(\.id) == ["e"])
        #expect(backend.cursorLibrary.requests.count == 3)
        #expect(!pager.hasMore)
    }

    @Test func aFilteredPagerStopsAtTheEndOfTheList() async throws {
        let backend = CursorBackend()
        let pager = CursorGridPager(library: backend.library, userID: "u", query: gridQuery)
        let visible = try await pager.nextVisiblePage(filter: { _ in [] })
        #expect(visible.isEmpty)
        #expect(backend.cursorLibrary.requests.count == 3)
        #expect(!pager.hasMore)
    }

    /// A combined grid with a server that has no offsets (Silo in a Combine pair) follows that
    /// server's cursor instead of sending it a start index.
    @Test func mergedGridFollowsTheCursorOfAServerWithoutOffsets() async {
        let library = CursorLibrary()
        let source = HomeSource(serverID: "silo", serverName: "Silo", userID: "u", libraryService: library,
                                isActive: true)
        let pager = MergedPager(sources: MergedPager.sources(from: [source], query: gridQuery),
                                sort: .default, pageSize: 2)
        var loaded: [MediaItem] = []
        var rounds = 0
        while pager.hasMore, rounds < 10 {
            loaded += await pager.nextPage()
            rounds += 1
        }
        #expect(loaded.map(\.id) == ["a", "b", "c", "d", "e"])
        #expect(library.requests == [.cursor(nil, limit: 2), .cursor("p2", limit: 2), .cursor("p3", limit: 2)])
        #expect(pager.failedServerIDs.isEmpty)
    }

    /// The first page answers slowly, so a second request can arrive before its cursor did.
    final class SlowFirstPage: LibraryBackend, @unchecked Sendable {
        let inner = CursorLibrary()
        var pagesByOffset: Bool { false }
        func getItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
            if case .cursor(nil, _) = query.page { try await Task.sleep(for: .milliseconds(300)) }
            return try await inner.getItems(userID: userID, query: query)
        }
        func getLibraries(userID: String) async throws -> [MediaLibrary] { [] }
        func getLatestMedia(userID: String, parentID: String?, kinds: [MediaKind]?, limit: Int) async throws -> [MediaItem] { [] }
        func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> Page<MediaItem> { Page(items: [], total: 0) }
        func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> Page<MediaItem> { Page(items: [], total: 0) }
        func getGenres(userID: String) async throws -> [NamedItem] { [] }
    }

    private func cursorFetch(_ library: LibraryBackend) throws -> MergedPager.Fetch {
        let source = HomeSource(serverID: "silo", serverName: "Silo", userID: "u", libraryService: library, isActive: true)
        return try #require(MergedPager.sources(from: [source], query: gridQuery).first).fetch
    }

    /// A start asked twice (a retry, a reload) answers the same page both times (final review F7).
    @Test func cursorSourceAnswersARepeatedStartWithTheSamePage() async throws {
        let library = CursorLibrary()
        let fetch = try cursorFetch(library)
        _ = try await fetch(0, 2)
        let first = try await fetch(2, 2)
        let again = try await fetch(2, 2)
        #expect(first.items.map(\.id) == ["c", "d"])
        #expect(again.items.map(\.id) == ["c", "d"])
        #expect(library.requests == [.cursor(nil, limit: 2), .cursor("p2", limit: 2), .cursor("p2", limit: 2)])
        _ = try await fetch(4, 2)
        #expect(try await fetch(5, 2).items.isEmpty, "past the last page")
    }

    /// A start no landed page led to is refused, not answered with whatever cursor came last or
    /// with an empty page that reads as the end.
    @Test func cursorSourceRefusesAStartAskedBeforeItsCursorArrived() async throws {
        let library = SlowFirstPage()
        let fetch = try cursorFetch(library)
        async let first = fetch(0, 2)
        try await Task.sleep(for: .milliseconds(50))
        await #expect(throws: (any Error).self) { try await fetch(2, 2) }
        #expect(try await first.items.map(\.id) == ["a", "b"])
        #expect(library.inner.requests == [.cursor(nil, limit: 2)])
    }

    @Test func jellyfinGridStillUsesSparseMode() {
        for kind in [ServerKind.jellyfin, .emby] {
            let caps = JellyfinCapabilities.for(kind)
            #expect(caps.offsetPaging)
            #expect(caps.letterIndex)
            let mode = LibraryGridPaging.mode(sources: nil, smartProviderID: nil, query: gridQuery, capabilities: caps)
            #expect(mode == .sparse)
            #expect(LibraryGridPaging.showsRail(mode: mode, capabilities: caps, sortKey: .title, total: 5))
            #expect(!LibraryGridPaging.showsRail(mode: mode, capabilities: caps, sortKey: .dateAdded, total: 5))
            // A smart-provider tile and a grid without a page size keep the in-memory path, as before.
            #expect(LibraryGridPaging.mode(sources: nil, smartProviderID: 8, query: gridQuery, capabilities: caps) == .list)
            var unpaged = gridQuery
            unpaged.page = .unbounded
            #expect(LibraryGridPaging.mode(sources: nil, smartProviderID: nil, query: unpaged, capabilities: caps) == .list)
        }
    }
}

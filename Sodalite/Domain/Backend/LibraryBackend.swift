import Foundation

protocol LibraryBackend: Sendable {
    func getLibraries(userID: String) async throws -> [MediaLibrary]
    func getItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem>
    func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> Page<MediaItem>
    func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> Page<MediaItem>
    func getLatestMedia(userID: String, parentID: String?, kinds: [MediaKind]?, limit: Int) async throws -> [MediaItem]
    func getGenres(userID: String) async throws -> [NamedItem]
    func getUpcoming(userID: String, limit: Int) async throws -> [MediaItem]
    /// What a library grid's filter menu lists for that grid's own library (Sodalite#252). Only the
    /// query's parent, kinds and recursion count.
    func getFilterFacets(userID: String, query: MediaQuery) async throws -> ServerFacets
    /// Lists page by position (`BackendCapabilities.offsetPaging`). Without it every reader pages
    /// forward by cursor, a combined grid and the stats scan included.
    var pagesByOffset: Bool { get }
    /// Takes a show off the server's own Next Up and Continue Watching, or puts it back. Only for a
    /// server that keeps such a list; the device keeps its own either way (`DroppedSeriesStore`).
    func setSeriesDropped(seriesID: String, dropped: Bool) async throws
    /// The server's own Home rows that Sodalite has no row of its own for (recommendations,
    /// "because you watched"). Empty for a server without such a thing.
    func serverSections() async throws -> [ServerSection]
    /// One of those rows. Its `total` says how many titles the server holds in it.
    func serverSectionItems(id: String, limit: Int) async throws -> Page<MediaItem>
    /// The libraries the user took off the server's own Home Latest rows. Nil for a server
    /// without such a setting; Home then lays its rows out by its own rule.
    func latestExcludedLibraryIDs(userID: String) async throws -> Set<String>?
    /// The episode of the series the viewer played last, started or finished, by the server's own
    /// play date. Nil when nothing of it was played, or when the server's Next Up already counts an
    /// episode in progress (Silo's `play_content_id`, Plex's On Deck), so the series page needs no
    /// second opinion there.
    func lastPlayedEpisode(userID: String, seriesID: String) async throws -> MediaItem?
}

extension LibraryBackend {
    /// Test doubles and the offset servers page by position.
    var pagesByOffset: Bool { true }

    /// Test doubles that never exercise the Upcoming row answer with nothing.
    func getUpcoming(userID: String, limit: Int) async throws -> [MediaItem] { [] }

    /// Jellyfin and Emby have no "hide from Next Up", so a drop sends nothing there.
    func setSeriesDropped(seriesID: String, dropped: Bool) async throws {}

    func serverSections() async throws -> [ServerSection] { [] }

    /// Silo composes its Home itself (`serverSections`) and test doubles say nothing.
    func latestExcludedLibraryIDs(userID: String) async throws -> Set<String>? { nil }

    func serverSectionItems(id: String, limit: Int) async throws -> Page<MediaItem> { Page(items: [], total: 0) }

    func lastPlayedEpisode(userID: String, seriesID: String) async throws -> MediaItem? { nil }

    /// Test doubles that never open a filter menu list nothing, so the menu shows its fixed groups.
    func getFilterFacets(userID: String, query: MediaQuery) async throws -> ServerFacets { ServerFacets() }

    /// Ordinary Next Up (non-Home callers); rewatching is a Home-row-only opt-in, defaulted off here.
    func getNextUp(userID: String, seriesID: String?, limit: Int) async throws -> Page<MediaItem> {
        try await getNextUp(userID: userID, seriesID: seriesID, limit: limit, rewatching: false)
    }
}

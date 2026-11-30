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
}

extension LibraryBackend {
    /// Test doubles and the offset servers page by position.
    var pagesByOffset: Bool { true }

    /// Test doubles that never exercise the Upcoming row answer with nothing.
    func getUpcoming(userID: String, limit: Int) async throws -> [MediaItem] { [] }

    /// Test doubles that never open a filter menu list nothing, so the menu shows its fixed groups.
    func getFilterFacets(userID: String, query: MediaQuery) async throws -> ServerFacets { ServerFacets() }

    /// Ordinary Next Up (non-Home callers); rewatching is a Home-row-only opt-in, defaulted off here.
    func getNextUp(userID: String, seriesID: String?, limit: Int) async throws -> Page<MediaItem> {
        try await getNextUp(userID: userID, seriesID: seriesID, limit: limit, rewatching: false)
    }
}

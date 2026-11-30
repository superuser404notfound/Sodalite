import Foundation

/// Libraries, grids and filter menus on Silo. Home's rows (resume, Next Up, Latest, genres,
/// Upcoming) arrive with the Home step of Plan 4 and answer `BackendFeatureUnavailable` until then.
@MainActor
final class SiloLibraryService: LibraryBackend {
    private let client: SiloClient

    init(client: SiloClient) {
        self.client = client
    }

    func getLibraries(userID: String) async throws -> [MediaLibrary] {
        try await client.send(SiloQueryEncoding.librariesRequest(), as: SiloUserLibraryCollectionDTO.self)
            .items.map { $0.toMediaLibrary() }
    }

    func getItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
        try await SiloCatalog.items(client: client, query: query)
    }

    func getFilterFacets(userID: String, query: MediaQuery) async throws -> ServerFacets {
        try await client.send(SiloQueryEncoding.filtersRequest(query), as: SiloCatalogFiltersDTO.self).toServerFacets()
    }

    func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> Page<MediaItem> { throw BackendFeatureUnavailable() }
    func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> Page<MediaItem> { throw BackendFeatureUnavailable() }
    func getLatestMedia(userID: String, parentID: String?, kinds: [MediaKind]?, limit: Int) async throws -> [MediaItem] { throw BackendFeatureUnavailable() }
    func getGenres(userID: String) async throws -> [NamedItem] { throw BackendFeatureUnavailable() }
}

/// The catalog reads both services share.
@MainActor
enum SiloCatalog {
    /// Most ids a lookup by id fetches one by one: Silo's `ids` filter is admin only, and the only
    /// caller asks for one.
    static let idLookupLimit = 20

    static func items(client: SiloClient, query: MediaQuery) async throws -> Page<MediaItem> {
        if let ids = query.ids, !ids.isEmpty {
            return try await items(client: client, ids: ids)
        }
        let encoded = SiloQueryEncoding.encode(query)
        SiloQueryEncoding.noteDropped(encoded.dropped)
        if encoded.unanswerable { return Page(items: [], total: 0) }
        let page = try await client.send(SiloQueryEncoding.catalogQueryRequest(encoded), as: SiloCatalogPageDTO.self)
            .toPage()
        return encoded.countOnly ? Page(items: [], total: page.total) : page
    }

    /// The items that still exist, in the order asked. A 404 is an item that is gone.
    static func items(client: SiloClient, ids: [String]) async throws -> Page<MediaItem> {
        var found: [MediaItem] = []
        for id in ids.prefix(idLookupLimit) {
            if let item = try await detail(client: client, id: id) { found.append(item) }
        }
        return Page(items: found, total: found.count)
    }

    /// nil when Silo answers 404; any other failure throws, so a miss and a failure stay apart.
    static func detail(client: SiloClient, id: String) async throws -> MediaItem? {
        do {
            return try await client.send(SiloQueryEncoding.itemRequest(id: id), as: SiloCatalogItemDTO.self).toMediaItem()
        } catch let problem as SiloProblem where problem.status == 404 {
            return nil
        }
    }
}

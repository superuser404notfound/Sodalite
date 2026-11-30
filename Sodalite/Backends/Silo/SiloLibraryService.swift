import Foundation

/// Libraries, grids and filter menus on Silo. Home's rows (resume, Next Up, Latest, genres,
/// Upcoming) arrive with the Home step of Plan 4 and answer `BackendFeatureUnavailable` until then.
@MainActor
final class SiloLibraryService: LibraryBackend {
    private let client: SiloClient
    private let catalog: SiloCatalog

    init(catalog: SiloCatalog) {
        self.client = catalog.client
        self.catalog = catalog
    }

    func getLibraries(userID: String) async throws -> [MediaLibrary] {
        try await client.send(SiloQueryEncoding.librariesRequest(), as: SiloUserLibraryCollectionDTO.self)
            .items.map { $0.toMediaLibrary() }
    }

    func getItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
        try await catalog.items(query: query)
    }

    func getFilterFacets(userID: String, query: MediaQuery) async throws -> ServerFacets {
        try await client.send(SiloQueryEncoding.filtersRequest(query), as: SiloCatalogFiltersDTO.self).toServerFacets()
    }

    var pagesByOffset: Bool { SiloCapabilities.value.offsetPaging }

    func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> Page<MediaItem> { throw BackendFeatureUnavailable() }
    func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> Page<MediaItem> { throw BackendFeatureUnavailable() }
    func getLatestMedia(userID: String, parentID: String?, kinds: [MediaKind]?, limit: Int) async throws -> [MediaItem] { throw BackendFeatureUnavailable() }
    func getGenres(userID: String) async throws -> [NamedItem] { throw BackendFeatureUnavailable() }
}

/// The catalog reads both services share, and what they learned about the server.
@MainActor
final class SiloCatalog {
    /// Most ids a lookup by id fetches one by one: Silo's `ids` filter is admin only, and the only
    /// caller asks for one.
    static let idLookupLimit = 20

    let client: SiloClient
    /// `video_with_episodes_scope`, asked once per backend the first time a search needs it.
    private var videoWithEpisodes: Bool?

    init(client: SiloClient) {
        self.client = client
    }

    func items(query: MediaQuery) async throws -> Page<MediaItem> {
        if let ids = query.ids, !ids.isEmpty {
            return try await items(ids: ids)
        }
        let withEpisodes = SiloQueryEncoding.needsSearchCapabilities(query) ? await searchesEpisodes() : false
        let encoded = SiloQueryEncoding.encode(query, videoWithEpisodes: withEpisodes)
        SiloQueryEncoding.noteDropped(encoded.dropped)
        if encoded.unanswerable { return Page(items: [], total: 0) }
        var page = try await client.send(SiloQueryEncoding.catalogQueryRequest(encoded), as: SiloCatalogPageDTO.self)
            .toPage()
        if encoded.countOnly { return Page(items: [], total: page.total) }
        // An unscoped or wider scope (a mix of episodes and titles) can answer other kinds,
        // audiobooks among them; only the asked ones are kept.
        if let kinds = query.kinds, !kinds.isEmpty {
            page.items = page.items.filter { kinds.contains($0.kind) }
        }
        return page
    }

    /// The items that still exist, in the order asked. A 404 is an item that is gone.
    func items(ids: [String]) async throws -> Page<MediaItem> {
        var found: [MediaItem] = []
        for id in ids.prefix(Self.idLookupLimit) {
            if let item = try await detail(id: id) { found.append(item) }
        }
        return Page(items: found, total: found.count)
    }

    /// nil when Silo answers 404; any other failure throws, so a miss and a failure stay apart.
    func detail(id: String) async throws -> MediaItem? {
        do {
            return try await client.send(SiloQueryEncoding.itemRequest(id: id), as: SiloCatalogItemDTO.self).toMediaItem()
        } catch let problem as SiloProblem where problem.status == 404 {
            return nil
        }
    }

    /// A server that cannot say searches titles only; that answer is not kept, so the next search
    /// asks again.
    private func searchesEpisodes() async -> Bool {
        if let videoWithEpisodes { return videoWithEpisodes }
        guard let answer = try? await client.send(SiloQueryEncoding.searchCapabilitiesRequest(),
                                                  as: SiloSearchCapabilitiesDTO.self) else { return false }
        let supported = answer.videoWithEpisodesScope ?? false
        videoWithEpisodes = supported
        return supported
    }
}

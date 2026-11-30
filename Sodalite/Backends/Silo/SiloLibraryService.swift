import Foundation

/// Libraries, grids, filter menus and Home's rows on Silo.
@MainActor
final class SiloLibraryService: LibraryBackend {
    private let client: SiloClient
    private let catalog: SiloCatalog
    private let home: SiloHomeService
    private let userState: SiloUserStateService

    init(catalog: SiloCatalog, userState: SiloUserStateService? = nil) {
        self.client = catalog.client
        self.catalog = catalog
        self.home = SiloHomeService(client: catalog.client)
        self.userState = userState ?? SiloUserStateService(client: catalog.client)
    }

    func getLibraries(userID: String) async throws -> [MediaLibrary] {
        let libraries = try await client.send(SiloQueryEncoding.librariesRequest(), as: SiloUserLibraryCollectionDTO.self)
            .items.map { $0.toMediaLibrary() }
        catalog.libraryTypes = Dictionary(libraries.map { ($0.id, $0.type) }, uniquingKeysWith: { first, _ in first })
        return libraries
    }

    func getItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
        try await catalog.items(query: query)
    }

    func getFilterFacets(userID: String, query: MediaQuery) async throws -> ServerFacets {
        try await client.send(SiloQueryEncoding.filtersRequest(query), as: SiloCatalogFiltersDTO.self).toServerFacets()
    }

    var pagesByOffset: Bool { SiloCapabilities.value.offsetPaging }

    func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> Page<MediaItem> {
        let items = try await home.resumeItems(limit: limit)
        return Page(items: items, total: items.count)
    }

    /// Silo has no rewatching switch; a show's own Next Up is the episode its detail says to play.
    func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> Page<MediaItem> {
        guard let seriesID else {
            let items = try await home.nextUp(limit: limit)
            return Page(items: items, total: items.count)
        }
        guard let series = try await catalog.detail(id: seriesID),
              let target = series.playTargetID, target != seriesID,
              let episode = try await catalog.detail(id: target)
        else { return Page(items: [], total: 0) }
        return Page(items: [episode], total: 1)
    }

    func getLatestMedia(userID: String, parentID: String?, kinds: [MediaKind]?, limit: Int) async throws -> [MediaItem] {
        var libraryType: LibraryType?
        if let parentID, kinds?.isEmpty != false {
            // Home reads the libraries first, so this is normally answered already.
            if catalog.libraryTypes[parentID] == nil { _ = try? await getLibraries(userID: userID) }
            libraryType = catalog.libraryTypes[parentID]
        }
        guard let request = SiloHomeEncoding.latestRequest(parentID: parentID, kinds: kinds, limit: limit,
                                                           libraryType: libraryType) else { return [] }
        let items = try await client.send(request, as: SiloCatalogPageDTO.self).toPage().items
        guard let kinds, !kinds.isEmpty else { return items }
        return items.filter { kinds.contains($0.kind) }
    }

    /// Names only: Silo has no genre item, so the tiles carry no artwork of their own.
    func getGenres(userID: String) async throws -> [NamedItem] {
        let names = try await client.send(SiloQueryEncoding.filtersRequest(MediaQuery(fields: .minimal)),
                                          as: SiloCatalogFiltersDTO.self).genres ?? []
        return names.map { NamedItem(id: $0, name: $0) }
    }

    func getUpcoming(userID: String, limit: Int) async throws -> [MediaItem] {
        let calendar = try await client.send(SiloHomeEncoding.calendarRequest(now: .now, timeZone: .current),
                                             as: SiloCalendarDTO.self)
        return Array(calendar.flattened.map { $0.toMediaItem() }.prefix(max(limit, 0)))
    }

    func serverSections() async throws -> [ServerSection] {
        try await home.serverSections()
    }

    func serverSectionItems(id: String, limit: Int) async throws -> Page<MediaItem> {
        try await home.sectionItems(id: id, limit: limit)
    }

    func setSeriesDropped(seriesID: String, dropped: Bool) async throws {
        try await userState.setSeriesDropped(seriesID: seriesID, dropped: dropped)
    }
}

/// The catalog reads both services share, and what they learned about the server.
@MainActor
final class SiloCatalog {
    /// Most ids a lookup by id fetches one by one: Silo's `ids` filter is admin only, and the only
    /// caller asks for one.
    static let idLookupLimit = 20

    let client: SiloClient
    /// Each library's kind from the last `user/libraries` answer, so a Latest row without kinds
    /// knows a shows library.
    var libraryTypes: [String: LibraryType] = [:]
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

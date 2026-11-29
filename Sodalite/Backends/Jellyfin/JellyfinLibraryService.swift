import Foundation

protocol JellyfinLibraryServiceProtocol: Sendable {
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
}

extension JellyfinLibraryServiceProtocol {
    /// Test doubles that never exercise the Upcoming row answer with nothing.
    func getUpcoming(userID: String, limit: Int) async throws -> [MediaItem] { [] }

    /// Test doubles that never open a filter menu list nothing, so the menu shows its fixed groups.
    func getFilterFacets(userID: String, query: MediaQuery) async throws -> ServerFacets { ServerFacets() }

    /// Ordinary Next Up (non-Home callers); rewatching is a Home-row-only opt-in, defaulted off here.
    func getNextUp(userID: String, seriesID: String?, limit: Int) async throws -> Page<MediaItem> {
        try await getNextUp(userID: userID, seriesID: seriesID, limit: limit, rewatching: false)
    }
}

final class JellyfinLibraryService: JellyfinLibraryServiceProtocol {
    private let client: JellyfinClient

    init(client: JellyfinClient) {
        self.client = client
    }

    func getLibraries(userID: String) async throws -> [MediaLibrary] {
        let response: JellyfinItemsResponseDTO = try await client.request(
            endpoint: JellyfinEndpoint.userViews(userID: userID),
            responseType: JellyfinItemsResponseDTO.self
        )
        return response.items.map(MediaLibrary.init(view:))
    }

    func getItems(userID: String, query mediaQuery: MediaQuery) async throws -> Page<MediaItem> {
        let query = ItemQuery(mediaQuery)
        guard let studioNames = query.studioNames, !studioNames.isEmpty else {
            return try await client.request(
                endpoint: JellyfinEndpoint.items(userID: userID, query: query),
                responseType: JellyfinItemsResponseDTO.self
            ).neutral
        }
        var checked = query
        checked.fields = StudioFilterCheck.fields(query.fields)
        let response = try await client.request(
            endpoint: JellyfinEndpoint.items(userID: userID, query: checked),
            responseType: JellyfinItemsResponseDTO.self
        )
        let result = StudioFilterCheck.filter(response, studioNames: studioNames)
        if result.dropped > 0 {
            LogTap.shared.note("[jellyfin] Studios filter not applied by the server, dropped \(result.dropped) of \(response.items.count) items")
        }
        return result.response.neutral
    }

    func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> Page<MediaItem> {
        let response = try await client.request(
            endpoint: JellyfinEndpoint.resumeItems(userID: userID, mediaType: mediaType, limit: limit),
            responseType: JellyfinItemsResponseDTO.self
        )
        guard client.serverKind == .emby else { return response.neutral }
        return EmbyNextUp.resumableOnly(response).neutral
    }

    func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> Page<MediaItem> {
        guard client.serverKind == .emby else {
            return try await client.request(
                endpoint: JellyfinEndpoint.nextUp(userID: userID, seriesID: seriesID, limit: limit, rewatching: rewatching),
                responseType: JellyfinItemsResponseDTO.self
            ).neutral
        }
        if let seriesID {
            // A series page asks for its own next episode. Emby answers with the episode in progress
            // first, which is the one its Play button should resume, so the answer goes through as is.
            return try await client.request(
                endpoint: JellyfinEndpoint.nextUp(userID: userID, seriesID: seriesID, limit: limit, rewatching: false),
                responseType: JellyfinItemsResponseDTO.self
            ).neutral
        }
        // Emby's Next Up answers nothing without a series (measured on 4.10.2), so the row is the
        // per-series answer for the series watched most recently. Capped, and asked a few at a time:
        // Upcoming calls this with a limit of 100 on every Home load.
        let played = try await client.request(
            endpoint: JellyfinEndpoint.items(userID: userID, query: ItemQuery(HomeUpcoming.recentlyPlayedQuery())),
            responseType: JellyfinItemsResponseDTO.self
        )
        let seriesIDs = Array(EmbyNextUp.seriesOrder(played.items, limit: min(limit, EmbyNextUp.seriesCap)).enumerated())
        var found: [(Int, JellyfinItemDTO?)] = []
        for batch in stride(from: 0, to: seriesIDs.count, by: EmbyNextUp.batchSize) {
            let ids = seriesIDs[batch..<min(batch + EmbyNextUp.batchSize, seriesIDs.count)]
            await withTaskGroup(of: (Int, JellyfinItemDTO?).self) { group in
                for (index, id) in ids {
                    group.addTask { (index, await self.embySeriesNext(userID: userID, seriesID: id)) }
                }
                for await pair in group { found.append(pair) }
            }
        }
        let items = EmbyNextUp.assemble(found)
        return Page(items: items.map { $0.toMediaItem() }, total: items.count)
    }

    /// One series' next episode for the Home row. In progress means it is in Continue Watching
    /// already, so it is left out, as Jellyfin's row does with `EnableResumable=false`.
    private func embySeriesNext(userID: String, seriesID: String) async -> JellyfinItemDTO? {
        let next = try? await client.request(
            endpoint: JellyfinEndpoint.nextUp(userID: userID, seriesID: seriesID, limit: 1, rewatching: false),
            responseType: JellyfinItemsResponseDTO.self
        )
        return next.map(EmbyNextUp.dropInProgress)?.items.first
    }

    func getLatestMedia(userID: String, parentID: String?, kinds: [MediaKind]?, limit: Int) async throws -> [MediaItem] {
        let response: LossyJellyfinItems = try await client.request(
            endpoint: JellyfinEndpoint.latestMedia(
                userID: userID,
                parentID: parentID,
                includeItemTypes: kinds?.map(ItemType.init),
                limit: limit
            ),
            responseType: LossyJellyfinItems.self
        )
        return response.items
    }

    func getUpcoming(userID: String, limit: Int) async throws -> [MediaItem] {
        try await client.request(
            endpoint: JellyfinEndpoint.upcoming(userID: userID, limit: limit),
            responseType: JellyfinItemsResponseDTO.self
        ).neutral.items
    }

    /// Three calls, the way Jellyfin web fills its menu: genres, ratings, tags and years from the
    /// legacy `/Items/Filters`, genre ids and the languages from `/Items/Filters2`, studios from
    /// `/Studios`. Only the first one has to answer; without `Filters2` the language groups stay
    /// hidden and genres go out by name.
    func getFilterFacets(userID: String, query: MediaQuery) async throws -> ServerFacets {
        let scope = FacetScope(query: query)
        if client.serverKind == .emby { return try await embyFilterFacets(userID: userID, scope: scope) }
        async let legacy = client.request(
            endpoint: JellyfinEndpoint.itemFilters(userID: userID, scope: scope),
            responseType: LegacyFiltersResponse.self
        )
        async let modern = try? client.request(
            endpoint: JellyfinEndpoint.itemFilters2(userID: userID, scope: scope),
            responseType: QueryFilters2Response.self
        )
        async let studios = try? client.request(
            endpoint: JellyfinEndpoint.studios(userID: userID, scope: scope),
            responseType: NamedItemsResponse.self
        )
        let base = try await legacy
        let extra = await modern
        let studioItems = await studios?.items ?? []
        return ServerFacets(
            // Filters2 takes `Recursive` and the legacy call does not, so on a folder grid its list
            // is the true one, and every genre on it has an id to send.
            genres: extra?.genres.map { $0.map(\.name) } ?? base.genres ?? [],
            genreIDs: Dictionary((extra?.genres ?? []).map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { first, _ in first }),
            officialRatings: base.officialRatings ?? [],
            tags: base.tags ?? [],
            years: (base.years ?? []).sorted(by: >),
            studios: studioItems.map(\.name),
            studioIDs: Dictionary(studioItems.map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { first, _ in first }),
            audioLanguages: (extra?.audioLanguages ?? []).map { LanguageFacet(name: $0.name, value: $0.value) },
            subtitleLanguages: (extra?.subtitleLanguages ?? []).map { LanguageFacet(name: $0.name, value: $0.value) }
        )
    }

    /// Emby, one route per facet (measured on 4.10.2). Genres have to answer, like the legacy call
    /// on Jellyfin; the rest only hide their group when they fail.
    private func embyFilterFacets(userID: String, scope: FacetScope) async throws -> ServerFacets {
        func list(_ facet: EmbyFacet) async throws -> [EmbyNamedEntry] {
            try await client.request(
                endpoint: JellyfinEndpoint.embyFacet(facet: facet, userID: userID, scope: scope),
                responseType: EmbyNamedList.self
            ).items
        }
        async let genres = list(.genres)
        async let tags = try? list(.tags)
        async let ratings = try? list(.officialRatings)
        async let years = try? list(.years)
        async let studios = try? list(.studios)
        async let audio = try? list(.audioLanguages)
        async let subtitles = try? list(.subtitleLanguages)
        return try await EmbyFacetAssembly.facets(
            genres: genres, tags: tags ?? [], officialRatings: ratings ?? [], years: years ?? [],
            studios: studios ?? [], audioLanguages: audio ?? [], subtitleLanguages: subtitles ?? []
        )
    }

    func getGenres(userID: String) async throws -> [NamedItem] {
        let response: NamedItemsResponse = try await client.request(
            endpoint: JellyfinEndpoint.genres(userID: userID),
            responseType: NamedItemsResponse.self
        )
        return response.items.map(\.neutral)
    }
}

/// `/Items/Filters`: plain name lists.
nonisolated struct LegacyFiltersResponse: Decodable, Sendable {
    let genres: [String]?
    let tags: [String]?
    let officialRatings: [String]?
    let years: [Int]?

    enum CodingKeys: String, CodingKey {
        case genres = "Genres"
        case tags = "Tags"
        case officialRatings = "OfficialRatings"
        case years = "Years"
    }
}

/// `/Items/Filters2`: genres with ids, and the languages as name and code.
nonisolated struct QueryFilters2Response: Decodable, Sendable {
    struct Language: Decodable, Sendable {
        let name: String
        let value: String

        enum CodingKeys: String, CodingKey {
            case name = "Name"
            case value = "Value"
        }
    }

    let genres: [JellyfinNamedItemDTO]?
    let audioLanguages: [Language]?
    let subtitleLanguages: [Language]?

    enum CodingKeys: String, CodingKey {
        case genres = "Genres"
        case audioLanguages = "AudioLanguages"
        case subtitleLanguages = "SubtitleLanguages"
    }
}

/// The `{Items: [{Name, Id?}]}` answer every Emby facet route gives. Ratings, years and languages
/// carry no id.
nonisolated struct EmbyNamedList: Decodable, Sendable {
    let items: [EmbyNamedEntry]
    enum CodingKeys: String, CodingKey { case items = "Items" }
}

nonisolated struct EmbyNamedEntry: Decodable, Sendable, Equatable {
    let name: String
    let id: String?
    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case id = "Id"
    }

    init(name: String, id: String? = nil) {
        self.name = name
        self.id = id
    }
}

enum EmbyFacetAssembly {
    static func facets(
        genres: [EmbyNamedEntry], tags: [EmbyNamedEntry], officialRatings: [EmbyNamedEntry],
        years: [EmbyNamedEntry], studios: [EmbyNamedEntry],
        audioLanguages: [EmbyNamedEntry], subtitleLanguages: [EmbyNamedEntry]
    ) -> ServerFacets {
        ServerFacets(
            genres: genres.map(\.name),
            genreIDs: ids(genres),
            officialRatings: officialRatings.map(\.name),
            tags: tags.map(\.name),
            years: years.compactMap { Int($0.name) }.sorted(by: >),
            studios: studios.map(\.name),
            studioIDs: ids(studios),
            audioLanguages: audioLanguages.map(language),
            subtitleLanguages: subtitleLanguages.map(language)
        )
    }

    private static func ids(_ entries: [EmbyNamedEntry]) -> [String: String] {
        Dictionary(
            entries.compactMap { entry in entry.id.map { (entry.name.lowercased(), $0) } },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// Emby lists languages as their three-letter codes; Jellyfin's Filters2 sends a name with each.
    private static func language(_ entry: EmbyNamedEntry) -> LanguageFacet {
        let code = entry.name
        let name = Locale.current.localizedString(forLanguageCode: code)
            .map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? code.uppercased()
        return LanguageFacet(name: name, value: code)
    }
}

import Foundation

protocol JellyfinLibraryServiceProtocol: Sendable {
    func getLibraries(userID: String) async throws -> [JellyfinLibrary]
    func getItems(userID: String, query: ItemQuery) async throws -> JellyfinItemsResponse
    func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> JellyfinItemsResponse
    func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> JellyfinItemsResponse
    func getLatestMedia(userID: String, parentID: String?, includeItemTypes: [ItemType]?, limit: Int) async throws -> [JellyfinItem]
    func getGenres(userID: String) async throws -> [NamedItem]
    func getUpcoming(userID: String, limit: Int) async throws -> [JellyfinItem]
    /// What a library grid's filter menu lists for that grid's own library (Sodalite#252).
    func getFilterFacets(userID: String, scope: FacetScope) async throws -> ServerFacets
}

extension JellyfinLibraryServiceProtocol {
    /// Test doubles that never exercise the Upcoming row answer with nothing.
    func getUpcoming(userID: String, limit: Int) async throws -> [JellyfinItem] { [] }

    /// Test doubles that never open a filter menu list nothing, so the menu shows its fixed groups.
    func getFilterFacets(userID: String, scope: FacetScope) async throws -> ServerFacets { ServerFacets() }

    /// Ordinary Next Up (non-Home callers); rewatching is a Home-row-only opt-in, defaulted off here.
    func getNextUp(userID: String, seriesID: String?, limit: Int) async throws -> JellyfinItemsResponse {
        try await getNextUp(userID: userID, seriesID: seriesID, limit: limit, rewatching: false)
    }
}

final class JellyfinLibraryService: JellyfinLibraryServiceProtocol {
    private let client: JellyfinClient

    init(client: JellyfinClient) {
        self.client = client
    }

    func getLibraries(userID: String) async throws -> [JellyfinLibrary] {
        let response: JellyfinItemsResponse = try await client.request(
            endpoint: JellyfinEndpoint.userViews(userID: userID),
            responseType: JellyfinItemsResponse.self
        )
        return response.items.map { item in
            JellyfinLibrary(
                id: item.id,
                name: item.name,
                collectionType: item.collectionType,
                imageTags: item.imageTags
            )
        }
    }

    func getItems(userID: String, query: ItemQuery) async throws -> JellyfinItemsResponse {
        if client.serverKind == .silo { return try await siloItems(userID: userID, query: query) }
        guard let studioNames = query.studioNames, !studioNames.isEmpty else {
            return try await client.request(
                endpoint: JellyfinEndpoint.items(userID: userID, query: query),
                responseType: JellyfinItemsResponse.self
            )
        }
        var checked = query
        checked.fields = StudioFilterCheck.fields(query.fields)
        let response = try await client.request(
            endpoint: JellyfinEndpoint.items(userID: userID, query: checked),
            responseType: JellyfinItemsResponse.self
        )
        let result = StudioFilterCheck.filter(response, studioNames: studioNames)
        if result.dropped > 0 {
            LogTap.shared.note("[jellyfin] Studios filter not applied by the server, dropped \(result.dropped) of \(response.items.count) items")
        }
        return result.response
    }

    /// Silo filters studios by id only and sorts `DatePlayed` by the date added (measured
    /// 2026-11-28), so both are done another way there. Everything else goes through as is.
    private func siloItems(userID: String, query: ItemQuery) async throws -> JellyfinItemsResponse {
        var asked = query
        if let names = query.studioNames, !names.isEmpty {
            let ids = try await siloStudioIDs(userID: userID, names: names)
            // None of the names is a studio here: an empty row, not the whole library.
            guard !ids.isEmpty else { return JellyfinItemsResponse(items: [], totalRecordCount: 0) }
            asked.studioNames = nil
            asked.studioIDs = (query.studioIDs ?? []) + ids
        }
        let recentFirst = SiloDialect.sortsByLastPlayed(query)
        if recentFirst { asked.limit = max(query.limit ?? 0, SiloDialect.lastPlayedWindow) }
        let response = try await client.request(
            endpoint: JellyfinEndpoint.items(userID: userID, query: asked),
            responseType: JellyfinItemsResponse.self
        )
        guard recentFirst else { return response }
        return SiloDialect.lastPlayedFirst(response, limit: query.limit)
    }

    /// Studio names to Silo's ids, case-blind, from one `/Studios` answer kept for a few minutes:
    /// every provider tile on Home asks. Per profile, because a restricted one sees fewer studios.
    /// A failed fetch throws, so the row errors out instead of looking empty.
    private func siloStudioIDs(userID: String, names: [String]) async throws -> [String] {
        let key = "\(client.baseURL?.absoluteString ?? "")|\(userID)"
        let directory: [String: String]
        if let cached = SiloDialect.studioCache[key],
           cached.fetchedAt.timeIntervalSinceNow > -SiloDialect.studioCacheLifetime {
            directory = cached.ids
        } else {
            let all = try await client.request(
                endpoint: JellyfinEndpoint.studios(userID: userID, scope: FacetScope(parentID: nil, includeItemTypes: nil)),
                responseType: NamedItemsResponse.self
            ).items
            directory = SiloDialect.studioDirectory(all)
            if !all.isEmpty { SiloDialect.studioCache[key] = (directory, Date()) }
        }
        return names.compactMap { directory[$0.lowercased()] }
    }

    func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> JellyfinItemsResponse {
        let response = try await client.request(
            endpoint: JellyfinEndpoint.resumeItems(userID: userID, mediaType: mediaType, limit: limit),
            responseType: JellyfinItemsResponse.self
        )
        guard client.serverKind == .emby else { return response }
        return EmbyNextUp.resumableOnly(response)
    }

    func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> JellyfinItemsResponse {
        if client.serverKind == .silo, let seriesID {
            return try await client.request(
                endpoint: JellyfinEndpoint.siloSeriesNextUp(userID: userID, seriesID: seriesID, limit: limit),
                responseType: JellyfinItemsResponse.self
            )
        }
        guard client.serverKind == .emby else {
            return try await client.request(
                endpoint: JellyfinEndpoint.nextUp(userID: userID, seriesID: seriesID, limit: limit, rewatching: rewatching),
                responseType: JellyfinItemsResponse.self
            )
        }
        if let seriesID {
            // A series page asks for its own next episode. Emby answers with the episode in progress
            // first, which is the one its Play button should resume, so the answer goes through as is.
            return try await client.request(
                endpoint: JellyfinEndpoint.nextUp(userID: userID, seriesID: seriesID, limit: limit, rewatching: false),
                responseType: JellyfinItemsResponse.self
            )
        }
        // Emby's Next Up answers nothing without a series (measured on 4.10.2), so the row is the
        // per-series answer for the series watched most recently. Capped, and asked a few at a time:
        // Upcoming calls this with a limit of 100 on every Home load.
        let played = try await client.request(
            endpoint: JellyfinEndpoint.items(userID: userID, query: HomeUpcoming.recentlyPlayedQuery()),
            responseType: JellyfinItemsResponse.self
        )
        let seriesIDs = Array(EmbyNextUp.seriesOrder(played.items, limit: min(limit, EmbyNextUp.seriesCap)).enumerated())
        var found: [(Int, JellyfinItem?)] = []
        for batch in stride(from: 0, to: seriesIDs.count, by: EmbyNextUp.batchSize) {
            let ids = seriesIDs[batch..<min(batch + EmbyNextUp.batchSize, seriesIDs.count)]
            await withTaskGroup(of: (Int, JellyfinItem?).self) { group in
                for (index, id) in ids {
                    group.addTask { (index, await self.embySeriesNext(userID: userID, seriesID: id)) }
                }
                for await pair in group { found.append(pair) }
            }
        }
        let items = EmbyNextUp.assemble(found)
        return JellyfinItemsResponse(items: items, totalRecordCount: items.count)
    }

    /// One series' next episode for the Home row. In progress means it is in Continue Watching
    /// already, so it is left out, as Jellyfin's row does with `EnableResumable=false`.
    private func embySeriesNext(userID: String, seriesID: String) async -> JellyfinItem? {
        let next = try? await client.request(
            endpoint: JellyfinEndpoint.nextUp(userID: userID, seriesID: seriesID, limit: 1, rewatching: false),
            responseType: JellyfinItemsResponse.self
        )
        return next.map(EmbyNextUp.dropInProgress)?.items.first
    }

    func getLatestMedia(userID: String, parentID: String?, includeItemTypes: [ItemType]?, limit: Int) async throws -> [JellyfinItem] {
        let response: LossyJellyfinItems = try await client.request(
            endpoint: JellyfinEndpoint.latestMedia(
                userID: userID,
                parentID: parentID,
                includeItemTypes: includeItemTypes,
                limit: limit
            ),
            responseType: LossyJellyfinItems.self
        )
        return response.elements
    }

    func getUpcoming(userID: String, limit: Int) async throws -> [JellyfinItem] {
        try await client.request(
            endpoint: JellyfinEndpoint.upcoming(userID: userID, limit: limit),
            responseType: JellyfinItemsResponse.self
        ).items
    }

    /// Three calls, the way Jellyfin web fills its menu: genres, ratings, tags and years from the
    /// legacy `/Items/Filters`, genre ids and the languages from `/Items/Filters2`, studios from
    /// `/Studios`. Only the first one has to answer; without `Filters2` the language groups stay
    /// hidden and genres go out by name.
    func getFilterFacets(userID: String, scope: FacetScope) async throws -> ServerFacets {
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
            subtitleLanguages: (extra?.subtitleLanguages ?? []).map { LanguageFacet(name: $0.name, value: $0.value) },
            support: client.serverKind.filterSupport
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
        return response.items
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

    let genres: [NamedItem]?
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

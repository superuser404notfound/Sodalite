import Foundation

/// Libraries, grids, search, the filter menu and Home's rows on a Plex Media Server.
@MainActor
final class PlexLibraryService: LibraryBackend {
    private let catalog: PlexCatalog
    private var client: PlexClient { catalog.client }

    init(catalog: PlexCatalog) {
        self.catalog = catalog
    }

    /// Movies and shows. Music maps to `.music` and stays out until music is offered on Plex
    /// (`capabilities.music`); photo libraries have no kind here at all.
    func getLibraries(userID: String) async throws -> [MediaLibrary] {
        let sections = try await client.send(PlexRequest("/library/sections"), as: PlexMediaContainerDTO.self)
            .directories.filter { $0.hidden != true }
        let libraries = sections.compactMap { $0.toMediaLibrary() }
        catalog.sectionTypes = Dictionary(libraries.map { ($0.id, $0.type) }, uniquingKeysWith: { first, _ in first })
        let music = PlexCapabilities.value.music
        return libraries.filter { $0.type == .movies || $0.type == .tvshows || ($0.type == .music && music) }
    }

    func getItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
        try await catalog.items(query: query)
    }

    var pagesByOffset: Bool { PlexCapabilities.value.offsetPaging }

    /// What one section's filter menu lists. Genres go by id and studios by name (Plex takes both,
    /// and a studio's key comes double-encoded); the languages by their tag (`de-DE`).
    func getFilterFacets(userID: String, query: MediaQuery) async throws -> ServerFacets {
        guard let key = PlexSectionID.key(of: query.parent) else { return ServerFacets() }
        let typeNumber = query.kinds?.compactMap(\.plexTypeNumber).first
        func read(_ facet: String) async -> [PlexDirectoryDTO] {
            var request = PlexRequest("/library/sections/\(key)/\(facet)")
            if let typeNumber { request.query = [URLQueryItem(name: "type", value: String(typeNumber))] }
            return (try? await client.send(request, as: PlexMediaContainerDTO.self).directories) ?? []
        }
        async let genres = read("genre")
        async let studios = read("studio")
        async let ratings = read("contentRating")
        async let years = read("year")
        async let audio = read("audioLanguage")
        async let subtitles = read("subtitleLanguage")

        let genreList = await genres
        let studioList = await studios
        func names(_ entries: [PlexDirectoryDTO]) -> [String] { entries.compactMap { PlexMapping.nonEmpty($0.title) } }
        func languages(_ entries: [PlexDirectoryDTO]) -> [LanguageFacet] {
            entries.compactMap { entry in
                guard let value = PlexMapping.nonEmpty(entry.key), let name = PlexMapping.nonEmpty(entry.title) else { return nil }
                return LanguageFacet(name: name, value: value)
            }
        }
        var genreIDs: [String: String] = [:]
        for entry in genreList {
            if let name = PlexMapping.nonEmpty(entry.title), let id = PlexMapping.nonEmpty(entry.key) {
                genreIDs[name.lowercased()] = id
            }
        }
        var studioIDs: [String: String] = [:]
        for name in names(studioList) { studioIDs[name.lowercased()] = name }
        return ServerFacets(
            genres: names(genreList),
            genreIDs: genreIDs,
            // `None` is Plex's entry for titles without a rating, not a rating.
            officialRatings: (await ratings).filter { $0.key != "None" }.compactMap { PlexMapping.nonEmpty($0.title) },
            years: (await years).compactMap { $0.key.flatMap(Int.init) },
            studios: names(studioList),
            studioIDs: studioIDs,
            audioLanguages: languages(await audio),
            subtitleLanguages: languages(await subtitles)
        )
    }

    /// Plex's Continue Watching also lists the next episode of a show that nobody started; that one
    /// is Next Up's, so only what has a resume point stays.
    func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> Page<MediaItem> {
        let hubs = try await client.send(PlexRequest("/hubs/continueWatching"), as: PlexMediaContainerDTO.self).hubs
        let items = hubs.flatMap(\.metadata).filter { ($0.viewOffset ?? 0) > 0 }.map { $0.toMediaItem() }
        let kept = Array(items.prefix(max(limit, 0)))
        return Page(items: kept, total: kept.count)
    }

    /// Without a show, On Deck's episodes (it also lists movies in progress, which are Continue
    /// Watching's). For one show, the episode its detail names as on deck.
    func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> Page<MediaItem> {
        if let seriesID {
            var request = PlexRequest("/library/metadata/\(seriesID)")
            request.query = [URLQueryItem(name: "includeOnDeck", value: "1")]
            let show = try await client.send(request, as: PlexMediaContainerDTO.self).metadata.first
            let next = (show?.onDeck ?? []).map { $0.toMediaItem() }.filter { $0.kind == .episode }
            return Page(items: Array(next.prefix(max(limit, 1))), total: next.count)
        }
        let deck = try await client.send(PlexRequest("/library/onDeck"), as: PlexMediaContainerDTO.self).metadata
        let episodes = deck.map { $0.toMediaItem() }.filter { $0.kind == .episode }
        let kept = Array(episodes.prefix(max(limit, 0)))
        return Page(items: kept, total: kept.count)
    }

    /// A movies library answers its newest movies. A shows library answers its shows by their newest
    /// episode through the Home hub: the section's own `recentlyAdded` lists loose episodes, so one
    /// new season would fill the row (measured).
    func getLatestMedia(userID: String, parentID: String?, kinds: [MediaKind]?, limit: Int) async throws -> [MediaItem] {
        let size = max(limit, 1)
        let request: PlexRequest
        if let key = PlexSectionID.key(of: parentID) {
            if catalog.sectionTypes[parentID ?? ""] == nil { _ = try? await getLibraries(userID: userID) }
            let type = catalog.sectionTypes[parentID ?? ""]
            let wantsEpisodes = kinds == [.episode]
            if type == .tvshows, !wantsEpisodes {
                request = PlexRequest("/hubs/home/recentlyAdded", query: [
                    URLQueryItem(name: "type", value: "2"), URLQueryItem(name: "sectionID", value: key),
                    URLQueryItem(name: "includeGuids", value: "1"),
                ] + PlexQueryEncoding.pageItems(start: 0, limit: size))
            } else {
                var query = [URLQueryItem(name: "includeGuids", value: "1")]
                if wantsEpisodes { query.insert(URLQueryItem(name: "type", value: "4"), at: 0) }
                request = PlexRequest("/library/sections/\(key)/recentlyAdded",
                                      query: query + PlexQueryEncoding.pageItems(start: 0, limit: size))
            }
        } else {
            let showsOnly = kinds.map { !$0.isEmpty && $0.allSatisfy { $0 == .series || $0 == .episode } } ?? false
            request = PlexRequest("/hubs/home/recentlyAdded", query: [
                URLQueryItem(name: "type", value: showsOnly ? "2" : "1"),
                URLQueryItem(name: "includeGuids", value: "1"),
            ] + PlexQueryEncoding.pageItems(start: 0, limit: size))
        }
        let items = try await client.send(request, as: PlexMediaContainerDTO.self).metadata.map { $0.toMediaItem() }
        guard let kinds, !kinds.isEmpty else { return Array(items.prefix(size)) }
        return Array(items.filter { kinds.contains($0.kind) || ($0.kind == .season && kinds.contains(.series)) }.prefix(size))
    }

    /// Every genre of the movie and show libraries, by name: a tile narrows by name, which Plex
    /// takes in every section, and a genre has no picture of its own.
    func getGenres(userID: String) async throws -> [NamedItem] {
        let libraries = try await getLibraries(userID: userID)
        var seen = Set<String>()
        var genres: [NamedItem] = []
        for library in libraries where library.type == .movies || library.type == .tvshows {
            guard let key = PlexSectionID.key(of: library.id) else { continue }
            let entries = (try? await client.send(PlexRequest("/library/sections/\(key)/genre"),
                                                  as: PlexMediaContainerDTO.self).directories) ?? []
            for name in entries.compactMap({ PlexMapping.nonEmpty($0.title) }) where seen.insert(name.lowercased()).inserted {
                genres.append(NamedItem(id: name, name: name))
            }
        }
        return genres
    }

    /// The server's own Home rows that Sodalite has no row of its own for. Continue Watching, On
    /// Deck and the Recently Added rows are Sodalite's; playlists, music and photos are not offered
    /// on Plex yet. A row's id is its `hubIdentifier`, which stays the same when its `key` moves.
    func serverSections() async throws -> [ServerSection] {
        let hubs = try await client.send(PlexRequest("/hubs"), as: PlexMediaContainerDTO.self).hubs
        var sections: [ServerSection] = []
        for hub in hubs {
            guard let id = PlexMapping.nonEmpty(hub.hubIdentifier), let key = PlexMapping.nonEmpty(hub.key),
                  let title = PlexMapping.nonEmpty(hub.title), !Self.isOwnRow(hub) else { continue }
            catalog.hubKeys[id] = key
            sections.append(ServerSection(id: id, title: title))
        }
        return sections
    }

    func serverSectionItems(id: String, limit: Int) async throws -> Page<MediaItem> {
        if catalog.hubKeys[id] == nil { _ = try await serverSections() }
        guard let key = catalog.hubKeys[id],
              let components = URLComponents(string: key) else { return Page(items: [], total: 0) }
        let size = max(limit, 1)
        var query = (components.queryItems ?? []).filter {
            $0.name != "count" && !$0.name.hasPrefix("X-Plex-Container")
        }
        query.append(URLQueryItem(name: "count", value: String(size)))
        query.append(URLQueryItem(name: "includeGuids", value: "1"))
        query += PlexQueryEncoding.pageItems(start: 0, limit: size)
        let answer = try await client.send(PlexRequest(components.path, query: query), as: PlexMediaContainerDTO.self)
        let items = answer.metadata.map { $0.toMediaItem() }
        return Page(items: items, total: answer.totalSize ?? items.count)
    }

    private static func isOwnRow(_ hub: PlexHubDTO) -> Bool {
        // `home.movies.recent`, `home.television.recent`, a section's `movie.recentlyadded.1`; a
        // `recentlyreleased` row is the server's own.
        let id = (hub.hubIdentifier ?? "").lowercased()
        if id.contains("continue") || id.contains("ondeck") || id.hasSuffix(".recent")
            || id.contains("recentlyadded") || id.contains("playlist") {
            return true
        }
        return ["album", "artist", "track", "photo", "playlist"].contains(hub.type ?? "")
    }
}

/// The reads both services share, and what they learned about the server.
@MainActor
final class PlexCatalog {
    /// Most hits a search or a provider lookup reads.
    static let candidateLimit = 25

    let client: PlexClient
    /// Each library's kind from the last `library/sections` answer.
    var sectionTypes: [String: LibraryType] = [:]
    /// Each Home hub's `key`, by its identifier, from the last `/hubs` answer.
    var hubKeys: [String: String] = [:]
    /// What kind of item an id is, so a query under it knows its scope. An item's kind never changes.
    private var kinds: [String: MediaKind] = [:]

    init(client: PlexClient) {
        self.client = client
    }

    func items(query: MediaQuery) async throws -> Page<MediaItem> {
        if let ids = query.ids, !ids.isEmpty {
            let path = "/library/metadata/" + ids.joined(separator: ",")
            let items = try await client.send(PlexRequest(path), as: PlexMediaContainerDTO.self).metadata.map { $0.toMediaItem() }
            return Page(items: items, total: items.count)
        }
        if let term = query.search, !term.isEmpty {
            return try await search(term: term, query: query)
        }
        let scope = try await scope(of: query)
        let encoded = PlexQueryEncoding.encode(query, scope: scope)
        PlexQueryEncoding.noteDropped(encoded.dropped)
        if encoded.unanswerable { return Page(items: [], total: 0) }
        if let bound = encoded.letterBound {
            // Only a section answers `firstCharacter`; without a count the rail does not jump.
            guard encoded.request.path.hasSuffix("/firstCharacter") else { throw BackendFeatureUnavailable() }
            let letters = try await client.send(encoded.request, as: PlexMediaContainerDTO.self).directories
            return Page(items: [], total: bound.count(in: letters))
        }
        let answer = try await client.send(encoded.request, as: PlexMediaContainerDTO.self)
        if encoded.countOnly { return Page(items: [], total: answer.totalSize ?? answer.size) }
        var page = answer.toPage()
        if let kinds = query.kinds, !kinds.isEmpty, scope == .library(sectionKey: nil) || isChildren(scope) {
            page.items = page.items.filter { kinds.contains($0.kind) }
        }
        return page
    }

    private func isChildren(_ scope: PlexQueryScope) -> Bool {
        if case .children = scope { return true }
        if case .collection = scope { return true }
        return false
    }

    /// Plex's own search, one hub per kind, flattened in its order and narrowed to the asked kinds.
    func search(term: String, query: MediaQuery) async throws -> Page<MediaItem> {
        let limit = query.page.limit ?? Self.candidateLimit
        let request = PlexQueryEncoding.searchRequest(term: term, limit: limit,
                                                      sectionKey: PlexSectionID.key(of: query.parent))
        let hubs = try await client.send(request, as: PlexMediaContainerDTO.self).hubs
        let wanted = Set(query.kinds ?? [.movie, .series, .episode])
        let items = hubs.filter { ["movie", "show", "episode"].contains($0.type ?? "") }
            .flatMap(\.metadata).map { $0.toMediaItem() }
            .filter { wanted.contains($0.kind) }
        return Page(items: items, total: items.count)
    }

    /// Where a query reads from. A section id carries its prefix; any other parent is an item, whose
    /// kind decides (one read the first time an id is seen).
    func scope(of query: MediaQuery) async throws -> PlexQueryScope {
        guard let parent = query.parent else { return .library(sectionKey: nil) }
        if let key = PlexSectionID.key(of: parent) { return .library(sectionKey: key) }
        let kind = try await kind(of: parent)
        let kinds = query.kinds ?? []
        switch kind {
        case .series:
            let wantsSeasons = !kinds.isEmpty && kinds.allSatisfy { $0 == .season }
            return query.recursive && !wantsSeasons ? .show(parent) : .children(parent)
        case .season:
            return .season(parent)
        case .boxSet:
            return .collection(parent)
        default:
            return .children(parent)
        }
    }

    func kind(of id: String) async throws -> MediaKind {
        if let known = kinds[id] { return known }
        let item = try await client.send(PlexRequest("/library/metadata/\(id)"), as: PlexMediaContainerDTO.self).metadata.first
        let kind = MediaKind(plex: item?.type)
        kinds[id] = kind
        return kind
    }

    func remember(_ items: [MediaItem]) {
        for item in items { kinds[item.id] = item.kind }
    }
}

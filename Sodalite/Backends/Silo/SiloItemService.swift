import Foundation

/// Detail, seasons, episodes, extras, similar titles, people, box sets and the viewer's own writes
/// on Silo.
@MainActor
final class SiloItemService: ItemsBackend {
    private let client: SiloClient
    private let catalog: SiloCatalog
    private let userState: SiloUserStateService
    private let watchStore: SiloWatchStore
    /// The newest `catalog/items/{id}` read per item. The detail page asks for the item, its trailers
    /// and its extras, and all three come out of that one answer.
    private var itemReads: [String: (started: ContinuousClock.Instant, read: Task<SiloCatalogItemDTO, Error>)] = [:]
    /// How long trailers and extras take a read that is already there. A detail read never does,
    /// because a played or favorite write since then changed its answer.
    private static let itemReadReuse: Duration = .seconds(60)

    init(catalog: SiloCatalog, userState: SiloUserStateService? = nil, watchStore: SiloWatchStore? = nil) {
        self.client = catalog.client
        self.catalog = catalog
        self.userState = userState ?? SiloUserStateService(client: catalog.client)
        self.watchStore = watchStore ?? SiloWatchStore(client: catalog.client)
    }

    /// A movie's or an episode's detail also carries what only the watch answer has: the tracks of
    /// every version (the page's audio and subtitle pickers), the chapters and the seek previews
    /// (the player's enrichment reads this). The two reads run side by side, and a failed watch
    /// read leaves those fields unasked, never the detail.
    func getItemDetail(userID: String, itemID: String) async throws -> MediaItem {
        // The watch read and the preview manifests behind it run beside the detail read, so the page
        // waits for the slower of the two, not for their sum.
        async let detailRead = detailDTO(itemID, fresh: true)
        async let watchRead = watchAndManifests(itemID)
        var item = try await detailRead.toMediaItem()
        guard item.kind == .movie || item.kind == .episode, let (watch, manifests) = await watchRead else { return item }
        let versions = watch.versions?.values ?? []
        let byFile = Dictionary(versions.map { ($0.fileId.value, $0) }, uniquingKeysWith: { first, _ in first })
        if let detailVersions = item.versions, !detailVersions.isEmpty {
            item.versions = detailVersions.map { version in
                byFile[version.id].map { version.replacingTracks(SiloMediaMapping.tracks($0)) } ?? version
            }
        } else {
            item.versions = SiloMediaMapping.versions(watch)
        }
        let primary = versions.first { $0.fileId.value == watch.userData?.lastFileId } ?? versions.first
        item.chapters = primary.map(SiloMediaMapping.chapters) ?? []
        let renditions = manifests.compactMapValues { SiloMediaMapping.rendition($0).map { [$0] } }
        item.trickplay = renditions.isEmpty ? nil : renditions
        return item
    }

    /// Silo lists a title's own trailer files among its extras.
    func getLocalTrailers(userID: String, itemID: String) async throws -> [MediaItem] {
        try await detailDTO(itemID, fresh: false).trailerItems
    }

    func getSpecialFeatures(userID: String, itemID: String) async throws -> [MediaItem] {
        try await detailDTO(itemID, fresh: false).specialFeatureItems
    }

    func getSeasons(seriesID: String, userID: String) async throws -> Page<MediaItem> {
        let seasons = try await client.send(SiloQueryEncoding.seasonsRequest(seriesID: seriesID), as: SiloSeasonCollectionDTO.self)
            .items.map { $0.toMediaItem(seriesID: seriesID, seriesName: nil) }
        return Page(items: seasons, total: seasons.count)
    }

    /// Silo answers a season's episodes in one list, unpaged.
    func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> Page<MediaItem> {
        let episodes = try await client.send(SiloQueryEncoding.episodesRequest(seasonID: seasonID), as: SiloEpisodeCollectionDTO.self)
            .items.map { $0.toMediaItem(seriesID: seriesID, seasonID: seasonID) }
        return Page(items: episodes, total: episodes.count)
    }

    func getSimilarItems(itemID: String, userID: String, limit: Int) async throws -> Page<MediaItem> {
        try await client.send(SiloQueryEncoding.similarRequest(itemID: itemID, limit: limit), as: SiloCatalogPageDTO.self)
            .toPage()
    }

    func getPlaylistItems(playlistID: String, userID: String, startIndex: Int, limit: Int) async throws -> Page<MediaItem> {
        throw BackendFeatureUnavailable()
    }

    /// Under a box set (the collection page, `DetailViewModel.loadCollectionItems`), its members:
    /// Silo answers them whole, so a later page is empty. Anything else is the catalog query a
    /// grid runs.
    func getCollectionItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
        guard let boxSet = query.parent.flatMap(SiloBoxSetID.init), query.ids?.isEmpty != false else {
            return try await catalog.items(query: query)
        }
        if case .offset(let start?, _) = query.page, start > 0 { return Page(items: [], total: nil) }
        if case .cursor(.some, _) = query.page { return Page(items: [], total: nil) }
        let members = try await client.send(SiloQueryEncoding.boxSetRequest(boxSet), as: SiloBoxSetDTO.self)
            .items?.values.map { $0.toMediaItem() } ?? []
        return Page(items: members, total: members.count)
    }

    /// The box set a movie belongs to, with its members counted; nil when it is in none.
    func boxSet(containing itemID: String) async throws -> MediaItem? {
        try await client.send(SiloQueryEncoding.boxSetOfItemRequest(itemID: itemID), as: SiloItemBoxSetDTO.self)
            .boxSet?.toMediaItem()
    }

    func findByTmdbID(userID: String, tmdbID: Int, searchTerm: String?) async throws -> MediaItem? {
        try await findByProviderIDs(userID: userID, tmdbID: tmdbID, tvdbID: nil, imdbID: nil,
                                    kinds: [.movie, .series], searchTerm: searchTerm)
    }

    /// A matched title has a deterministic id (`movie-tmdb-603`, `series-tvdb-296762`), so that is
    /// asked first; it answers 404 for a title matched by another provider. Then a title search,
    /// checked on the ids each card carries, the way Jellyfin's lookup verifies its candidates.
    func findByProviderIDs(
        userID: String, tmdbID: Int?, tvdbID: Int?, imdbID: String?, kinds: [MediaKind], searchTerm: String?
    ) async throws -> MediaItem? {
        var qualified: [String] = []
        if let tmdbID { qualified.append("tmdb.\(tmdbID)") }
        if let tvdbID { qualified.append("tvdb.\(tvdbID)") }
        if let imdbID, !imdbID.isEmpty { qualified.append("imdb.\(imdbID)") }
        guard !qualified.isEmpty else { return nil }

        for id in Self.deterministicIDs(tmdbID: tmdbID, tvdbID: tvdbID, imdbID: imdbID, kinds: kinds) {
            if let item = try await catalog.detail(id: id), kinds.contains(item.kind) {
                return item
            }
        }
        guard let searchTerm, !searchTerm.isEmpty else { return nil }
        let candidates = try await catalog.items(query: MediaQuery(
            kinds: kinds, page: .first(Self.candidateLimit), search: searchTerm, fields: .row
        )).items
        for value in qualified {
            if let hit = candidates.first(where: { $0.carriesProviderID(value) }) { return hit }
        }
        return nil
    }

    /// Silo's own id scheme for matched titles (`docs/architecture/deterministic-content-id.md`).
    static func deterministicIDs(tmdbID: Int?, tvdbID: Int?, imdbID: String?, kinds: [MediaKind]) -> [String] {
        var ids: [String] = []
        if kinds.contains(.movie) {
            if let tmdbID { ids.append("movie-tmdb-\(tmdbID)") }
            if let imdbID, !imdbID.isEmpty { ids.append("movie-imdb-\(imdbID)") }
        }
        if kinds.contains(.series), let tvdbID { ids.append("series-tvdb-\(tvdbID)") }
        return ids
    }

    private static let candidateLimit = 25

    func searchPersons(userID: String, name: String, limit: Int) async throws -> [MediaItem] {
        try await client.send(SiloQueryEncoding.peopleRequest(name: name, limit: limit), as: SiloPersonCollectionDTO.self)
            .items.map { $0.toMediaItem() }
    }

    func setFavorite(userID: String, itemID: String, isFavorite: Bool) async throws {
        try await userState.setFavorite(itemID: itemID, isFavorite: isFavorite)
    }

    func setPlayed(userID: String, itemID: String, isPlayed: Bool) async throws {
        try await userState.setPlayed(itemID: itemID, isPlayed: isPlayed)
    }

    func setRating(userID: String, itemID: String, rating: Double?) async throws {
        try await userState.setRating(itemID: itemID, rating: rating)
    }

    func clearPlaybackPosition(userID: String, itemID: String) async throws {
        try await userState.clearPosition(itemID: itemID)
    }

    /// Silo never deletes media (a non-goal of the project), and `mediaDeletion` is off.
    func deleteItem(itemID: String) async throws { throw BackendFeatureUnavailable() }

    /// nil when the watch read fails; a manifest that fails is left out.
    private func watchAndManifests(_ itemID: String) async -> (SiloWatchDTO, [String: SiloTrickplayDTO])? {
        guard let watch = try? await watchStore.watch(itemID: itemID) else { return nil }
        return (watch, await watchStore.manifests(itemID: itemID, watch: watch))
    }

    /// `fresh: false` takes a read of the last minute, finished or still running, unless it failed.
    private func detailDTO(_ itemID: String, fresh: Bool) async throws -> SiloCatalogItemDTO {
        let now = ContinuousClock.now
        itemReads = itemReads.filter { now - $0.value.started < Self.itemReadReuse }
        if !fresh, let kept = itemReads[itemID], let dto = try? await kept.read.value { return dto }
        let client = client
        let read = Task { try await client.send(SiloQueryEncoding.itemRequest(id: itemID), as: SiloCatalogItemDTO.self) }
        itemReads[itemID] = (now, read)
        return try await read.value
    }
}

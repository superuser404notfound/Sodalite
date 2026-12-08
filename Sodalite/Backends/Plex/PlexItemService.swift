import Foundation

/// Detail, seasons, episodes, extras, similar titles and collections on a Plex Media Server, and the
/// viewer's writes (played, rating, resume point). Plex has no favorites at all
/// (`capabilities.favorites` is off).
@MainActor
final class PlexItemService: ItemsBackend {
    private let catalog: PlexCatalog
    private var client: PlexClient { catalog.client }
    /// The newest detail read per item. The detail page asks for the item, its trailers and its
    /// extras, and all three come out of that one answer.
    private var detailReads: [String: (started: ContinuousClock.Instant, read: Task<PlexMetadataDTO?, Error>)] = [:]
    /// How long trailers and extras take a read that is already there. A detail read never does,
    /// because a played or rating write since then changed its answer.
    private static let detailReuse: Duration = .seconds(60)

    init(catalog: PlexCatalog) {
        self.catalog = catalog
    }

    func getItemDetail(userID: String, itemID: String) async throws -> MediaItem {
        guard let detail = try await detailDTO(itemID, fresh: true) else { throw APIError.httpError(statusCode: 404, data: Data()) }
        let item = detail.toMediaItem(isDetail: true)
        catalog.remember([item])
        return item
    }

    func getLocalTrailers(userID: String, itemID: String) async throws -> [MediaItem] {
        try await detailDTO(itemID, fresh: false)?.trailers ?? []
    }

    func getSpecialFeatures(userID: String, itemID: String) async throws -> [MediaItem] {
        try await detailDTO(itemID, fresh: false)?.specialFeatures ?? []
    }

    func getSeasons(seriesID: String, userID: String) async throws -> Page<MediaItem> {
        let seasons = try await children(of: seriesID).filter { $0.kind == .season }
        return Page(items: seasons, total: seasons.count)
    }

    /// Plex answers a season's episodes in one list.
    func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> Page<MediaItem> {
        let episodes = try await children(of: seasonID).filter { $0.kind == .episode }
        return Page(items: episodes, total: episodes.count)
    }

    func getSimilarItems(itemID: String, userID: String, limit: Int) async throws -> Page<MediaItem> {
        let request = PlexRequest("/library/metadata/\(itemID)/similar", query: [
            URLQueryItem(name: "count", value: String(max(limit, 1))),
            URLQueryItem(name: "includeGuids", value: "1"),
        ])
        let items = try await client.send(request, as: PlexMediaContainerDTO.self).metadata.map { $0.toMediaItem() }
        let kept = Array(items.prefix(max(limit, 0)))
        return Page(items: kept, total: kept.count)
    }

    /// Plex playlists are not offered yet (`capabilities.playlists` is off).
    func getPlaylistItems(playlistID: String, userID: String, startIndex: Int, limit: Int) async throws -> Page<MediaItem> {
        throw BackendFeatureUnavailable()
    }

    /// A search, a collection's members or any other list: the same reads a grid runs.
    func getCollectionItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
        try await catalog.items(query: query)
    }

    func findByTmdbID(userID: String, tmdbID: Int, searchTerm: String?) async throws -> MediaItem? {
        try await findByProviderIDs(userID: userID, tmdbID: tmdbID, tvdbID: nil, imdbID: nil,
                                    kinds: [.movie, .series], searchTerm: searchTerm)
    }

    /// Plex cannot filter by a provider id, so the title narrows the candidates and each one is
    /// checked on the ids it carries (`includeGuids`), the way Jellyfin's lookup verifies its own.
    /// Without a title there is nothing to narrow by, and the answer is nil.
    func findByProviderIDs(
        userID: String, tmdbID: Int?, tvdbID: Int?, imdbID: String?, kinds: [MediaKind], searchTerm: String?
    ) async throws -> MediaItem? {
        var qualified: [String] = []
        if let tmdbID { qualified.append("tmdb.\(tmdbID)") }
        if let tvdbID { qualified.append("tvdb.\(tvdbID)") }
        if let imdbID, !imdbID.isEmpty { qualified.append("imdb.\(imdbID)") }
        guard !qualified.isEmpty, let searchTerm, !searchTerm.isEmpty else { return nil }
        var query = MediaQuery(kinds: kinds, page: .first(PlexCatalog.candidateLimit), fields: .row)
        query.search = searchTerm
        let encoded = PlexQueryEncoding.encode(query, scope: .library(sectionKey: nil))
        guard !encoded.unanswerable else { return nil }
        let candidates = try await client.send(encoded.request, as: PlexMediaContainerDTO.self).metadata.map { $0.toMediaItem() }
        for value in qualified {
            if let hit = candidates.first(where: { kinds.contains($0.kind) && $0.carriesProviderID(value) }) { return hit }
        }
        return nil
    }

    /// People on Plex are tags of the titles they are credited on; a person's page lists them by
    /// that tag (`actor=`), and there is no list of people to search.
    func searchPersons(userID: String, name: String, limit: Int) async throws -> [MediaItem] { [] }

    /// Plex has no favorites; the action is never offered (`capabilities.favorites` is off).
    func setFavorite(userID: String, itemID: String, isFavorite: Bool) async throws { throw BackendFeatureUnavailable() }

    func setPlayed(userID: String, itemID: String, isPlayed: Bool) async throws {
        try await write(PlexUserStateEncoding.playedRequest(itemID: itemID, isPlayed: isPlayed), for: itemID)
    }

    func setRating(userID: String, itemID: String, rating: Double?) async throws {
        try await write(PlexUserStateEncoding.ratingRequest(itemID: itemID, rating: rating), for: itemID)
    }

    /// An item that was played keeps its mark: the unscrobble that drops the resume point drops that
    /// too, so a scrobble puts it back right after. The pair is not atomic (a failure between the two
    /// leaves the item unplayed, which is why the scrobble is retried once), and the play count
    /// collapses to 1 because Plex has no route that clears only the offset (measured, PMS 1.43).
    func clearPlaybackPosition(userID: String, itemID: String) async throws {
        let wasPlayed = ((try await detailDTO(itemID, fresh: true))?.viewCount ?? 0) > 0
        let requests = PlexUserStateEncoding.clearPositionRequests(itemID: itemID, wasPlayed: wasPlayed)
        try await write(requests[0], for: itemID)
        for request in requests.dropFirst() {
            do {
                try await write(request, for: itemID)
            } catch {
                try await write(request, for: itemID)
            }
        }
    }

    /// After a metadata write, so trailers and extras do not answer from the read before it.
    func forgetDetail(_ itemID: String) {
        detailReads[itemID] = nil
    }

    private func write(_ request: PlexRequest, for itemID: String) async throws {
        defer { detailReads[itemID] = nil }
        try await client.send(request)
    }

    /// `mediaDeletion` is off on Plex.
    func deleteItem(itemID: String) async throws { throw BackendFeatureUnavailable() }

    private func children(of id: String) async throws -> [MediaItem] {
        let request = PlexRequest("/library/metadata/\(id)/children", query: [URLQueryItem(name: "includeGuids", value: "1")])
        let items = try await client.send(request, as: PlexMediaContainerDTO.self).metadata.map { $0.toMediaItem() }
        catalog.remember(items)
        return items
    }

    /// `fresh: false` takes a read of the last minute, finished or still running, unless it failed.
    private func detailDTO(_ itemID: String, fresh: Bool) async throws -> PlexMetadataDTO? {
        let now = ContinuousClock.now
        detailReads = detailReads.filter { now - $0.value.started < Self.detailReuse }
        if !fresh, let kept = detailReads[itemID], let dto = try? await kept.read.value { return dto }
        let client = client
        let read = Task { try await client.send(PlexQueryEncoding.detailRequest(id: itemID), as: PlexMediaContainerDTO.self).metadata.first }
        detailReads[itemID] = (now, read)
        return try await read.value
    }
}

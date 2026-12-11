import Foundation

/// The active session's library, read at every call. A view model built once keeps working when
/// the live backend is rebuilt for a server of another kind (a Silo sign-in after a Jellyfin one),
/// where a service taken at construction would keep talking to the backend that was thrown away.
final class ActiveLibraryBackend: LibraryBackend {
    private let resolve: @MainActor () -> LibraryBackend

    init(_ resolve: @escaping @MainActor () -> LibraryBackend) {
        self.resolve = resolve
    }

    func getLibraries(userID: String) async throws -> [MediaLibrary] {
        try await resolve().getLibraries(userID: userID)
    }

    func getItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
        try await resolve().getItems(userID: userID, query: query)
    }

    func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> Page<MediaItem> {
        try await resolve().getResumeItems(userID: userID, mediaType: mediaType, limit: limit)
    }

    func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> Page<MediaItem> {
        try await resolve().getNextUp(userID: userID, seriesID: seriesID, limit: limit, rewatching: rewatching)
    }

    func getLatestMedia(userID: String, parentID: String?, kinds: [MediaKind]?, limit: Int) async throws -> [MediaItem] {
        try await resolve().getLatestMedia(userID: userID, parentID: parentID, kinds: kinds, limit: limit)
    }

    func getGenres(userID: String) async throws -> [NamedItem] {
        try await resolve().getGenres(userID: userID)
    }

    func getUpcoming(userID: String, limit: Int) async throws -> [MediaItem] {
        try await resolve().getUpcoming(userID: userID, limit: limit)
    }

    func setSeriesDropped(seriesID: String, dropped: Bool) async throws {
        try await resolve().setSeriesDropped(seriesID: seriesID, dropped: dropped)
    }

    func serverSections() async throws -> [ServerSection] {
        try await resolve().serverSections()
    }

    func serverSectionItems(id: String, limit: Int) async throws -> Page<MediaItem> {
        try await resolve().serverSectionItems(id: id, limit: limit)
    }

    func getFilterFacets(userID: String, query: MediaQuery) async throws -> ServerFacets {
        try await resolve().getFilterFacets(userID: userID, query: query)
    }

    func lastPlayedEpisode(userID: String, seriesID: String) async throws -> MediaItem? {
        try await resolve().lastPlayedEpisode(userID: userID, seriesID: seriesID)
    }

    var pagesByOffset: Bool { resolve().pagesByOffset }
}

/// The active session's items service, read at every call, for the same reason as
/// `ActiveLibraryBackend`.
final class ActiveItemsBackend: ItemsBackend {
    private let resolve: @MainActor () -> ItemsBackend

    init(_ resolve: @escaping @MainActor () -> ItemsBackend) {
        self.resolve = resolve
    }

    func getCollectionItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
        try await resolve().getCollectionItems(userID: userID, query: query)
    }

    func findByProviderIDs(
        userID: String, tmdbID: Int?, tvdbID: Int?, imdbID: String?, kinds: [MediaKind], searchTerm: String?
    ) async throws -> MediaItem? {
        try await resolve().findByProviderIDs(userID: userID, tmdbID: tmdbID, tvdbID: tvdbID, imdbID: imdbID,
                                               kinds: kinds, searchTerm: searchTerm)
    }

    func getItemDetail(userID: String, itemID: String) async throws -> MediaItem {
        try await resolve().getItemDetail(userID: userID, itemID: itemID)
    }

    func getLocalTrailers(userID: String, itemID: String) async throws -> [MediaItem] {
        try await resolve().getLocalTrailers(userID: userID, itemID: itemID)
    }

    func getSpecialFeatures(userID: String, itemID: String) async throws -> [MediaItem] {
        try await resolve().getSpecialFeatures(userID: userID, itemID: itemID)
    }

    func getSeasons(seriesID: String, userID: String) async throws -> Page<MediaItem> {
        try await resolve().getSeasons(seriesID: seriesID, userID: userID)
    }

    func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> Page<MediaItem> {
        try await resolve().getEpisodes(seriesID: seriesID, seasonID: seasonID, userID: userID)
    }

    func getSimilarItems(itemID: String, userID: String, limit: Int) async throws -> Page<MediaItem> {
        try await resolve().getSimilarItems(itemID: itemID, userID: userID, limit: limit)
    }

    func getPlaylistItems(playlistID: String, userID: String, startIndex: Int, limit: Int) async throws -> Page<MediaItem> {
        try await resolve().getPlaylistItems(playlistID: playlistID, userID: userID, startIndex: startIndex, limit: limit)
    }

    func setFavorite(userID: String, itemID: String, isFavorite: Bool) async throws {
        try await resolve().setFavorite(userID: userID, itemID: itemID, isFavorite: isFavorite)
    }

    func setPlayed(userID: String, itemID: String, isPlayed: Bool) async throws {
        try await resolve().setPlayed(userID: userID, itemID: itemID, isPlayed: isPlayed)
    }

    func setRating(userID: String, itemID: String, rating: Double?) async throws {
        try await resolve().setRating(userID: userID, itemID: itemID, rating: rating)
    }

    func clearPlaybackPosition(userID: String, itemID: String) async throws {
        try await resolve().clearPlaybackPosition(userID: userID, itemID: itemID)
    }

    func findByTmdbID(userID: String, tmdbID: Int, searchTerm: String?) async throws -> MediaItem? {
        try await resolve().findByTmdbID(userID: userID, tmdbID: tmdbID, searchTerm: searchTerm)
    }

    func searchPersons(userID: String, name: String, limit: Int) async throws -> [MediaItem] {
        try await resolve().searchPersons(userID: userID, name: name, limit: limit)
    }

    func deleteItem(itemID: String) async throws {
        try await resolve().deleteItem(itemID: itemID)
    }
}

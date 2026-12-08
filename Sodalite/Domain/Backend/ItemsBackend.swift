import Foundation

/// `MovieCatalogQuerying` (getCollectionItems / findByProviderIDs) is inherited: resolving a replaced
/// movie needs those two and nothing else, and a narrow face keeps it testable.
protocol ItemsBackend: MovieCatalogQuerying {
    func getItemDetail(userID: String, itemID: String) async throws -> MediaItem
    /// Local trailers; bare array response (not the {Items:[...]} envelope), possibly empty.
    func getLocalTrailers(userID: String, itemID: String) async throws -> [MediaItem]
    /// Extras (clips, featurettes, deleted scenes, ...); bare array response, possibly empty.
    func getSpecialFeatures(userID: String, itemID: String) async throws -> [MediaItem]
    func getSeasons(seriesID: String, userID: String) async throws -> Page<MediaItem>
    func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> Page<MediaItem>
    func getSimilarItems(itemID: String, userID: String, limit: Int) async throws -> Page<MediaItem>
    /// One page of a playlist in its stored order.
    func getPlaylistItems(playlistID: String, userID: String, startIndex: Int, limit: Int) async throws -> Page<MediaItem>
    func setFavorite(userID: String, itemID: String, isFavorite: Bool) async throws
    func setPlayed(userID: String, itemID: String, isPlayed: Bool) async throws
    /// The viewer's own rating, 0 to 10; nil clears it. A backend may round (Plex: whole points, 0 clears).
    func setRating(userID: String, itemID: String, rating: Double?) async throws
    /// Forgets the resume position, which takes the item out of Continue Watching; played state stays.
    func clearPlaybackPosition(userID: String, itemID: String) async throws
    /// Resolves a library item by TMDB id; first verified match or nil. `searchTerm` narrows the candidate set (see findByProviderIDs).
    func findByTmdbID(userID: String, tmdbID: Int, searchTerm: String?) async throws -> MediaItem?
    /// People matching a name, carrying ProviderIds so the caller can tell same-named people apart. People live in their own namespace, so an /Items search never returns them.
    func searchPersons(userID: String, name: String, limit: Int) async throws -> [MediaItem]
    func deleteItem(itemID: String) async throws
}

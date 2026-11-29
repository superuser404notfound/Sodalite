import Foundation

protocol MusicBackend: Sendable {
    /// All music albums on the server, sorted by name.
    func getAlbums(userID: String) async throws -> [MediaItem]
    /// Tracks in an album, sorted by disc then track number.
    func getSongs(userID: String, albumID: String) async throws -> [MediaItem]
    /// Every track in the server's music libraries, name-sorted, capped at `limit`.
    ///
    /// The album grid's fallback, and the only route to a track that belongs to no album. Jellyfin
    /// builds `MusicAlbum` from folder boundaries rather than from the tracks' `Album` tag, so a
    /// library whose files sit in one flat folder holds `Audio` items and no albums at all, and this
    /// app reached music through albums exclusively (Sodalite#88).
    func getAllSongs(userID: String, limit: Int) async throws -> [MediaItem]
    /// True when at least one library has collectionType "music".
    func hasMusicLibrary(userID: String) async throws -> Bool
}

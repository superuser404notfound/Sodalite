import Foundation

/// Music on a Plex Media Server, in the shape the app's music screens know from Jellyfin: albums and
/// their tracks. Plex keeps artists (type 8) above albums (9) and tracks (10); the app has no artist
/// screen, so an artist only lends its name to the albums and tracks under it.
@MainActor
final class PlexMusicService: MusicBackend {
    private let client: PlexClient
    private let library: PlexLibraryService

    init(client: PlexClient, library: PlexLibraryService) {
        self.client = client
        self.library = library
    }

    /// `type=9` over every `artist` section, merged and sorted by sort title.
    func getAlbums(userID: String) async throws -> [MediaItem] {
        var albums: [MediaItem] = []
        for key in try await library.sectionKeys(of: .music, userID: userID) {
            let request = PlexRequest("/library/sections/\(key)/all", query: [URLQueryItem(name: "type", value: "9")])
            albums += try await client.send(request, as: PlexMediaContainerDTO.self).metadata.map { $0.toMediaItem() }
        }
        return albums.filter { $0.kind == .musicAlbum }.sorted(by: Self.byName)
    }

    /// The album's children by disc (`parentIndex`), then track (`index`), then title; a track without
    /// a number goes last on its disc.
    func getSongs(userID: String, albumID: String) async throws -> [MediaItem] {
        let tracks = try await client.send(PlexRequest("/library/metadata/\(albumID)/children"), as: PlexMediaContainerDTO.self)
            .metadata.map { $0.toMediaItem() }.filter { $0.kind == .audio }
        return tracks.sorted { a, b in
            let discA = a.parentIndexNumber ?? 0, discB = b.parentIndexNumber ?? 0
            if discA != discB { return discA < discB }
            let trackA = a.indexNumber ?? Int.max, trackB = b.indexNumber ?? Int.max
            if trackA != trackB { return trackA < trackB }
            return Self.byName(a, b)
        }
    }

    /// `type=10` per section, each capped by the server, merged and capped again.
    func getAllSongs(userID: String, limit: Int) async throws -> [MediaItem] {
        var tracks: [MediaItem] = []
        var available = 0
        for key in try await library.sectionKeys(of: .music, userID: userID) {
            let request = PlexRequest("/library/sections/\(key)/all", query: [
                URLQueryItem(name: "type", value: "10"), URLQueryItem(name: "sort", value: "titleSort"),
            ] + PlexQueryEncoding.pageItems(start: 0, limit: limit))
            let answer = try await client.send(request, as: PlexMediaContainerDTO.self)
            let page = answer.metadata.map { $0.toMediaItem() }.filter { $0.kind == .audio }
            tracks += page
            available += answer.totalSize ?? page.count
        }
        let shown = Array(tracks.sorted(by: Self.byName).prefix(max(limit, 0)))
        // A cap that stays quiet reads as "this is everything" (Sodalite#88).
        if available > shown.count {
            LogTap.shared.note("[music] all songs: showing \(shown.count) of \(available), capped at \(limit)")
        }
        return shown
    }

    func hasMusicLibrary(userID: String) async throws -> Bool {
        try await !library.sectionKeys(of: .music, userID: userID).isEmpty
    }

    /// By the sort title where Plex has one ("Test Signals" for "The Test Signals").
    private static func byName(_ a: MediaItem, _ b: MediaItem) -> Bool {
        (a.sortName ?? a.name).compare(b.sortName ?? b.name, options: [.caseInsensitive, .diacriticInsensitive, .numeric],
                                       locale: .current) == .orderedAscending
    }
}

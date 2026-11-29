import Foundation
@testable import Sodalite

/// `PlayerArtworkURLTests` pins the player's artwork strings by base address. These run them through
/// a real Jellyfin backend on that address, the path the player takes.
@MainActor
extension PlayerArtwork {
    private static func backend(_ baseURL: URL) -> JellyfinBackend {
        let client = JellyfinClient()
        client.baseURL = baseURL
        return JellyfinBackend(client: client)
    }

    static func episodeThumbnailURL(for item: MediaItem, baseURL: URL) -> URL? {
        episodeThumbnailURL(for: item, backend: backend(baseURL))
    }

    static func remoteViewArtworkURL(for item: MediaItem, baseURL: URL) -> URL? {
        remoteViewArtworkURL(for: item, backend: backend(baseURL))
    }

    static func remoteViewBackdropURL(for item: MediaItem, baseURL: URL) -> URL? {
        remoteViewBackdropURL(for: item, backend: backend(baseURL))
    }

    static func nowPlayingURL(for item: MediaItem, baseURL: URL, usesSeriesPoster: Bool) -> URL? {
        nowPlayingURL(for: item, backend: backend(baseURL), usesSeriesPoster: usesSeriesPoster)
    }
}

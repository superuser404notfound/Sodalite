import Foundation

/// What kind of library a server view is. The Jellyfin `CollectionType` mapping lives in
/// `JellyfinQueryEncoding.swift`.
nonisolated enum LibraryType: Codable, Hashable, Sendable {
    case movies
    case tvshows
    case music
    case books
    case homevideos
    case boxsets
    case playlists
    /// Movies and shows in one library.
    case mixed
    case unknown
}

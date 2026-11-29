import Foundation

/// What an item is. One case per kind the app tells apart; anything else a server sends is `unknown`.
nonisolated enum MediaKind: String, Codable, Hashable, Sendable {
    case movie
    case series
    case season
    case episode
    case musicAlbum
    case audio
    case boxSet
    case collectionFolder
    case folder
    case playlist
    case tvChannel
    /// A file in a home-video library, and an extra: the server gives it no richer kind.
    case video
    case unknown

    /// A kind a later build added reads as `unknown`, so a stored item stays readable.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = MediaKind(rawValue: raw) ?? .unknown
    }
}

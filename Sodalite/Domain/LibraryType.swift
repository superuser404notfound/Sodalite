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

    // Written by hand to keep the shape the synthesized coding used (`{"movies":{}}`), which stored
    // items and caches already hold, while reading a case a later build added as `unknown`.
    private struct CaseKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private static let byName: [String: LibraryType] = [
        "movies": .movies, "tvshows": .tvshows, "music": .music, "books": .books,
        "homevideos": .homevideos, "boxsets": .boxsets, "playlists": .playlists, "mixed": .mixed,
        "unknown": .unknown,
    ]

    private var name: String {
        switch self {
        case .movies: "movies"
        case .tvshows: "tvshows"
        case .music: "music"
        case .books: "books"
        case .homevideos: "homevideos"
        case .boxsets: "boxsets"
        case .playlists: "playlists"
        case .mixed: "mixed"
        case .unknown: "unknown"
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CaseKey.self)
        self = container.allKeys.count == 1 ? Self.byName[container.allKeys[0].stringValue] ?? .unknown : .unknown
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CaseKey.self)
        _ = container.nestedContainer(keyedBy: CaseKey.self, forKey: CaseKey(stringValue: name))
    }
}

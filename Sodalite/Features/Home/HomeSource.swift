import Foundation

/// One server a Home row is fetched from: the active one, or in a combined Home a secondary
/// (Sodalite#85).
struct HomeSource: Sendable {
    let serverID: String
    let serverName: String
    let userID: String
    let libraryService: LibraryBackend
    let isActive: Bool
    /// The server keeps playlists, so the Playlists row asks it (`BackendCapabilities.playlists`).
    var offersPlaylists: Bool = true
    /// The server keeps favorites (`BackendCapabilities.favorites`). Plex does not, and the Favorites
    /// rows and tab go away with the last server that had them.
    var offersFavorites: Bool = true
    /// The server pages by position. Without it a combined grid follows the server's cursor. Read
    /// off the library itself, so no source can claim offsets its server does not have.
    var pagesByOffset: Bool { libraryService.pagesByOffset }
}

extension [HomeSource] {
    /// Whether Favorites has anything to ask: some server keeps them. An empty list says nothing yet,
    /// so the rows stay.
    var offersFavorites: Bool { isEmpty || contains { $0.offersFavorites } }
}

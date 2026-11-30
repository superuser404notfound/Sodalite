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
    /// The server pages by position. Without it a combined grid follows the server's cursor
    /// (`BackendCapabilities.offsetPaging`).
    var pagesByOffset: Bool = true
}

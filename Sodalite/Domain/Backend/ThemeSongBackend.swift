import Foundation

/// Sodalite#219: the theme song a detail page plays, from the server's own theme media (a `theme.mp3`
/// next to the item, or what a plugin such as Themerr put there).
@MainActor
protocol ThemeSongBackend {
    /// The item's first theme song (inherited from the series for a season or episode), or nil.
    func themeSong(userID: String, itemID: String) async throws -> ThemeSongTarget?
}

/// One theme song, ready to stream.
nonisolated struct ThemeSongTarget: Equatable, Sendable {
    let songID: String
    let url: URL
}

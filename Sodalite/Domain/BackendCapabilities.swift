import Foundation

/// What a server backend can do, asked by features instead of branching on the server kind.
/// Each backend states its own values; a feature reads the flag it needs.
nonisolated struct BackendCapabilities: Sendable, Hashable {
    var userRating: Bool
    /// Sign in with a code approved on another device.
    var quickSignIn: Bool
    var rewatchingNextUp: Bool
    var runtimeSort: Bool
    var filterSupport: FilterSupport
    var liveTV: Bool
    /// Records live channels. Without it the Live TV tab has no Recordings section.
    var liveRecordings: Bool
    var music: Bool
    var remoteSubtitleSearch: Bool
    var mediaDeletion: Bool
    var prerolls: Bool
    var serverTrickplay: Bool
    var skipSegments: Set<SkipSegmentKind>
    /// Lists page by position. Without it a grid pages forward by cursor, with no jumps.
    var offsetPaging: Bool
    /// Counts the titles before a letter, which is what the alphabet rail jumps by.
    var letterIndex: Bool
    /// Keeps playlists of its own. Without it Home offers no Playlists row for this server.
    var playlists: Bool
    /// Has a favorites list. Without it the favorite action, the Favorites row and the Favorites
    /// tab stay away for this server.
    var favorites: Bool
    /// Ends a profile's session on the server, which "Sign out on all devices" needs. Plex has no
    /// such route, so its profiles sign out per plex.tv account instead.
    var sessionRevocation: Bool
    /// The detail page and the next-episode warm may read a direct-play file's first megabytes before
    /// Play (AetherEngine#551). Silo opens a stream only with a session, so nothing there warms, and
    /// Settings offers no switch for it (Sodalite#277).
    var streamPreload: Bool
}

/// Which detail-page filters a backend applies when asked.
nonisolated struct FilterSupport: Sendable, Hashable {
    var detailFlags: Bool
    var genreNamesAndIDsCombine: Bool

    static let full = FilterSupport(detailFlags: true, genreNamesAndIDsCombine: true)
    static let none = FilterSupport(detailFlags: false, genreNamesAndIDsCombine: false)
}

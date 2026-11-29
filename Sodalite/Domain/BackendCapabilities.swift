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
    var music: Bool
    var remoteSubtitleSearch: Bool
    var mediaDeletion: Bool
    var prerolls: Bool
    var serverTrickplay: Bool
    var skipSegments: Set<SkipSegmentKind>
}

/// Which detail-page filters a backend applies when asked.
nonisolated struct FilterSupport: Sendable, Hashable {
    var detailFlags: Bool
    var genreNamesAndIDsCombine: Bool

    static let full = FilterSupport(detailFlags: true, genreNamesAndIDsCombine: true)
}

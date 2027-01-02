import Foundation

/// What a Silo server offers through `/api/v2`. Live TV without recordings. No
/// music, server-side deletion or pre-rolls; grids page by cursor without the alphabet rail (a ROADMAP Later item). Silo's credits
/// marker feeds the next-episode countdown, not a skip kind, and its `preview` marker has no
/// counterpart here.
nonisolated enum SiloCapabilities {
    static let value = BackendCapabilities(
        userRating: true,
        quickSignIn: true,
        rewatchingNextUp: false,
        runtimeSort: true,
        filterSupport: .none,
        liveTV: true,
        liveRecordings: false,
        music: false,
        remoteSubtitleSearch: true,
        mediaDeletion: false,
        prerolls: false,
        serverTrickplay: true,
        skipSegments: [.intro, .recap],
        offsetPaging: false,
        letterIndex: false,
        playlists: false,
        favorites: true,
        sessionRevocation: true,
        streamPreload: false
    )
}

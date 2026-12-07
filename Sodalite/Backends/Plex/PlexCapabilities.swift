import Foundation

/// What a Plex Media Server offers. No favorites (Plex has none), no Live TV or music yet, no
/// markers without Plex Pass, and nothing that deletes or searches subtitles for Plan 1. Offset
/// paging and the alphabet rail are there (`X-Plex-Container-Start` and `firstCharacter`).
nonisolated enum PlexCapabilities {
    static let value = BackendCapabilities(
        userRating: true,
        quickSignIn: true,
        rewatchingNextUp: false,
        runtimeSort: true,
        // Placeholder until the grid task measures what the detail filters support.
        filterSupport: .none,
        liveTV: false,
        music: false,
        remoteSubtitleSearch: false,
        mediaDeletion: false,
        prerolls: false,
        serverTrickplay: false,
        skipSegments: [],
        offsetPaging: true,
        letterIndex: true,
        playlists: false,
        favorites: false
    )
}

import Foundation

/// What a Plex Media Server offers. No favorites (Plex has none), markers only with Plex Pass on
/// the server, and nothing that deletes subtitles. Music is albums and tracks (`PlexMusicService`),
/// Live TV channels, guide and tuning where the server has a DVR (`PlexLiveTVService`). Offset
/// paging and the alphabet rail are there (`X-Plex-Container-Start` and `firstCharacter`).
nonisolated enum PlexCapabilities {
    static let value = BackendCapabilities(
        userRating: true,
        // Quick Connect is Jellyfin's; the plex.tv code sign-in is its own screen and asks nothing here.
        quickSignIn: false,
        rewatchingNextUp: false,
        runtimeSort: true,
        // Measured: genre names and ids combine (two `genre` keys AND). Trailers, extras, theme
        // songs, 3D and disc kinds have no Plex filter.
        filterSupport: FilterSupport(detailFlags: false, genreNamesAndIDsCombine: true),
        liveTV: true,
        liveRecordings: true,
        music: true,
        remoteSubtitleSearch: true,
        mediaDeletion: false,
        prerolls: false,
        serverTrickplay: true,
        // Credits feed the next-episode countdown whatever this set says, as on Silo. Markers need
        // Plex Pass on the server; without it none arrive and nothing shows.
        skipSegments: [.intro, .commercial],
        offsetPaging: true,
        letterIndex: true,
        playlists: false,
        favorites: false,
        sessionRevocation: false,
        streamPreload: true
    )
}

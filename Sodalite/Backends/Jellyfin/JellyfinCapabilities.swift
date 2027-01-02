import Foundation

/// Capabilities of the servers that speak the Jellyfin API. Emby runs through the same client,
/// so it lives here too.
nonisolated enum JellyfinCapabilities {
    static func `for`(_ kind: ServerKind) -> BackendCapabilities {
        switch kind {
        case .jellyfin: jellyfin
        case .emby: emby
        }
    }

    private static let jellyfin = BackendCapabilities(
        userRating: true,
        quickSignIn: true,
        rewatchingNextUp: true,
        runtimeSort: true,
        filterSupport: .full,
        liveTV: true,
        liveRecordings: true,
        music: true,
        remoteSubtitleSearch: true,
        mediaDeletion: true,
        prerolls: true,
        serverTrickplay: true,
        skipSegments: [.intro, .recap, .commercial],
        offsetPaging: true,
        letterIndex: true,
        playlists: true,
        favorites: true,
        sessionRevocation: true,
        streamPreload: true
    )

    // Emby never returns a Rating and has no Quick Connect. It has no trickplay tiles either, its
    // scrub thumbnails are a BIF file the app does not read. Its markers come out of the chapter
    // list, and Emby 4.10.2 knows only IntroStart, IntroEnd and CreditsStart, so the intro is the
    // one skip kind (credits feed the next-episode card). `EmbyLiveServerTests` pins both answers.
    private static let emby: BackendCapabilities = {
        var caps = jellyfin
        caps.userRating = false
        caps.quickSignIn = false
        caps.serverTrickplay = false
        caps.skipSegments = [.intro]
        return caps
    }()
}

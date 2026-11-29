import Foundation

/// Capabilities of the servers that speak the Jellyfin API. Emby runs through the same client,
/// so it lives here too.
nonisolated enum JellyfinCapabilities {
    static func `for`(_ kind: ServerKind) -> BackendCapabilities {
        let jellyfin = BackendCapabilities(
            userRating: true,
            quickSignIn: true,
            rewatchingNextUp: true,
            runtimeSort: true,
            filterSupport: .full,
            liveTV: true,
            music: true,
            remoteSubtitleSearch: true,
            mediaDeletion: true,
            prerolls: true,
            serverTrickplay: true,
            skipSegments: [.intro, .recap, .commercial]
        )
        switch kind {
        case .jellyfin:
            return jellyfin
        case .emby:
            // Emby never returns a Rating, has no Quick Connect and no trickplay, and its
            // skip markers come out of the chapter list (intro only, there is no credits kind).
            var emby = jellyfin
            emby.userRating = false
            emby.quickSignIn = false
            emby.serverTrickplay = false
            emby.skipSegments = [.intro]
            return emby
        }
    }
}

import Foundation
import Observation

@Observable
final class AppState {
    /// Single instance (App `@State` + `@Environment` default both resolve here); mirrors DependencyContainer.shared.
    static let shared = AppState()

    var isAuthenticated = false
    var activeServer: JellyfinServer?
    var activeUser: UserProfile?
    /// Starts `true` so the splash covers the first frame, else the underlying view flashes before AppRouter flips it.
    var isLoading = true

    var activeSeerrServer: SeerrServer?
    var activeSeerrUser: SeerrUser?
    /// The Jellyfin profile the Seerr session was connected for. A profile switch moves the active
    /// profile at once and the Seerr user only after its own sync, so anything asking whose requests
    /// these are compares the two.
    private(set) var activeSeerrProfile: ProfileRef?
    /// Why Seerr is not connected; means nothing while `isSeerrConnected`. A profile whose stored
    /// session could not be checked is not one that never set Seerr up.
    var seerrLink: SeerrLink = .notConfigured

    /// `sodalite://item/{id}` id set by onOpenURL (usually TopShelf); AppRouter clears it after presenting so a repeat tap re-fires. The deep-link signal field.
    var pendingDeepLinkItemID: String?

    /// Set with pendingDeepLinkItemID when the link was the TopShelf's playAction. AppRouter forwards it into DetailRouterView, which starts playback once. Cleared with the id.
    var pendingDeepLinkAutoPlay = false

    /// Set with pendingDeepLinkItemID when the item lives on another server of a combined shelf (Sodalite#218). Cleared with the id.
    var pendingDeepLinkServerID: String?

    /// Flipped by ContinueWatchingIntent; AppRouter fetches the latest Resume item then routes via pendingDeepLinkItemID. Separate because the intent runs before the target item is known.
    var requestContinueWatching: Bool = false

    /// Sodalite#81: a screen asks the tab root to switch tabs (the unreachable screen's "Go to Downloads"). TabRootView consumes and clears it.
    var requestedTab: AppTab?

    /// iOS: the profile badge asks the router for the profile picker. AppRouter consumes and clears it.
    var requestProfilePicker = false

    /// Bumped by DependencyContainer after a server switch; consumers (Home) observe via `.task(id:)` to clear caches + reload. Int (not Date) so back-to-back switches always change the value.
    var serverDidSwitch: Int = 0

    /// Server id a switch could not resume a session for (Sodalite#74, the normal state for a server
    /// restored from iCloud with several profiles). AppRouter resolves it into that server's profile
    /// picker and clears it; the current session stands until a profile there is picked.
    var pendingProfilePickerServerID: String?

    /// Jellyfin records that turned out to be Silo's compatibility layer, by record id (spec 5.8).
    /// Home shows the move banner for the active one.
    var siloCompatVerdicts: [String: SiloCompatVerdict] = [:]

    /// Name of the profile whose saved sign-in the server refused, set by the paths that drop it
    /// (Sodalite#90). The picker the session lands on says so once and clears it, so a card that
    /// disappears is explained on the screen it disappeared from.
    var rejectedProfileName: String?
    /// A Plex Home user whose PIN was right but who has no access to the server it was entered on,
    /// so its card left that server. The picker says so once and clears it.
    var plexNoAccessProfileName: String?

    /// Bumped by the deep-link path to dismiss a presented player before the new sheet, else a TopShelf tap brings the app forward with the stale player on top. Detail views driving a PlayerLauncher clear showPlayer on change.
    var requestPlayerDismissal: Int = 0

    /// iOS: the Search tab was tapped while it was already open, which puts the cursor in the
    /// search field the way the Apple TV app does (Sodalite#209). SearchView observes the bump.
    var requestSearchFieldFocus: Int = 0

    /// True while a deep-link is in flight; AppRouter overlays a loading view so the prior detail view doesn't flash.
    var isResolvingDeepLink: Bool = false

    /// The my-requests panel, a cover on AppRouter's host like the deep-link, What's New and profile
    /// covers; those check it so two covers never race for the same host.
    var isMyRequestsPanelPresented = false

    /// True while this device withholds Local Network access, which makes every LAN server
    /// unreachable from this app alone while the same address still works in Safari (Sodalite#92).
    /// Written only by `LocalNetworkAccess`, and only after it asked the system rather than read the
    /// error text. AppRouter renders the explanation over everything, because with the permission
    /// off nothing behind it works, and clears the flag when a foreground re-probe disagrees.
    var isLocalNetworkDenied = false

    /// Whether the active Jellyfin server answers from where this device is standing, as measured
    /// by the route probe rather than inferred from a failed request (Sodalite#122). Written only
    /// by the Jellyfin leg of the route resolve, and deliberately not by the Seerr leg: a LAN-only
    /// Seerr beside a Jellyfin on a public name says nothing about whether Home can load.
    ///
    /// Home reads it to stop waiting for its own timeouts. Offline downloads (#81) becomes the
    /// second consumer, which is why the verdict is app state and not a thrown error: "run this
    /// session against the server or against the disk" is one question asked once at launch, not a
    /// per-request failure, and the same fact must not end up re-derived by a second rule that
    /// drifts from this one.
    var serverReachability: ServerReachability = .unknown

    /// Bumped when something outside a feature has made its last failure obsolete, so everything
    /// that gave up while the server was out of reach tries again. Raised by the return from a Local
    /// Network denial (the permission is back) and by `serverReachability` improving to `.reachable`.
    ///
    /// Read by more than Home, and that is the point (Sodalite#122). The session learns three things
    /// from the server exactly once, at launch, so a launch that happened while the server was
    /// unreachable never learned them at all: who the token resolves to (profile name, avatar,
    /// permissions), whether Seerr is connected, and which optional tabs this server offers. Before
    /// this signal reached them, coming back onto the network reloaded Home and left the profile
    /// picture blank, Seerr claiming it was never set up, and the Live TV and Music tabs missing
    /// until the app was force-quit. Measured on both paths, 2026-09-05.
    var requestContentReload: Int = 0

    /// True while the fresh-install launch gate is waiting on the first iCloud fetch; SplashView surfaces a status line.
    var isCloudSyncProbing = false

    var isSeerrConnected: Bool {
        activeSeerrServer != nil && activeSeerrUser != nil
    }

    func setAuthenticated(server: JellyfinServer, user: UserProfile) {
        // Whether Seerr answered belongs to the profile it was asked for.
        if activeServer?.id != server.id || activeUser?.id != user.id { seerrLink = .notConfigured }
        activeServer = server
        activeUser = user
        isAuthenticated = true
        // A verdict belongs to the server it was measured on. Carrying one across a switch would
        // let the box you just left speak for the one you just picked, for the two seconds until
        // its own probe lands (Sodalite#122).
        serverReachability = .unknown
    }

    /// Whether a session on `session` may transcode video (Sodalite#202), by the policy of the account
    /// that server knows. The server default (allowed) while that policy has not loaded.
    func canTranscodeVideo(on session: ServerSession?) -> Bool {
        guard let session, !session.isActive else { return activeUser?.canTranscodeVideo ?? true }
        return session.user?.canTranscodeVideo ?? true
    }

    /// Replaces activeServer with a fresh copy (applies an updated version after a server upgrade). id guard so a racing switch doesn't apply another server's data.
    func updateActiveServer(_ server: JellyfinServer) {
        guard activeServer?.id == server.id else { return }
        activeServer = server
    }

    /// Same id-guarded replace as updateActiveServer, for the Seerr server (URL slot edits).
    func updateActiveSeerrServer(_ server: SeerrServer) {
        guard activeSeerrServer?.id == server.id else { return }
        activeSeerrServer = server
    }

    func logout() {
        activeServer = nil
        activeUser = nil
        isAuthenticated = false
        disconnectSeerr()
    }

    func setSeerrConnected(server: SeerrServer, user: SeerrUser, for profile: ProfileRef?) {
        activeSeerrServer = server
        activeSeerrUser = user
        activeSeerrProfile = profile
    }

    func disconnectSeerr() {
        activeSeerrServer = nil
        activeSeerrUser = nil
        activeSeerrProfile = nil
        seerrLink = .notConfigured
    }
}

/// What is known about the profile's Seerr session while it is not connected.
nonisolated enum SeerrLink: Equatable, Sendable {
    /// No stored session, or Seerr refused it: only setting Seerr up helps.
    case notConfigured
    /// A stored session is being checked for the first time.
    case checking
    /// A stored session exists, but Seerr did not answer.
    case unreachable

    /// What the Catalog shows instead of the setup screen, or nil while the check is still open.
    ///
    /// Always about Seerr, never the Jellyfin verdict's own sentence: `.offNetwork` and
    /// `.foreignNetwork` describe the Jellyfin address. A failed verdict only ends the wait early,
    /// ahead of the check's own timeout (Sodalite#122).
    func blockingState(jellyfin: ServerReachability) -> ServerReachability? {
        guard self == .unreachable || (self == .checking && jellyfin.isFailure) else { return nil }
        return jellyfin == .noNetwork ? .noNetwork : .unreachable
    }
}

extension AppState {
    /// Scope for this session's FilterCache entries; nil before a user is resolved, which leaves a grid uncached rather than cached under a guess. The serverID fallback mirrors HomeViewModel's own, so the tile precompute and the grid it pre-warms land on one identity.
    var cacheIdentity: CacheIdentity? {
        guard let userID = activeUser?.id else { return nil }
        return CacheIdentity(serverID: activeServer?.id ?? userID, userID: userID)
    }

    /// The profile whose settings are live. Same serverID fallback as `cacheIdentity`, so Home, its
    /// grids and the settings registry all land on one scope.
    var profileKey: ProfileKey? {
        guard let userID = activeUser?.id else { return nil }
        return ProfileKey(serverID: activeServer?.id ?? userID, userID: userID)
    }
}

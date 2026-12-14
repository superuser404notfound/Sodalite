#if !os(macOS)
// The UIKit modal player. macOS presents the same view model from SwiftUI instead, see
// Platforms/macOS/MacPlayerLauncher.swift, because every reason this is a presented
// UIViewController (Menu interception, the focus engine, a scene's modal chain) is a reason
// that does not exist on a Mac.
import SwiftUI
import UIKit

// MARK: - Player Launcher (UIKit modal presentation)

/// Presents PlayerHostController as a UIKit modal (NOT SwiftUI
/// fullScreenCover, which on tvOS intercepts Menu at the presentation level so
/// child-VC press handlers / .onExitCommand never fire).
struct PlayerLauncher: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let item: MediaItem?
    let startFromBeginning: Bool
    let playbackService: MediaPlaybackBackend
    /// The session backend `playbackService` belongs to, for the player's artwork. nil makes the
    /// player look it up, which a rebuilt Combine secondary no longer answers.
    var backend: (any MediaBackend)?
    /// Lets a session whose movie was replaced under it (a Radarr upgrade rewrites the file, so Jellyfin
    /// mints a new id) resolve the new item instead of dying on the old one. Episodes do not need it.
    var itemService: ItemsBackend?
    let userID: String
    let preferences: PlaybackPreferences
    /// Sodalite#46 per-title track memory; nil disables remembering for this launch.
    var trackMemory: TrackSelectionMemory?
    /// Sodalite#50 spoiler decision, snapshotted by the caller; .disabled leaves the player alone.
    var spoilerPolicy: SpoilerPolicy = .disabled
    /// Detail-screen prefetch, saving the first round trip. It names the item it was fetched for and
    /// the player drops it unless that is the item being launched (Sodalite#71).
    var cachedPlaybackInfo: PrefetchedPlaybackInfo?
    /// Version picker's choice; nil = default-first source.
    var preferredMediaSourceID: String?
    /// Sodalite#250: the tracks picked on the detail page; nil leaves them to the automatic path.
    var launchTrackPick: LaunchTrackPick?
    /// Shuffle / play queue; empty = single-item playback.
    var playQueue: [MediaItem] = []
    /// Sodalite#81: the downloaded file to play instead of the server's; nil streams.
    var localDownload: DownloadedItem?
    /// Where a local session writes its progress, and where the next downloaded episode is looked up.
    var downloadStore: DownloadStore?
    /// Read here, on the SwiftUI side, because a UIHostingController inside the UIKit modal starts
    /// from a BLANK environment: every `\.appearanceTheme` read below it silently falls back to
    /// `ResolvedAppearanceTheme.default`, which is system blue.
    @Environment(\.appearanceTheme) private var appearanceTheme

    /// Read here for the same reason as the theme above: below the UIKit modal there is no
    /// environment left to read it from (Sodalite#126).
    @Environment(\.appState) private var appState

    /// The server the item plays from, which in a combined Home need not be the active one (Sodalite#85).
    @Environment(\.serverSession) private var serverSession

    private var serverName: String { serverSession?.server?.name ?? appState.activeServer?.name ?? "" }

    /// The playing server's "Preload Video" switch (Sodalite#277), read when the next episode warms.
    private var preloadsStreams: () -> Bool {
        let serverID = serverSession?.server?.id ?? appState.activeServer?.id
        let preferences = DependencyContainer.shared.streamPreload
        return { preferences.preloads(serverID: serverID) }
    }

    /// The reader is handed over, not the value: a server that dies forty minutes into a session is
    /// exactly the case the player needs this for.
    private var reachability: () -> ServerReachability {
        let state = appState
        return { state.serverReachability }
    }

    func makeUIViewController(context: Context) -> PlayerLauncherHostVC {
        PlayerLauncherHostVC()
    }

    func updateUIViewController(_ host: PlayerLauncherHostVC, context: Context) {
        if isPresented, let item, host.presentedPlayer == nil, !host.isLaunching {
            // Latch the launch so a re-render while we wait for the presentation
            // context to settle can't build a second PlayerViewModel (each one
            // re-requests PlaybackInfo) -- the churn that crashed #31.
            host.isLaunching = true
            let isPresentedBinding = _isPresented
            host.presentWhenContextIsFree { [weak host] in
                let vm = PlayerViewModel(
                    item: item,
                    startFromBeginning: startFromBeginning,
                    playbackService: playbackService,
                    mediaBackend: backend,
                    userID: userID,
                    preferences: preferences,
                    itemService: itemService,
                    trackMemory: trackMemory,
                    spoilerPolicy: spoilerPolicy,
                    canTranscodeVideo: appState.canTranscodeVideo(on: serverSession),
                    cachedPlaybackInfo: cachedPlaybackInfo,
                    preferredMediaSourceID: preferredMediaSourceID,
                    launchTrackPick: launchTrackPick,
                    playQueue: playQueue,
                    serverName: serverName,
                    serverReachability: reachability,
                    preloadsStreams: preloadsStreams,
                    localDownload: localDownload,
                    downloadStore: downloadStore
                )
                let playerVC = PlayerHostController(
                    viewModel: vm,
                    theme: appearanceTheme,
                    onDismiss: { [weak host] in
                        // Reset the trigger unconditionally and synchronously.
                        // PlayerHostController also self-dismisses on iOS, so a reset
                        // gated on the dismiss completion gets dropped -- leaving
                        // showPlayer stuck true, which a rotation / re-render then
                        // relaunches into a fresh launcher host (#31 reopen-on-rotate).
                        isPresentedBinding.wrappedValue = false
                        host?.tearDownPlayer(nil)
                    }
                )
                playerVC.onTakenAway = { [weak host, weak playerVC] in
                    guard let host, let playerVC, host.release(playerVC) else { return }
                    isPresentedBinding.wrappedValue = false
                }
                playerVC.modalPresentationStyle = .fullScreen
                #if os(iOS)
                // Engage the orientation mode BEFORE presenting: the system validates the player VC's
                // supportedInterfaceOrientations against the app's allowed set at present time, so in
                // locked mode the delegate must already permit landscape or it throws "no common orientation".
                PlayerOrientation.engage(locked: preferences.appliesRotationLock, session: playerVC.orientationSession)
                #endif
                return playerVC
            }
        } else if !isPresented {
            // User backed out / programmatic dismissal. Cancel a queued present and
            // tear down a live player if one is up.
            host.cancelPendingLaunch()
            if host.presentedPlayer != nil {
                host.tearDownPlayer(nil)
            }
        }
    }
}

/// Invisible host VC: anchors the launcher in the SwiftUI tree but does NOT
/// present the player itself. The overlay this lives in can be detached from
/// the window by SwiftUI mid-launch (its `view.window` goes nil), so the player
/// is presented from the scene's top-most settled view controller instead and
/// tracked here for teardown.
final class PlayerLauncherHostVC: UIViewController {
    #if os(tvOS)
    /// Sodalite#175: the live multiview session presented from this host, until it closes or hands a player back.
    var multiview: LiveMultiviewCoordinator?
    #endif
    /// A launch is in flight (waiting for a free presentation context). Blocks
    /// `updateUIViewController` from starting a second one, which would
    /// re-request PlaybackInfo (#31).
    var isLaunching = false
    /// The currently presented player, presented from the scene top-most VC (not
    /// from `self`). Held so teardown can dismiss it regardless of where `self`
    /// sits in the hierarchy.
    weak var presentedPlayer: UIViewController?
    /// Bumped on every launch request and on cancel so a stale, queued present
    /// attempt bails instead of presenting a player the user no longer wants.
    private var launchGeneration = 0
    /// The settled top the previous attempt found. A present goes out only when two attempts in a row
    /// find the same one (Sodalite#278): a sheet or cover closed in the same action as the launch is
    /// still settled on the first look, and a player presented on it leaves with it.
    private weak var candidatePresenter: UIViewController?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    /// Presents the player once the scene's presentation chain is settled.
    ///
    /// The version-picker sheet shares the detail screen's presentation context.
    /// Presenting the player while that sheet is still dismissing crashed the app
    /// back to Home on slower hardware (#31). The earlier fixes either guessed a
    /// fixed delay (lost the race on a 2015 Apple TV) or gated on `self.view.window`
    /// (which goes nil mid-launch on iOS, so the player never appeared). This waits
    /// on the scene's top-most view controller settling, then presents from it.
    func presentWhenContextIsFree(_ build: @escaping () -> UIViewController) {
        launchGeneration &+= 1
        candidatePresenter = nil
        attemptPresent(generation: launchGeneration, build: build, attempts: 0)
    }

    /// Invalidates any queued present and clears the launch latch.
    func cancelPendingLaunch() {
        launchGeneration &+= 1
        candidatePresenter = nil
        isLaunching = false
    }

    /// Lets go of `player` after something else closed it (Sodalite#278), without dismissing anything.
    /// False when this host no longer holds it: its own teardown already ran, or a newer launch owns the latch.
    func release(_ player: UIViewController) -> Bool {
        guard presentedPlayer === player else { return false }
        presentedPlayer = nil
        isLaunching = false
        return true
    }

    /// Dismisses the presented player (from whatever VC presented it) and clears
    /// the launch latch.
    func tearDownPlayer(_ completion: (() -> Void)?) {
        isLaunching = false
        guard let player = presentedPlayer else {
            completion?()
            return
        }
        presentedPlayer = nil
        let presenter = player.presentingViewController ?? player
        presenter.dismiss(animated: false, completion: completion)
    }

    private func attemptPresent(generation: Int, build: @escaping () -> UIViewController, attempts: Int) {
        // Superseded by a newer request or cancelled.
        guard generation == launchGeneration, isLaunching, presentedPlayer == nil else { return }

        // App-wide single-player guard. Multiple launcher hosts can be mid-launch
        // at once (a host can be orphaned from the window while a sibling launches),
        // and presenting from the scene top-most VC means an orphan could otherwise
        // stack a second player. If any player is already on screen, bail for good
        // instead of polling -- else this host would present again the moment the
        // first player is dismissed.
        if sceneHasPlayer() {
            isLaunching = false
            return
        }

        let found = settledTopPresenter()
        guard let presenter = found, presenter === candidatePresenter else {
            // Chain busy (a sheet is presenting/dismissing), no window yet, or a top not yet seen twice.
            // Poll, bounded to ~3s so a wedged chain can't spin forever.
            candidatePresenter = found
            guard attempts < 60 else {
                candidatePresenter = nil
                isLaunching = false
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.attemptPresent(generation: generation, build: build, attempts: attempts + 1)
            }
            return
        }
        candidatePresenter = nil

        // Second video while PiP runs: close the PiP session first (progress reported), Netflix behavior.
        #if os(tvOS)
        PiPSessionCoordinator.shared.endActiveSession()
        #endif

        let playerVC = build()
        presentedPlayer = playerVC
        presenter.present(playerVC, animated: false)
    }

    /// The scene key window's top-most presented view controller, but only when
    /// the whole chain is settled (nothing presenting/dismissing/transitioning).
    /// Returns nil while busy so the caller polls. Presenting from this VC (rather
    /// than from `self`) survives `self` being detached from the window mid-launch.
    private func settledTopPresenter() -> UIViewController? {
        let window = (view.window?.windowScene ?? activeWindowScene())?
            .windows.first(where: { $0.isKeyWindow })
            ?? view.window
        return Self.settledTopPresenter(in: window)
    }

    /// The one "is the chain settled" test, shared with the PiP restore: the top-most controller of
    /// `window`, nil while anything presents, dismisses or transitions, or when a player is already on top.
    static func settledTopPresenter(
        in window: UIWindow?,
        countsAsPlayer: (UIViewController) -> Bool = { PlayerLauncherHostVC.isPlayer($0) }
    ) -> UIViewController? {
        guard var top = window?.rootViewController else { return nil }
        if top.transitionCoordinator != nil { return nil }
        while let presented = top.presentedViewController {
            if presented.isBeingDismissed || presented.isBeingPresented || presented.transitionCoordinator != nil {
                return nil
            }
            top = presented
        }
        // A player is already up here -- don't stack a second one.
        if countsAsPlayer(top) { return nil }
        return top
    }

    /// True if a player is already presented anywhere in the key window's chain.
    private func sceneHasPlayer() -> Bool {
        let window = (view.window?.windowScene ?? activeWindowScene())?
            .windows.first(where: { $0.isKeyWindow })
            ?? view.window
        var vc = window?.rootViewController
        while let current = vc {
            if Self.isPlayer(current) { return true }
            vc = current.presentedViewController
        }
        return false
    }

    /// A multiview grid counts as the one player on screen.
    static func isPlayer(_ controller: UIViewController) -> Bool {
        #if os(tvOS)
        if controller is MultiviewHostController { return true }
        #endif
        return controller is PlayerHostController
    }

    private func activeWindowScene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }
}
#endif

#if !os(macOS)
// Player chrome for the UIKit host: it is display-only by construction, because
// PlayerHostController owns every press and moves a cursor through it. macOS has its own
// transport, whose controls handle their own clicks (Platforms/macOS/MacPlayerScreen.swift).
import SwiftUI
import AetherEngine
import AVFoundation
import AVKit
import Combine

// MARK: - Player View Controller

/// Full-screen video player that handles ALL Siri Remote input.
///
/// `showsPlaybackControls = true` is REQUIRED on tvOS to activate AVKit's internal Now Playing
/// session + AirPods detection + Atmos sync; all visible chrome is suppressed but the transport bar
/// flag stays ON so AVKit routes iPhone Control Center skip events into our delegate and keeps its
/// play/pause handler live (engine reconciles `state` from `timeControlStatus`, else rapid presses
/// get swallowed). Now Playing surfaces via AVKit reading `AVPlayerItem.externalMetadata`.
/// Failed alternatives: `showsPlaybackControls = false` killed the auto-session (c22b295); explicit
/// `MPNowPlayingSession(players:)` conflicted with AVKit's (CoreMediaErrorDomain -16046, d30bace);
/// manual `MPNowPlayingInfoCenter` writes tripped `_dispatch_assert_queue_fail`.
/// Presented via UIKit `present(_:animated:)` NOT SwiftUI fullScreenCover, which would steal Menu.
@MainActor
final class PlayerHostController: AVPlayerViewController {
    /// `internal` (not `private`) so cross-file extensions (PlayerHostController+SkipDelegate) can reach it.
    let viewModel: PlayerViewModel
    /// The whole theme, not just its tint: a UIHostingController mounted from UIKit starts from a
    /// blank environment, so `\.appearanceTheme` has to be put back by hand below.
    private let theme: ResolvedAppearanceTheme
    private let onDismiss: () -> Void
    let mode: PlayerPresentationMode
    /// Sodalite#175: the multiview coordinator takes the view model; set when Live TV hands this one over.
    /// Returns whether the coordinator took it; if not, this player carries on as it was.
    var onEnterMultiview: ((PlayerViewModel) -> Bool)?

    private var hasLaunched = false
    /// Called once this controller left with its presenter instead of through its own exit (Sodalite#278: a
    /// player presented on a sheet that was closing, or closed by `PlayerModalDismisser`). The launcher
    /// releases its latch and binding there, or no later press opens a player. It must not dismiss anything:
    /// the dismissal that took this controller is already done.
    var onTakenAway: (() -> Void)?
    /// Whether `onDismiss` went out since this controller last appeared.
    private var dismissSent = false
    private var owesTakenAway = false
    /// Set by handOffToMultiview so the dismiss that follows leaves the view model playing.
    private var handingOff = false
    /// An off-screen controller whose view model plays on elsewhere: its engine sinks must not take the surface back.
    private var detached = false
    /// Sodalite#175 diagnostics, see PlayerHostDiagnostics.
    nonisolated let diagnosticID: String
    private var playerBoundAt: Date?

    #if os(iOS)
    /// Orientation-session identity. The exit is terminal for it, so a lifecycle callback that still
    /// reaches this controller while it is going away cannot re-engage the landscape lock (Sodalite#54).
    let orientationSession = PlayerOrientation.newSession()

    /// Hardware-keyboard transport for iPad (AetherEngine #367); the handlers live in
    /// PlayerHostController+Keyboard. tvOS is excluded on purpose: there a UIPress is the Siri Remote
    /// and the gesture recognizers above already own it.
    var keyboardTransport = KeyboardTransportState()
    /// Pending tap-versus-hold decision for the arrow key currently down.
    var keyboardHoldTask: Task<Void, Never>?
    #endif

    /// Engine render surface, mounted into `contentOverlayView` only for the SW (dav1d) backend; the native path renders off `self.player`'s own AVPlayerLayer.
    private let aetherView = AetherPlayerView()
    /// AetherEngine#711 follow-up: where the engine holds the picture across the item swap of an audio
    /// switch. The native path renders through AVKit here, not through `aetherView`, so the engine
    /// needs a surface of its own above the video; top of `contentOverlayView`, under our overlay.
    private let stillView = AetherStillView()
    private var aetherViewMounted = false

    #if os(tvOS)
    /// Host-built PiP for the native path: AVKit's tvOS button is unreachable behind our suppressed
    /// chrome, and tvOS shows no software picture in a window.
    let pipController = PlayerPiPController()
    #endif
    #if os(iOS)
    /// The engine's one window across items and playback paths (AE#1334). AVKit's own is off: it closes
    /// when the next item takes the software path.
    private var pipSession: PictureInPictureSession?
    private var pipEvents = Set<AnyCancellable>()
    /// The engine's native layer over AVKit's picture, both of the same AVPlayer. The window opens from it.
    private let pipPicture = PiPPictureView()
    #endif

    /// Our recognizers, so suppressAVKitGestures can disable AVKit's own (arrow→10s skip, select→toggle, pan→scrub) which otherwise fire silently and eat presses before our handlers.
    private var ourGestureRecognizers: [UIGestureRecognizer] = []
    #if os(tvOS)
    /// Remote silence before the press being handled; see `LiveZapInput.wakeIdle`.
    private var remoteIdleBeforePress: TimeInterval = 0
    #endif

    #if os(tvOS)
    /// Sodalite#115: where on the 1st-generation remote's glass surface the click landed. UIKit reports
    /// every click as a plain `.select` regardless of thumb position, so the edge click that the button
    /// remote spells as a left/right press has no other source.
    private let remoteSurface = SiriRemoteSurfaceTracker()
    /// Sodalite#281: circling the clickpad ring scrubs, when Settings chose the ring over the swipe.
    private let remoteJog = SiriRemoteJogTracker()
    /// The pan that was running when the jog engaged belongs to the jog until the thumb lifts:
    /// circling is also a swipe to UIKit, and its vertical half fired up/down navigation.
    private var panConsumedByJog = false
    /// When the last jog ended. A click on the ring right after circling is the thumb confirming
    /// where it stopped, not a skip (see `ringClickConfirmsJog`).
    private var lastJogEnd: Date?
    /// What was focused when the thumb last landed, for `jogSpan`.
    private var jogTouchFocus: PlayerViewModel.ControlsFocus?
    /// Whether the current (or just ended) jog has moved the scrub. Everything a jog takes over (the
    /// pan, focus, the lapse timer, a ring click) waits for this, because a jog armed by a plain rest
    /// is also just a thumb parked on the ring after a swipe or a press.
    private var jogMoved = false
    #endif

    /// Weak ref to our overlay's hosting view so suppressAVKitChrome's class-name heuristic skips it (it sits among AVKit's chrome views).
    private(set) weak var overlayHostingView: UIView?
    #if os(iOS)
    /// AVKit's own frames from before the picture moved above an iPhone Duo's fold, put back when it
    /// unfolds (`PlayerHostController+Fold`). Empty whenever the player is not split.
    var foldSavedFrames: [ObjectIdentifier: (frame: CGRect, filledScreen: Bool)] = [:]
    #endif

    /// Engine `$currentAVPlayer` (fires on every internal reload, e.g. selectAudioTrack rebuilds NativeAVPlayerHost; sink rebinds `.player`) + `$playbackBackend` (mounts aetherView for SW path).
    private var engineSubscriptions: Set<AnyCancellable> = []

    /// Diagnostic KVO on the AVPlayerLayer AVKit actually renders with; the engine's NativeAVPlayerHost.playerLayer is detached on the native path, so only THIS layer's first-frame readiness is authoritative for the audio-before-video gap.
    private var avkitLayerObservation: NSKeyValueObservation?
    /// 1 Hz startup sampler for the audio-before-video diagnosis: isReadyForDisplay can be true seconds before audio yet show black (readiness != composition), so it also logs layer identity (AVKit may swap layers on rebind), videoRect, and clock for 30s.
    private var avkitLayerSampler: Task<Void, Never>?

    /// True only between `didEnterBackground` and the next `didBecomeActive`; the app switcher (double Home) fires only willResignActive, so this stays false and we skip the reload-and-pause routine for it.
    private var wasFullyBackgrounded = false
    private var backgroundedAt: Date?
    private var backgroundPlayhead: Double = 0
    private var backgroundWasPlaying = false
    /// Sodalite#147: the pending server-side release of a live session that is on its way into
    /// suspension, and the assertion that keeps the app running long enough to send it.
    private var liveSuspensionRelease: Task<Void, Never>?
    private var liveSuspensionAssertion: UIBackgroundTaskIdentifier = .invalid
    private var liveSuspensionToken = UUID()
    private var shelfRefreshAssertion: UIBackgroundTaskIdentifier = .invalid
    /// A PiP window is open. On tvOS set BEFORE the handoff dismisses this VC, so viewWillDisappear can
    /// tell it from a real dismiss and not stopPlayback (which would idle the engine and close PiP).
    var pipActive = false

    /// Sodalite#34: true while AVPlayer pushes video to an external screen (a wired HDMI adapter via
    /// usesExternalPlaybackWhileExternalScreenIsActive, or an AirPlay receiver). Set from the
    /// isExternalPlaybackActive KVO, combined with pipActive to decide native-subtitle rendering.
    private var externalPlaybackActive = false {
        didSet {
            #if os(iOS)
            updatePiPPictureVisibility()
            #endif
        }
    }
    private weak var pictureLayer: AVPlayerLayer?
    private var pictureLayerObservation: NSKeyValueObservation?
    #if os(iOS)
    /// The layer that carries the zoom on iOS, the render layer's parent (see `pictureZoomTarget`). Kept so
    /// a swap to a layer under a different parent can take the zoom off the old one.
    private weak var pictureZoomContainer: CALayer?
    /// True while a rotation or resize is being laid out (see `viewWillTransition`).
    private var pictureSizeTransitionActive = false
    #endif
    /// Applied state of the native WebVTT rendering switch, so syncNativeSubtitleRendering only calls the VM on a
    /// real transition of the combined "video left the app's view hierarchy" state (PiP or external playback).
    private var nativeSubtitleRenderingApplied = false
    #if os(iOS)
    /// KVO on the AVPlayer's isExternalPlaybackActive (Sodalite#34); like PiP, external playback moves the video
    /// off-screen where the on-frame subtitle overlay can't draw, so it drives the same native-rendering switch.
    private var externalPlaybackObservation: NSKeyValueObservation?
    /// Sodalite#98: draws subtitles on a wired external screen when native renditions do not reach it.
    private let externalSubtitleWindow = ExternalSubtitleWindowController()
    /// UIScene connect/disconnect observer tokens, registered once per player bind (idempotent).
    private var externalScreenObservers: [NSObjectProtocol] = []
    /// Sodalite#189: the software path's picture on a wired external screen.
    private let externalSoftwareVideo = ExternalSoftwareVideoWindowController()
    private let externalDisplayAccessory = ExternalDisplaySceneAccessory()
    #endif

    init(
        viewModel: PlayerViewModel,
        theme: ResolvedAppearanceTheme,
        mode: PlayerPresentationMode = .standalone,
        onDismiss: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.theme = theme
        self.mode = mode
        self.onDismiss = onDismiss
        self.diagnosticID = PlayerHostDiagnostics.makeID()
        super.init(nibName: nil, bundle: nil)
        PlayerHostDiagnostics.register(self)
        LogTap.shared.note("[NowPlaying] host \(diagnosticID) created mode=\(mode)")
    }

    deinit {
        LogTap.shared.note("[NowPlaying] host \(diagnosticID) deinit")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        #if os(tvOS)
        viewModel.offersMultiview = offersMultiview
        viewModel.multiviewReturnsToGrid = mode.returnsToMultiview
        viewModel.onMultiviewRequested = { [weak self] in
            guard let self else { return }
            if self.mode.returnsToMultiview { self.dismissPlayer() } else { self.handOffToMultiview() }
        }
        #endif

        #if os(iOS)
        // AetherEngine#1070: a screen mirror carries the software path's picture to the receiver, so the
        // engine must not report it as staying on the device. A recording reads as captured too, and there
        // is no telling the two apart here; a hint hidden by mistake is the cheaper error.
        viewModel.player.setScreenMirrored(traitCollection.sceneCaptureState == .active)
        registerForTraitChanges([UITraitSceneCaptureState.self]) { (self: Self, _: UITraitCollection) in
            self.viewModel.player.setScreenMirrored(self.traitCollection.sceneCaptureState == .active)
        }
        #endif

        // REQUIRED on tvOS for AVKit's Now Playing session + AirPods + Atmos sync; visible chrome is suppressed separately.
        showsPlaybackControls = true
        // Kept ON so AVKit dispatches iPhone Control Center 10s skip events into our delegate (timeToSeekAfterUserNavigatedFrom / skipToNextItem); without it the press lands nowhere. Our overlay covers the visible bar.
        #if os(tvOS)
        playbackControlsIncludeTransportBar = true
        playbackControlsIncludeInfoViews = false
        #endif
        // Engine is sole display-criteria writer (LoadOptions.suppressDisplayCriteria = false in PlayerViewModel); AVKit-auto would race the engine pre-flight apply() + waitForSwitch, and on tvOS 26.5+ the HLS variant validator rejects items at playlist-parse if no criteria are active for the master's VIDEO-RANGE (item.failed -11868). Tech Talk 503: criteria first, THEN AVPlayerItem. Don't flip to true without also flipping suppressDisplayCriteria, or dual writers bring back late re-negotiate (DrHurt Build 170).
        #if os(tvOS)
        appliesPreferredDisplayCriteriaAutomatically = false
        contextualActions = []
        #endif
        // Every window is ours: `pipSession` on iOS, `pipController` on tvOS. With AVKit's own allowed as
        // well, neither opened when the app left (iPhone, iOS 27).
        allowsPictureInPicturePlayback = false
        #if os(iOS)
        // Sodalite#189: unlike the per-player observers below, the software path binds no AVPlayer.
        for name in [UIScene.willConnectNotification, UIScene.didDisconnectNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(externalSceneDidChange(_:)), name: name, object: nil)
        }
        #endif

        // .skipItem routes AVKit skip events to delegate skipToNextItem/skipToPreviousItem instead of the default 10s seek (a no-op without track listings).
        #if os(tvOS)
        skippingBehavior = .skipItem
        #endif
        delegate = self

        #if os(tvOS)
        let pipSource: UIView = pipController.sourceView
        #else
        let pipSource: UIView = pipPicture
        #endif
        if let overlay = contentOverlayView {
            pipSource.frame = overlay.bounds
            pipSource.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            pipSource.isUserInteractionEnabled = false
            overlay.addSubview(pipSource)
        }
        if let overlay = contentOverlayView {
            stillView.frame = overlay.bounds
            stillView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlay.addSubview(stillView)
            viewModel.player.bindStillView(stillView)
        }

        // The nil case is load-bearing: the SW (dav1d/VP9) path never sets currentAVPlayer, so without `self.player = nil` AVKit keeps the old item-less player and renders its own spinner over our frames ("AV1 plays but loading never goes away").
        let engine = viewModel.player
        engine.$currentAVPlayer
            .receive(on: DispatchQueue.main)
            .sink { [weak self] avPlayer in
                guard let self, !self.detached else { return }
                LogTap.shared.note("[NowPlaying] vc_rebind player=\(avPlayer == nil ? "nil" : "set") items=\(avPlayer?.currentItem?.externalMetadata.count ?? -1) host=\(self.diagnosticID)")
                if avPlayer != nil, self.playerBoundAt == nil { self.playerBoundAt = Date() }
                if let avPlayer {
                    // AirPlay enabled: the engine serves the loopback HLS over the LAN WiFi IP while external
                    // playback is active (AetherEngine #86), so the receiver reaches the engine-processed stream
                    // (DV/Atmos/subtitles preserved). Local playback stays on 127.0.0.1.
                    avPlayer.allowsExternalPlayback = true
                    // iOS wired HDMI (Sodalite#34): while a mirrored external screen is active AVPlayer stays in the
                    // small mirror window unless this is set, so the video renders in "Mirror Mode" instead of filling
                    // the TV. Setting it makes AVPlayer switch to external playback (full-screen out) on connect. This
                    // also flips isExternalPlaybackActive, but the engine tells a wired HDMI route from AirPlay and
                    // skips the #86 reload for it, so loopback and the DV/HDR master playlist stay in place.
                    #if os(iOS)
                    // Sodalite#98: not while the app itself owns the external screen, or the reload
                    // behind a next-episode/audio switch would take the display back mid-session.
                    if !self.externalSubtitleWindow.ownsExternalScreen {
                        avPlayer.usesExternalPlaybackWhileExternalScreenIsActive = true
                    }
                    self.externalSubtitleWindow.resetForNewPlayer()
                    #endif
                    #if os(tvOS)
                    // While the video lives in the PiP window AVKit stays unbound (it pauses a bound
                    // player on app background); an engine reload mid-PiP (next episode, audio switch)
                    // must not re-bind it. pipDidEnd re-binds on restore.
                    if self.pipActive {
                        self.pipController.bind(player: avPlayer)
                        self.updatePiPAvailability()
                        return
                    }
                    #endif
                    #if os(iOS)
                    if self.pipSession != nil { self.pipPicture.show(self.viewModel.player.nativePlayerLayer) }
                    #endif
                    self.bindToAVKit(avPlayer)
                } else {
                    self.player = nil
                    #if os(tvOS)
                    self.pipController.bind(player: nil)
                    self.updatePiPAvailability()
                    #endif
                    self.avkitLayerObservation?.invalidate()
                    self.avkitLayerObservation = nil
                    self.avkitLayerSampler?.cancel()
                    self.avkitLayerSampler = nil
                    #if os(iOS)
                    // An open window keeps the old picture until it has the next.
                    if !self.pipActive { self.pipPicture.show(nil) }
                    self.externalPlaybackObservation?.invalidate()
                    self.externalPlaybackObservation = nil
                    self.externalPlaybackActive = false
                    self.syncNativeSubtitleRendering()
                    self.syncExternalPlaybackDestination()
                    self.externalSubtitleWindow.tearDown()
                    self.externalScreenObservers.forEach(NotificationCenter.default.removeObserver)
                    self.externalScreenObservers.removeAll()
                    #endif
                }
            }
            .store(in: &engineSubscriptions)

        #if os(iOS)
        // Sodalite#98: a master-vs-media serving change means the engine rebuilt the item, so the window
        // has to be re-decided against the new player. The serving state itself is no longer an input
        // (see ExternalSubtitleWindowDecision). Set up once (not per player bind) so rebinds don't stack
        // duplicate subscriptions. Screen connect/disconnect observers are tied to the bound-player
        // lifecycle instead (registered on bind, removed on unbind, both here).
        engine.$nativeSubtitleRenditionsServed
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateExternalSubtitleWindow() }
            .store(in: &engineSubscriptions)
        #endif

        // Applied to AVPlayerViewController directly because AVKit's internal layer renders the native path; engine.videoGravity's layer is never mounted here.
        viewModel.onPictureGeometryChanged = { [weak self] _, animated in
            self?.applyPictureGeometry(animated: animated)
        }

        #if os(iOS)
        // Sodalite#98: turning subtitles on or off mid-playback flips one of the decision's inputs.
        viewModel.onSubtitleSelectionChanged = { [weak self] in self?.updateExternalSubtitleWindow() }
        #endif
        // Seed: applyPictureMode may have fired before the callback was wired.
        applyPictureGeometry()

        engine.$playbackBackend
            .receive(on: DispatchQueue.main)
            .sink { [weak self] backend in
                guard let self, !self.detached else { return }
                switch backend {
                case .software, .aether:
                    self.mountAetherViewIfNeeded()
                case .native, .none, .audio:
                    // .audio is the audio-only path: no video surface to mount.
                    self.unmountAetherViewIfNeeded()
                }
                #if os(iOS)
                self.updateExternalSoftwareVideo()
                #endif
            }
            .store(in: &engineSubscriptions)

        // End-of-content auto-dismiss: natural end-of-stream (state .idle after hasStartedPlaying, no next episode) leaves a black no-focus screen; route through dismissPlayer. Error paths take state .error (own overlay) and never reach here.
        viewModel.onPlaybackReachedEnd = { [weak self] in
            Task { @MainActor in
                self?.dismissPlayer()
            }
        }
        // The server ended the session (Silo: paused too long, an administrator). The player already
        // stopped; close back to where it was opened from and say why there.
        viewModel.onServerEndedPlayback = { [weak self] notice in
            Task { @MainActor in
                self?.dismissPlayer()
                PlayerNotice.show(notice)
            }
        }

        #if os(tvOS)
        viewModel.onPiPStartRequested = { [weak self] in self?.pipController.start() }
        // Availability (button visibility) comes from the player bind; this only tracks AVKit's possible
        // flag (button enabled/dimmed), which flickers during reloads.
        pipController.onPossibleChanged = { [weak self] possible in
            guard let self, !self.detached else { return }
            self.viewModel.isPiPPossible = possible || self.pipWaitsBehindUpscaler
            if self.viewModel.takePendingPictureInPictureStart(possible: possible) { self.pipController.start() }
        }
        engine.$upscalerHoldsSoftwarePath
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updatePiPAvailability() }
            .store(in: &engineSubscriptions)
        pipController.onWillStart = { [weak self] in
            guard let self else { return }
            // Order matters: pipActive before the dismiss so viewWillDisappear skips stopPlayback (the
            // same handoff contract as the iOS AVKit delegate), engine flag before any backgrounding.
            self.pipActive = true
            self.viewModel.player.pictureInPictureActive = true
            self.syncNativeSubtitleRendering()
            PiPSessionCoordinator.shared.beginSession(player: self, viewModel: self.viewModel)
            self.viewModel.hideControls()
            // Same closure the normal exit uses: resets the launcher binding and dismisses this VC
            // (VOD tearDownPlayer / live host.dismiss); playback continues because pipActive is set.
            self.sendDismiss()
            LogTap.shared.note("[PiP] handoff: after onDismiss presenting=\(self.presentingViewController != nil) beingDismissed=\(self.isBeingDismissed)")
            // The launcher holds this VC only weakly (and not at all after a coordinator re-present), so
            // the closure above may be a no-op; the handoff must never depend on it. Same fallback as
            // dismissPlayer.
            if self.presentingViewController != nil, !self.isBeingDismissed {
                LogTap.shared.note("[PiP] handoff: launcher path did not dismiss, self-dismissing")
                self.dismiss(animated: false)
            }
            // AVKit pauses a bound player on app background unless AVKit itself owns the PiP; ours is
            // host-built (allowsPictureInPicturePlayback stays false on tvOS), so unbind for the PiP
            // phase. The PiP window renders from our source layer, not from AVKit. Rebound in pipDidEnd.
            self.player = nil
        }
        pipController.onFailedToStart = { [weak self] _ in
            guard let self else { return }
            self.pipActive = false
            self.viewModel.player.pictureInPictureActive = false
            self.syncNativeSubtitleRendering()
        }
        pipController.onRestoreRequested = { completion in
            PiPSessionCoordinator.shared.restore(completion: completion)
        }
        pipController.onDidStop = {
            PiPSessionCoordinator.shared.handleDidStop()
        }
        viewModel.onPiPContentEnded = {
            PiPSessionCoordinator.shared.endActiveSession()
        }
        #endif

        #if os(iOS)
        setUpPictureInPicture()
        // The last episode or a film ran out in the window: close it and the player, as fullscreen does.
        // Unset, the window stayed on the last frame (iPhone, iOS 27).
        viewModel.onPiPContentEnded = { [weak self] in
            Task { @MainActor in self?.dismissPlayer() }
        }
        #endif

        // Nothing of SodaliteApp's environment reaches a UIHostingController mounted from UIKit, so
        // both the tint and the theme are put back here, out of ONE value. The tint alone used to be,
        // which is how the transport bar's focused chip ended up system blue on a pink accent: it
        // reads `\.appearanceTheme`, and an unset environment key answers with its default rather
        // than with nothing.
        let tint = theme.palette.control.color
        let overlay = PlayerOverlayView(
            viewModel: viewModel,
            onDismiss: { [weak self] in self?.dismissPlayer() },
            tintColor: tint
        )
            .tint(tint)
            .environment(\.appearanceTheme, theme)
            .phoneLandscapeKeepsPhoneLayout()
        let hosting = UIHostingController(rootView: overlay)
        hosting.view.backgroundColor = .clear
        #if os(iOS)
        // iOS controls (buttons, scrubber) are SwiftUI-interactive; empty overlay regions pass touches
        // through to the host's screen gestures. tvOS stays display-only (the press machine drives input).
        hosting.view.isUserInteractionEnabled = true
        #else
        hosting.view.isUserInteractionEnabled = false
        #endif
        addChild(hosting)
        view.addSubview(hosting.view)
        hosting.view.frame = view.bounds
        hosting.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        hosting.didMove(toParent: self)
        overlayHostingView = hosting.view
        #if os(iOS)
        installFoldObservation()
        #endif

        #if os(tvOS)
        // Siri Remote input. iOS touch transport is wired in Phase 3.
        // Short Select activates; held Select deletes the highlighted external subtitle (Feature #4). tap require(toFail:) hold so a quick click never deletes.
        let selectTap = addPressGesture(.select, action: #selector(selectPressed))
        let selectHold = addHoldGesture(.select, action: #selector(selectHeld(_:)))
        selectTap.require(toFail: selectHold)
        addPressGesture(.playPause, action: #selector(playPausePressed))
        addPressGesture(.menu, action: #selector(menuPressed))
        // left/right: short click = discrete skip, held = continuous spool (hold-to-seek). tap require(toFail:) hold so a quick click never spools.
        let leftTap = addPressGesture(.leftArrow, action: #selector(leftPressed))
        let leftHold = addHoldGesture(.leftArrow, action: #selector(leftHeld(_:)))
        leftTap.require(toFail: leftHold)
        let rightTap = addPressGesture(.rightArrow, action: #selector(rightPressed))
        let rightHold = addHoldGesture(.rightArrow, action: #selector(rightHeld(_:)))
        rightTap.require(toFail: rightHold)
        addPressGesture(.upArrow, action: #selector(upPressed))
        addPressGesture(.downArrow, action: #selector(downPressed))
        addPressGesture(.pageUp, action: #selector(pageUpPressed))
        addPressGesture(.pageDown, action: #selector(pageDownPressed))

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        view.addGestureRecognizer(pan)
        ourGestureRecognizers.append(pan)

        let rest = RestingTouchGestureRecognizer { [weak self] in self?.surfaceRested() }
        view.addGestureRecognizer(rest)
        ourGestureRecognizers.append(rest)

        let activity = RemoteActivityGestureRecognizer { [weak self] idle in self?.remoteIdleBeforePress = idle }
        view.addGestureRecognizer(activity)
        ourGestureRecognizers.append(activity)
        #else
        // iOS touch transport: screen gestures live in the SwiftUI overlay (PlayerGestureCatcher),
        // below the controls, so they coexist with the tappable widgets. Nothing to attach here.
        #endif

        // A multiview tile's session owns suspension and foreground retune for every tile.
        guard mode.observesAppLifecycle else { return }
        // Foreground reloads the pipeline at current position (VT + AVIO die in suspension).
        NotificationCenter.default.addObserver(
            self, selector: #selector(appDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )
        // didEnterBackground fires for a real background trip (Home/sleep), not the app switcher. Whether
        // the tvOS screensaver counts as one is exactly what Sodalite#149 turns on, hence the log lines below.
        NotificationCenter.default.addObserver(
            self, selector: #selector(appDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil
        )
        // Sodalite#149: a screensaver that never reaches didEnterBackground leaves NO trace in the log at
        // all, so a report about one cannot be told apart from a truncated paste. This line is the trace.
        NotificationCenter.default.addObserver(
            self, selector: #selector(appWillResignActive),
            name: UIApplication.willResignActiveNotification, object: nil
        )
    }

    /// Hands the engine's player to AVKit, on every new player.
    private func bindToAVKit(_ avPlayer: AVPlayer) {
        self.player = avPlayer
        // Each `self.player` assignment resets videoGravity and AVKit may build a new render
        // layer, so re-apply the picture after every rebind or an audio-switch reload drops Fill.
        applyPictureGeometry()
        #if os(tvOS)
        pipController.bind(player: avPlayer)
        updatePiPAvailability()
        #endif
        observeAVKitRenderLayer(for: avPlayer)
        // Sodalite#65: textStyleRules are per ITEM, and every engine reload brings a new one, so
        // the invisible styling has to be re-applied on each rebind. Without it the item is only
        // styled when a subtitle pick happened to run, and anything that selects the rendition
        // behind our back (iOS automatic captions) draws a caption box in fullscreen.
        if !nativeSubtitleRenderingApplied {
            viewModel.setNativeSubtitleRenditionVisible(false)
        }
        #if os(iOS)
        observeExternalPlayback(for: avPlayer)
        registerExternalScreenObservers()
        #endif
    }

    /// Sodalite#118: Fill as a zoom on the AVPlayerLayer AVKit renders the native path with (the engine's
    /// own layer is not mounted here, so its fill area never reaches the screen), mirrored onto the held
    /// still and the tvOS PiP source layer that sits over it. Gravity stays aspect-fit; the zoom does
    /// the rest. AVKit leaves a transform on its layer alone (measured on tvOS 27.2, 2026-11-28), but
    /// every `self.player` assignment and layout pass re-applies it anyway, like gravity before it.
    func applyPictureGeometry(animated: Bool = false) {
        #if os(iOS)
        guard !pictureSizeTransitionActive else { return }
        #endif
        // Only on a change: AVKit reposts videoRect for every gravity write, even an unchanged one, and the
        // videoRect observer below lands back here. That loop held the main thread at 100% during native
        // playback (measured on an A15 Apple TV, Release build).
        if videoGravity != .resizeAspect { videoGravity = .resizeAspect }
        if stillView.videoGravity != .resizeAspect { stillView.videoGravity = .resizeAspect }
        #if os(tvOS)
        pipController.setVideoGravity(.resizeAspect)
        #endif
        let layer = avkitPictureLayer()
        let area = viewModel.effectivePictureArea
        let scaling = viewModel.activePictureChoice.scaling
        // A reused item reports an empty videoRect for a moment around a swap; keep the zoom instead of
        // showing the bars until the next frame. The videoRect KVO re-applies once it is known.
        #if os(iOS)
        let placesPicture = !viewModel.pictureZoomSuppressed
        #else
        let placesPicture = area != nil
        #endif
        if placesPicture, let layer, layer.videoRect.isEmpty { return }
        var transform = CGAffineTransform.identity
        #if os(iOS)
        // The zoom is computed for the full area our own layers fill (the screen, or the upright half of a
        // folded iPhone Duo). AVKit's layer is smaller and needs its own way there.
        var layerTransform = CGAffineTransform.identity
        if let layer, !layer.videoRect.isEmpty, placesPicture {
            let screen = stillView.bounds.size
            if let area {
                transform = PictureFillGeometry.transform(presentationSize: layer.videoRect.size, area: area,
                                                          bounds: screen, scaling: scaling)
            }
            let container = layer.superlayer ?? view.layer
            layerTransform = Self.screenTransform(
                zoom: transform, videoRect: layer.videoRect, layerBounds: layer.bounds, layerCentre: layer.position,
                screen: screen,
                screenCentre: container.convert(CGPoint(x: stillView.bounds.midX, y: stillView.bounds.midY),
                                                from: stillView.layer))
        }
        #else
        if let area, let layer, !layer.videoRect.isEmpty {
            transform = PictureFillGeometry.transform(plane: layer.videoRect, area: area,
                                                      bounds: layer.bounds.size, scaling: scaling)
        }
        let layerTransform = transform
        #endif
        if let area, layer == nil {
            // No AVKit layer (the software path, or a native one AVKit has not built yet): the held still
            // has to match the engine's zoomed surface under it.
            transform = PictureFillGeometry.transform(presentationSize: viewModel.videoSize, area: area,
                                                      bounds: stillView.bounds.size, scaling: scaling)
        }
        if let layer, applyPictureZoom(layerTransform, to: layer, animated: animated) {
            let areaText = area.map {
                String(format: "(%.3f,%.3f,%.3f,%.3f)", $0.minX, $0.minY, $0.width, $0.height)
            } ?? "none"
            LogTap.shared.note("[Picture] choice=\(viewModel.activePictureChoice.logName) area=\(areaText) "
                + "plane=\(Int(layer.videoRect.width))x\(Int(layer.videoRect.height)) "
                + String(format: "scale=%.3f layerScale=%.3f", transform.a, layerTransform.a)
                + (animated ? " animated" : "")
                + pictureZoomTargetNote(for: layer))
        }
        #if os(tvOS)
        pipController.setPictureTransform(transform, animated: animated)
        #else
        pipPicture.setZoom(transform, animated: animated)
        #endif
        stillView.layer.sublayerTransform = CATransform3DMakeAffineTransform(transform)
    }

    /// Puts the zoom on AVKit's render layer, or on iOS on its parent. Returns whether anything changed.
    ///
    /// iOS: the render layer is the backing layer of a view (`__AVPlayerLayerView`), and UIKit keeps that
    /// view's frame through a transform by shrinking its bounds. A 1.3 zoom shrank the bounds by 1.3 at
    /// once, so the picture flashed bigger and came straight back (Sodalite#271, measured in an iOS 26
    /// simulator 2026-12-18). A sublayerTransform on the parent stays put and leaves the layout alone.
    /// tvOS keeps the layer's own transform, which holds there.
    private func applyPictureZoom(_ transform: CGAffineTransform, to layer: AVPlayerLayer, animated: Bool) -> Bool {
        #if os(iOS)
        if let container = layer.superlayer, layer.delegate is UIView {
            if let old = pictureZoomContainer, old !== container, !CATransform3DIsIdentity(old.sublayerTransform) {
                Self.setTransform(.identity, on: old, keyPath: "sublayerTransform", animated: false)
            }
            pictureZoomContainer = container
            if !CATransform3DIsIdentity(layer.transform) {
                Self.setTransform(.identity, on: layer, animated: false)
            }
            let target = Self.containerTransform(transform, for: layer, in: container)
            guard CATransform3DGetAffineTransform(container.sublayerTransform) != target else { return false }
            Self.setTransform(target, on: container, keyPath: "sublayerTransform", animated: animated)
            return true
        }
        // A layer that is not view-backed takes the zoom itself, so a container must not zoom it again.
        if let old = pictureZoomContainer, !CATransform3DIsIdentity(old.sublayerTransform) {
            Self.setTransform(.identity, on: old, keyPath: "sublayerTransform", animated: false)
        }
        pictureZoomContainer = nil
        #endif
        guard layer.affineTransform() != transform else { return false }
        Self.setTransform(transform, on: layer, animated: animated)
        return true
    }

    /// Where the zoom went, for the `[Picture]` line. On iOS the container zooms every sublayer, and the
    /// simulator showed one empty UIView next to the render view; a device log tells if there is more.
    private func pictureZoomTargetNote(for layer: AVPlayerLayer) -> String {
        #if os(iOS)
        if let container = pictureZoomContainer, layer.superlayer === container {
            return " target=container siblings=\((container.sublayers?.count ?? 1) - 1)"
        }
        #endif
        return " target=layer"
    }

    /// `zoom` (about the screen's centre) for AVKit's render layer on iOS, which is not full screen: AVKit
    /// shrinks it to the video and keeps it clear of the Dynamic Island. A 2.39 film on an iPhone 17 gets
    /// 772x323 at x 51 on an 874x402 screen (iOS 27.2 simulator), so a zoom measured against the layer left
    /// Fill (2.39:1) at 1.0 with black sides (Sodalite#271). Pivots on the layer's centre.
    static func screenTransform(zoom: CGAffineTransform, videoRect: CGRect, layerBounds: CGRect,
                                layerCentre: CGPoint, screen: CGSize, screenCentre: CGPoint) -> CGAffineTransform {
        guard let plane = PictureFillGeometry.fitPlane(presentationSize: videoRect.size, bounds: screen) else { return zoom }
        let scale = zoom.a * plane.width / videoRect.width
        return CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale,
            tx: screenCentre.x - layerCentre.x + zoom.tx - scale * (videoRect.midX - layerBounds.midX),
            ty: screenCentre.y - layerCentre.y + zoom.ty - scale * (videoRect.midY - layerBounds.midY))
    }

    /// A sublayerTransform pivots on the parent's anchor point, the zoom on the layer's own position.
    static func containerTransform(_ transform: CGAffineTransform, for layer: CALayer,
                                   in container: CALayer) -> CGAffineTransform {
        let pivot = CGPoint(x: container.bounds.minX + container.bounds.width * container.anchorPoint.x,
                            y: container.bounds.minY + container.bounds.height * container.anchorPoint.y)
        let dx = layer.position.x - pivot.x
        let dy = layer.position.y - pivot.y
        return CGAffineTransform(translationX: -dx, y: -dy)
            .concatenating(transform)
            .concatenating(CGAffineTransform(translationX: dx, y: dy))
    }

    /// An explicit animation, because AVKit's render layer and the tvOS PiP source layer can be a view's
    /// backing layer, and a view answers no action for its layer outside a UIView animation block: a
    /// transaction's duration did nothing there and the zoom jumped.
    static func setTransform(_ transform: CGAffineTransform, on layer: CALayer,
                             keyPath: String = "transform", animated: Bool) {
        let target = CATransform3DMakeAffineTransform(transform)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if animated {
            let current = (layer.presentation() ?? layer).value(forKeyPath: keyPath) as? NSValue
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = current ?? NSValue(caTransform3D: CATransform3DIdentity)
            animation.toValue = NSValue(caTransform3D: target)
            animation.duration = 0.35
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(animation, forKey: "sodalite.fill")
        } else {
            layer.removeAnimation(forKey: "sodalite.fill")
        }
        layer.setValue(NSValue(caTransform3D: target), forKeyPath: keyPath)
        CATransaction.commit()
    }

    /// AVKit's render layer for the current player, cached weakly and re-found when AVKit swaps it.
    /// Its `videoRect` is observed so the zoom lands once the first frame gives the plane a size.
    private func avkitPictureLayer() -> AVPlayerLayer? {
        guard let avPlayer = player else { return nil }
        if let cached = pictureLayer, cached.player === avPlayer, cached.superlayer != nil { return cached }
        guard let found = findAVKitRenderLayer(for: avPlayer) else { return nil }
        pictureLayer = found
        pictureLayerObservation = found.observe(\.videoRect, options: [.old, .new]) { [weak self] _, change in
            guard change.oldValue != change.newValue else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.applyPictureGeometry() } }
        }
        return found
    }

    /// The AVPlayerLayer AVKit renders `avPlayer` with. One search for the zoom and the diagnostics, so
    /// both name the same layer.
    private func findAVKitRenderLayer(for avPlayer: AVPlayer) -> AVPlayerLayer? {
        #if os(tvOS)
        // The PiP source layer sits in the same tree with the same player; it is zoomed separately.
        let excluded: CALayer? = pipController.sourceView.layer
        #else
        let excluded: CALayer? = pipPicture.layer
        #endif
        func find(_ layer: CALayer) -> AVPlayerLayer? {
            if layer === excluded { return nil }
            if let pl = layer as? AVPlayerLayer, pl.player === avPlayer { return pl }
            for sub in layer.sublayers ?? [] { if let hit = find(sub) { return hit } }
            return nil
        }
        return viewIfLoaded.flatMap { find($0.layer) }
    }

    #if os(iOS)
    /// The zoom comes off for a rotation or resize and goes back on once the new bounds are in place,
    /// since the old one is computed for the old plane.
    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        if let container = pictureZoomContainer, !CATransform3DIsIdentity(container.sublayerTransform) {
            Self.setTransform(.identity, on: container, keyPath: "sublayerTransform", animated: false)
        }
        // A layer that is not view-backed carries the zoom itself, and UIKit would lay it out through it.
        if let layer = pictureLayer, !CATransform3DIsIdentity(layer.transform) {
            Self.setTransform(.identity, on: layer, animated: false)
        }
        // The videoRect observation fires while the new size is laid out; it must not put the zoom
        // back before the layout is done.
        pictureSizeTransitionActive = true
        updatePiPPictureVisibility()
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            self?.pictureSizeTransitionActive = false
            self?.updatePiPPictureVisibility()
            self?.applyPictureGeometry()
        }
    }
    #endif

    /// Mount aetherView in AVKit's contentOverlayView for the SW (dav1d) path. Idempotent. contentOverlayView sits between AVKit's player layer and chrome, so engine frames render above the empty player surface and below our overlay.
    private func mountAetherViewIfNeeded() {
        guard !aetherViewMounted else { return }
        let host = contentOverlayView ?? view!
        host.insertSubview(aetherView, at: 0)
        aetherView.frame = host.bounds
        aetherView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        viewModel.player.bind(view: aetherView)
        aetherViewMounted = true
        #if os(iOS)
        externalDisplayAccessory.setActive(true, on: self)
        #endif
    }

    private func unmountAetherViewIfNeeded() {
        #if os(iOS)
        if externalSoftwareVideo.isShowingVideo {
            externalSoftwareVideo.tearDown(engine: viewModel.player)
            syncExternalPlaybackDestination()
        }
        externalDisplayAccessory.setActive(false, on: self)
        #endif
        guard aetherViewMounted else { return }
        viewModel.player.unbind(view: aetherView)
        aetherView.removeFromSuperview()
        aetherViewMounted = false
    }

    /// Audio-before-video diagnostic: KVO `isReadyForDisplay` on the AVPlayerLayer bound to `avPlayer` (walked from the tree; AVKit creates it async after `self.player`, so retry). Diff against engine `timeControlStatus=playing` stamps = black-screen-with-audio window.
    /// Sodalite#34: the native WebVTT rendition is needed whenever the video leaves this VC's own view
    /// hierarchy, where the on-frame subtitle overlay can't draw: a PiP window (pipActive) or an external screen
    /// (externalPlaybackActive, wired HDMI adapter or AirPlay). Both sources funnel through here so deactivating
    /// one while the other is still active doesn't hand subtitles back to the invisible overlay; the overlay
    /// takes back over only once BOTH are inactive.
    func syncNativeSubtitleRendering() {
        // The software path draws the cues into the frames itself, a window shows them as they are.
        let windowNeedsRendition = pipActive && viewModel.player.playbackBackend != .software
        let shouldRenderNatively = windowNeedsRendition || externalPlaybackActive
        // The zoom belongs to this screen; a PiP window or an external screen shows the plain picture.
        viewModel.pictureZoomSuppressed = shouldRenderNatively
        guard shouldRenderNatively != nativeSubtitleRenderingApplied else { return }
        nativeSubtitleRenderingApplied = shouldRenderNatively
        if shouldRenderNatively {
            viewModel.enterNativeSubtitleRendering()
        } else {
            viewModel.exitNativeSubtitleRendering()
        }
    }

    #if os(tvOS)
    /// Button visibility: the native player, or an upscaled title that would play there. tvOS AVKit never
    /// evaluates a sample-buffer ContentSource (framework limitation, see the softwarePiPSource sink
    /// comment), so any other SW title gets no button here; SW-PiP is iOS-only until the OS closes that gap.
    private func updatePiPAvailability() {
        viewModel.isPiPAvailable = mode.offersPictureInPicture
            && AVPictureInPictureController.isPictureInPictureSupported()
            && (viewModel.player.currentAVPlayer != nil || pipWaitsBehindUpscaler)
        if !viewModel.isPiPAvailable {
            viewModel.isPiPPossible = false
        } else if pipWaitsBehindUpscaler {
            viewModel.isPiPPossible = true
        }
    }

    /// Only the upscaler keeps this title off the native player, so the button works through a reload
    /// without it (`leaveUpscalingForPictureInPicture`).
    private var pipWaitsBehindUpscaler: Bool {
        viewModel.player.currentAVPlayer == nil && viewModel.player.upscalerHoldsSoftwarePath
    }

    /// Coordinator callback when the PiP window ends (restore or close): clear the handoff flags, re-bind
    /// AVKit (unbound during PiP, see the handoff), and hand subtitles back to the on-frame overlay.
    func pipDidEnd() {
        pipActive = false
        viewModel.player.pictureInPictureActive = false
        if let avPlayer = viewModel.player.currentAVPlayer, player !== avPlayer {
            player = avPlayer
            // Each `self.player` assignment resets videoGravity to .resizeAspect.
            applyPictureGeometry()
        }
        syncNativeSubtitleRendering()
    }
    #endif

    #if os(iOS)
    private func setUpPictureInPicture() {
        guard mode.offersPictureInPicture, PictureInPictureSession.isSupported else { return }
        let session = PictureInPictureSession(engine: viewModel.player)
        session.canStartAutomaticallyFromInline = true
        session.events.sink { [weak self] in self?.handlePictureInPicture($0) }.store(in: &pipEvents)
        session.closesWindowWhenGivingUp(viewModel).store(in: &pipEvents)
        pipSession = session
    }

    private func handlePictureInPicture(_ event: PictureInPictureSession.Event) {
        LogTap.shared.note("[PiP] \(event)")
        switch event {
        case .willStart:
            pipActive = true
        case .didStart:
            syncNativeSubtitleRendering()
        case .replaced:
            pipPicture.show(viewModel.player.nativePlayerLayer)
            syncNativeSubtitleRendering()
        case .failedToStart, .didStop:
            pipActive = false
            pipPicture.show(viewModel.player.nativePlayerLayer)
            syncNativeSubtitleRendering()
        case .willStop, .replacementStarted, .replacementFailed:
            break
        }
    }

    /// Off during a rotation, because a bare layer jumps where AVKit's view animates, and while an
    /// external screen has the picture, so AVKit's note about it stays readable.
    private func updatePiPPictureVisibility() {
        pipPicture.isHidden = externalPlaybackActive || (pictureSizeTransitionActive && !pipActive)
    }

    /// Sodalite#34: wired HDMI (via usesExternalPlaybackWhileExternalScreenIsActive) and AirPlay both flip
    /// isExternalPlaybackActive, moving the video onto an external screen where the on-frame overlay isn't
    /// visible, exactly like PiP. Route it through the same native-rendering switch. `.initial` re-syncs after a
    /// player rebind (audio switch) that may land with an already-active external screen.
    private func observeExternalPlayback(for avPlayer: AVPlayer) {
        externalPlaybackObservation?.invalidate()
        externalPlaybackObservation = avPlayer.observe(
            \.isExternalPlaybackActive, options: [.new, .initial]
        ) { [weak self] player, _ in
            let active = player.isExternalPlaybackActive
            LogTap.shared.note("[AirPlay] external playback active=\(active)")
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.externalPlaybackActive = active
                self.syncNativeSubtitleRendering()
                self.updateExternalSubtitleWindow()
                self.syncExternalPlaybackDestination()
            }
        }
    }

    /// Sodalite#156: translate the flag into the destination the overlay's remote view names. Asked on
    /// every external-playback edge and on every route change, because switching receivers mid-session
    /// changes the name without touching the flag.
    private func syncExternalPlaybackDestination() {
        if externalSoftwareVideo.isShowingVideo {
            viewModel.setExternalPlaybackDestination(.externalDisplay)
            return
        }
        guard externalPlaybackActive else {
            viewModel.setExternalPlaybackDestination(nil)
            return
        }
        let ports = AVAudioSession.sharedInstance().currentRoute.outputs
            .map { (type: $0.portType, name: $0.portName) }
        viewModel.setExternalPlaybackDestination(ExternalPlaybackPresentation.destination(ports: ports))
    }

    /// Sodalite#189: the software path has no AVKit external playback, so a wired display only mirrors
    /// the device until the picture is moved into a window on the display's own scene.
    private func updateExternalSoftwareVideo(connecting: UIWindowScene? = nil) {
        guard !detached else { return }
        externalSoftwareVideo.update(engine: viewModel.player, viewModel: viewModel, connecting: connecting)
        syncExternalPlaybackDestination()
    }

    @objc private func externalSceneDidChange(_ note: Notification) {
        guard (note.object as? UIWindowScene)?.session.role == .windowExternalDisplayNonInteractive else { return }
        let event = note.name == UIScene.willConnectNotification ? "connect" : "disconnect"
        LogTap.shared.note("[ExternalVideo] scene \(event) backend=\(viewModel.player.playbackBackend)")
        // A disconnecting scene can still be listed among the connected ones while this runs.
        if note.name == UIScene.didDisconnectNotification {
            externalSoftwareVideo.tearDown(engine: viewModel.player)
            syncExternalPlaybackDestination()
            return
        }
        updateExternalSoftwareVideo(connecting: note.object as? UIWindowScene)
    }

    /// Sodalite#98: draw the subtitle overlay on a wired external screen, which the app can only do by
    /// owning that screen. Recomputed on external-playback changes, screen connect/disconnect, subtitle
    /// selection, and the engine's nativeSubtitleRenditionsServed signal (a serving change means a
    /// rebuilt item, so the decision is re-run against the new player).
    func updateExternalSubtitleWindow() {
        let scenePresent = ExternalSubtitleWindowController.currentExternalScene() != nil
        // While AVKit's external playback drives the display there is no scene to find, so a wired display
        // has to be recognised by its audio route (the engine's own wired-vs-AirPlay discriminator).
        // AirPlay is excluded by construction: it has no local screen to draw on.
        let externalDisplayAttached = scenePresent || (externalPlaybackActive && Self.wiredHDMIRouteActive())
        let subtitleSelected = viewModel.activeSubtitleIndex != nil
        let shouldOwn = ExternalSubtitleWindowDecision.shouldOwnExternalScreen(
            externalDisplayAttached: externalDisplayAttached,
            subtitleSelected: subtitleSelected,
            handoverFailed: externalSubtitleWindow.handoverFailed)
        // Every decision input, so a reporter's log says which one blocked the takeover instead of
        // leaving the silent no-op path unlogged. The serving state and the audio route are no longer
        // inputs but stay in the line: they are what tells a report on a display with no audio apart
        // from one where the route was fine and the scene never arrived.
        LogTap.shared.note(
            "[ExternalSubs] decide own=\(shouldOwn) attached=\(externalDisplayAttached) scene=\(scenePresent) sub=\(subtitleSelected) extPlayback=\(externalPlaybackActive) failed=\(externalSubtitleWindow.handoverFailed) nativeServed=\(viewModel.player.nativeSubtitleRenditionsServed) route=\(Self.audioRoutePorts()) scenes=\(ExternalSubtitleWindowController.connectedSceneRoles())")
        externalSubtitleWindow.update(
            shouldOwnExternalScreen: shouldOwn,
            player: viewModel.player.currentAVPlayer,
            viewModel: viewModel)
    }

    /// A wired HDMI adapter reports `.HDMI` as the audio output; a wireless AirPlay receiver reports
    /// `.airPlay`. Mirrors AetherEngine's `isWiredHDMIExternalDisplay`.
    private static func wiredHDMIRouteActive() -> Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .HDMI }
    }

    /// Current audio output ports, for the decision log: an external display whose audio stays on the
    /// device (a monitor with no speakers) leaves `attached` false until its scene arrives, and only the
    /// route tells that apart from a display the app was simply never handed a scene for.
    private static func audioRoutePorts() -> String {
        let ports = AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portType.rawValue }
        return ports.isEmpty ? "none" : ports.joined(separator: ",")
    }

    private func registerExternalScreenObservers() {
        guard externalScreenObservers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [UIScene.willConnectNotification, UIScene.didDisconnectNotification] {
            let event = name == UIScene.willConnectNotification ? "connect" : "disconnect"
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    LogTap.shared.note("[ExternalSubs] scene \(event)")
                    self?.updateExternalSubtitleWindow()
                }
            }
            externalScreenObservers.append(token)
        }
        // Sodalite#156: switching from one receiver to another leaves isExternalPlaybackActive true
        // throughout, so the KVO never fires and only the route says the name changed.
        let routeToken = center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncExternalPlaybackDestination() }
        }
        externalScreenObservers.append(routeToken)
    }
    #endif

    private func observeAVKitRenderLayer(for avPlayer: AVPlayer, attempt: Int = 0) {
        avkitLayerObservation?.invalidate()
        avkitLayerObservation = nil

        guard let layer = findAVKitRenderLayer(for: avPlayer) else {
            guard attempt < 20 else {
                LogTap.shared.note("[AVKitLayer] render layer NOT found after \(attempt) attempts")
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, self.player === avPlayer else { return }
                self.observeAVKitRenderLayer(for: avPlayer, attempt: attempt + 1)
            }
            return
        }

        let attachedAt = Date()
        LogTap.shared.note("[AVKitLayer] observing render layer (found on attempt \(attempt), ready=\(layer.isReadyForDisplay))")
        // AVKit often builds this layer after `self.player` is set, when the rebind's apply found none.
        // Without this the zoom stayed off after a quality change until the next layout pass.
        if attempt > 0 { applyPictureGeometry() }
        avkitLayerObservation = layer.observe(
            \.isReadyForDisplay, options: [.new, .initial]
        ) { layer, change in
            let elapsed = Date().timeIntervalSince(attachedAt)
            LogTap.shared.note(
                "[AVKitLayer] isReadyForDisplay=\(change.newValue ?? layer.isReadyForDisplay) t+\(String(format: "%.2f", elapsed))s after attach"
            )
        }

        avkitLayerSampler?.cancel()
        avkitLayerSampler = Task { @MainActor [weak self] in
            // Sample 1 Hz for 30s, emit only on state change (ready, videoRect, tcs, clock advancing) so steady-state repeats don't flood the log.
            var lastSignature: String?
            for _ in 0..<30 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled, self.player === avPlayer else { return }
                let stamp = String(format: "%.0f", Date().timeIntervalSince(attachedAt))
                // Re-find each tick: AVKit may have swapped its internal layer (identity in log exposes it).
                guard let current = self.findAVKitRenderLayer(for: avPlayer) else {
                    let sig = "GONE"
                    if sig != lastSignature {
                        lastSignature = sig
                        LogTap.shared.note("[AVKitLayer] sample t+\(stamp)s: layer GONE")
                    }
                    continue
                }
                // A swapped render layer starts without the Fill zoom, and since 7491668f no videoRect loop
                // re-applies it by accident. Not seen on a device yet, but this pass finds it for free.
                // Drop the cache first: an old layer AVKit detached with its parent still passes the cache's
                // superlayer check, and the apply would keep zooming it.
                if current !== self.pictureLayer {
                    self.pictureLayerObservation?.invalidate()
                    self.pictureLayerObservation = nil
                    self.pictureLayer = nil
                    self.applyPictureGeometry()
                }
                let r = current.videoRect
                let t = avPlayer.currentTime().seconds
                let tcs = avPlayer.timeControlStatus.rawValue
                // Quantize clock to "is it advancing" (whole seconds) so a normal tick isn't a change every sample but a stall collapses to one signature.
                let clockBucket = t.isFinite ? Int(t) : -1
                let sig = "\(ObjectIdentifier(current))|\(current.isReadyForDisplay)|\(Int(r.width))x\(Int(r.height))|\(tcs)|\(clockBucket > 0)"
                guard sig != lastSignature else { continue }
                lastSignature = sig
                LogTap.shared.note(
                    "[AVKitLayer] sample t+\(stamp)s layer=\(String(UInt(bitPattern: ObjectIdentifier(current).hashValue), radix: 16)) "
                    + "ready=\(current.isReadyForDisplay) videoRect=\(Int(r.width))x\(Int(r.height)) "
                    // -1.0, not -1: with CVarArg as the contextual type the
                    // ternary's branches coerce independently, so a bare -1
                    // becomes Int and mismatches "%.2f" at runtime (fired
                    // exactly when the clock went nan during a live stall).
                    + "clock=\(String(format: "%.2f", t.isFinite ? t : -1.0)) tcs=\(tcs)"
                )
            }
        }
    }

    #if os(iOS)
    // The session mask applies while a lock is engaged (during playback) and, on the way out, while the
    // exit rotation back to the entry orientation is in flight. Player and app root read that same mask,
    // so the dismiss transition always shares a common orientation with the app it returns to instead of
    // stalling on a black frame. Follow mode (mask nil) rotates freely the whole session. iPad allows all.
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        if UIDevice.current.userInterfaceIdiom == .pad { return .all }
        return PlayerOrientation.playerMask ?? .allButUpsideDown
    }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        PlayerOrientation.presentationOrientation
    }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    #endif

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        #if os(iOS)
        PlayerOrientation.engage(locked: viewModel.preferences.appliesRotationLock, session: orientationSession)
        viewModel.startVolumeObservation()
        #endif
        // Kick off playback as the modal starts appearing so network/demuxer work overlaps the present-then-layout sequence.
        guard !hasLaunched else { return }
        hasLaunched = true
        guard mode.launchesPlayback else { return }
        // Tracked launch: a back-press during loading cancels this task (latches teardown) so an in-flight load can't resume into player.load() after dismissal and leave audio behind a gone player.
        viewModel.beginPlayback()
    }

    @discardableResult
    private func addPressGesture(_ type: UIPress.PressType, action: Selector) -> UITapGestureRecognizer {
        let tap = UITapGestureRecognizer(target: self, action: action)
        tap.allowedPressTypes = [NSNumber(value: type.rawValue)]
        view.addGestureRecognizer(tap)
        ourGestureRecognizers.append(tap)
        return tap
    }

    @discardableResult
    private func addHoldGesture(_ type: UIPress.PressType, action: Selector) -> UILongPressGestureRecognizer {
        let hold = UILongPressGestureRecognizer(target: self, action: action)
        hold.allowedPressTypes = [NSNumber(value: type.rawValue)]
        hold.minimumPressDuration = 0.35
        view.addGestureRecognizer(hold)
        ourGestureRecognizers.append(hold)
        return hold
    }

    /// Disable every AVKit-owned recognizer (arrow→10s skip, pan→scrub, select→toggle) except ours; without this the hidden chrome's gestures still fire and eat presses. Idempotent.
    private func suppressAVKitGestures() {
        let ours = Set(ourGestureRecognizers.map { ObjectIdentifier($0) })
        Self.suppressGestures(on: view, exclude: ours, skippingSubtreesOf: ownedSubtrees)
    }

    /// The subtrees this walk must not enter, the same set `suppressAVKitChrome` preserves. They are
    /// ours: the engine's render surface and the SwiftUI overlay that draws the whole player UI.
    private var ownedSubtrees: Set<ObjectIdentifier> {
        var ids: Set<ObjectIdentifier> = [ObjectIdentifier(aetherView)]
        if let host = overlayHostingView { ids.insert(ObjectIdentifier(host)) }
        return ids
    }

    /// Disable every gesture recognizer AVKit owns, without descending into the subtrees we own
    /// (#121). The walk used to run the entire hierarchy, so each layout pass also switched off the
    /// recognizers SwiftUI had installed inside our overlay: the stats panel's scroll gesture and
    /// every button tap in it. That is invisible until something creates a recognizer and no rebuild
    /// follows to replace it, which is exactly a rotation with the panel already open. The panel
    /// stayed on screen, correctly laid out and reachable by hit testing, and dead.
    ///
    /// `exclude` remains for individual recognizers we install on AVKit's own view; the subtree skip
    /// is what protects everything SwiftUI creates and re-creates below us, which we can never
    /// enumerate ahead of time.
    static func suppressGestures(on v: UIView,
                                 exclude: Set<ObjectIdentifier>,
                                 skippingSubtreesOf skip: Set<ObjectIdentifier>) {
        if skip.contains(ObjectIdentifier(v)) { return }
        if let grs = v.gestureRecognizers {
            for gr in grs where !exclude.contains(ObjectIdentifier(gr)) {
                gr.isEnabled = false
            }
        }
        for sub in v.subviews {
            suppressGestures(on: sub, exclude: exclude, skippingSubtreesOf: skip)
        }
    }

    /// alpha=0 AVKit's chrome views (kept rendered because the transport-bar flag is needed for CC skips). The skip handler lives on AVPlayerViewController, not the chrome, so hiding optically doesn't break it. Class-name matching is runtime introspection (not private-API dispatch), App Store review allows it.
    private func suppressAVKitChrome() {
        let preserved: Set<ObjectIdentifier> = {
            var ids: Set<ObjectIdentifier> = [
                ObjectIdentifier(aetherView)
            ]
            if let host = overlayHostingView {
                ids.insert(ObjectIdentifier(host))
            }
            if let overlay = contentOverlayView {
                ids.insert(ObjectIdentifier(overlay))
            }
            return ids
        }()
        hideChrome(on: view, preserve: preserved)
    }

    private func hideChrome(on v: UIView, preserve: Set<ObjectIdentifier>) {
        if preserve.contains(ObjectIdentifier(v)) { return }
        let typeName = String(describing: type(of: v))
        // Sodalite#177: iOS 26+ draws a full-screen AVMobileGlassBackgroundDimmingView (black at 0.40)
        // under its controls, which darkened the picture to 60% for as long as AVKit showed them: a few
        // seconds on the native path, the whole session on the SW path (no player, controls never hide).
        // AVKit drives its alpha without a layout pass, so a zeroed alpha comes back; hidden sticks.
        if typeName.contains("Dimming") {
            v.isHidden = true
            return
        }
        // Keywords matched against AVKit's runtime view hierarchy: Controls (_AVPlayerControlsView), Transport (scrubber), Info (title/_AVPlayerInfoView), Menu (AVInfoMenuCell picker rows), Focus (_AVFocusContainerView). Match Focus not Container (too broad).
        let isChrome = typeName.contains("Controls")
            || typeName.contains("Transport")
            || typeName.contains("Chrome")
            || typeName.contains("Info")
            || typeName.contains("Focus")
            || typeName.contains("Menu")
        if isChrome {
            v.alpha = 0
            return
        }
        for sub in v.subviews {
            hideChrome(on: sub, preserve: preserve)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // A PiP restore presents this controller again, and its next exit has to reach the launcher too.
        dismissSent = false
        PlayerModalPresence.notifyDidChange()
        suppressAVKitGestures()
        suppressAVKitChrome()
        #if os(tvOS)
        remoteSurface.start()
        remoteJog.allowed = { [weak self] in self?.jogSpan() }
        remoteJog.landedOnButtonRow = { [weak self] in
            guard let self else { return false }
            return viewModel.showControls && (jogTouchFocus ?? viewModel.controlsFocus) != .progressBar
        }
        remoteJog.onEvent = { [weak self] in self?.handleJog($0) }
        remoteJog.onTouchBegan = { [weak self] in
            guard let self else { return }
            // Hidden controls come back on the progress bar.
            jogTouchFocus = viewModel.showControls ? viewModel.controlsFocus : .progressBar
        }
        remoteJog.start()
        #endif
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if owesTakenAway {
            owesTakenAway = false
            LogTap.shared.note("[NowPlaying] host \(diagnosticID) left with its presenter, releasing the launcher")
            onTakenAway?()
        }
        PlayerModalPresence.notifyDidChange()
        #if os(tvOS)
        remoteSurface.stop()
        remoteJog.stop()
        panConsumedByJog = false
        #endif
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // AVKit re-attaches recognizers and fades chrome back in on layout passes; re-suppress every pass.
        suppressAVKitGestures()
        suppressAVKitChrome()
        // Re-pin the overlay to the final bounds: autoresizing alone can inherit a transitional size
        // when the modal presents mid-rotation (follow-rotation mode presents in whatever orientation
        // the user holds), leaving the controls a few points wider than the screen in portrait.
        if let host = overlayHostingView, host.frame != view.bounds {
            host.frame = view.bounds
        }
        if viewModel.pictureSurfaceSize != view.bounds.size {
            viewModel.pictureSurfaceSize = view.bounds.size
            #if os(tvOS)
            applyPictureGeometry()
            #endif
        }
        #if os(iOS)
        updateFoldLayout()
        // AVKit can move its render layer without a new videoRect size.
        applyPictureGeometry()
        #endif
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // HDR/SDR display-mode switches fire viewWillDisappear without dismissing; only stop playback on a real dismiss.
        // PiP also dismisses this VC on start (isBeingDismissed) but playback must continue in the PiP window,
        // so skip the stop while PiP is active (else the engine idles and PiP closes instantly).
        guard (isBeingDismissed || isMovingFromParent), !pipActive else { return }
        #if os(iOS)
        PlayerOrientation.unlock(session: orientationSession)
        endKeyboardTransport()
        #endif
        let stops = mode.stopsOnDismiss && !handingOff
        unbindForDismissal(path: "viewWillDisappear", stops: stops)
        if stops, !dismissSent { owesTakenAway = true }
        // A tile or a hand-off leaves the view model playing; dropping this surface lets the grid's take the layer back.
        guard stops else {
            detached = true
            return
        }
        viewModel.stopPlayback()
        PlayerHostDiagnostics.noteAftermath("stop")
    }

    /// Takes the picture and AVKit's player away from this controller, and says so in the log with what
    /// AVKit believed either side of it (Sodalite#175 diagnostics).
    private func unbindForDismissal(path: String, stops: Bool) {
        let before = nowPlayingFacts
        unmountAetherViewIfNeeded()
        viewModel.player.unbindStillView(stillView)
        player = nil
        #if os(iOS)
        // Playback ends here, so the window goes with it. Its did-stop would arrive when the engine may
        // already play the next title, so it is not listened to and the flag comes down now.
        pipEvents.removeAll()
        viewModel.onErrorShown = nil
        if pipActive {
            pipSession?.stop()
            pipActive = false
            viewModel.player.pictureInPictureActive = false
        }
        pipSession = nil
        pipPicture.show(nil)
        #endif
        let bound = playerBoundAt.map { String(format: "%.1fs", Date().timeIntervalSince($0)) } ?? "never"
        LogTap.shared.note(
            "[NowPlaying] host \(diagnosticID) unbind path=\(path) mode=\(mode) stops=\(stops) "
            + "engine=\(lifecycleSessionFacts) boundFor=\(bound) before[\(before)] after[\(nowPlayingFacts)] "
            + "live=[\(PlayerHostDiagnostics.liveSummary())]")
    }

    /// One controller in a `PlayerHostDiagnostics` listing.
    var diagnosticSummary: String {
        var facts = "\(diagnosticID) \(mode)"
        if detached { facts += " detached" }
        if handingOff { facts += " handedOff" }
        if pipActive { facts += " pipActive" }
        facts += presentingViewController == nil ? " offscreen" : " presented"
        return facts + " \(nowPlayingFacts)"
    }

    /// What this controller holds that could keep a Now Playing registration alive. The AVKit half reads
    /// internals by name, so it exists in Debug builds only: the App Store's static analysis finds the strings.
    private var nowPlayingFacts: String {
        var facts = "player=\(player == nil ? "nil" : "set")"
        #if os(tvOS)
        facts += " pip=\(pipController.diagnosticFacts)"
        #endif
        #if DEBUG
        func flag(_ object: NSObject, getter: String, key: String) -> String {
            guard object.responds(to: NSSelectorFromString(getter)) else { return "?" }
            return (object.value(forKey: key) as? Bool).map { $0 ? "1" : "0" } ?? "?"
        }
        facts += " avkitActive=\(flag(self, getter: "isActiveNowPlaying", key: "activeNowPlaying"))"
        facts += " otherVCActive=\(flag(self, getter: "_isAnotherPlayerViewControllerNowPlaying", key: "_isAnotherPlayerViewControllerNowPlaying"))"
        if let ivar = class_getInstanceVariable(AVPlayerViewController.self, "_mediaRemoteManager"),
           let manager = object_getIvar(self, ivar) as? NSObject {
            facts += " mgrNowPlaying=\(flag(manager, getter: "isNowPlaying", key: "nowPlaying"))"
            facts += " mgrPublishing=\(flag(manager, getter: "isPublishing", key: "publishing"))"
        } else {
            facts += " mgr=nil"
        }
        #endif
        return facts
    }

    /// Sodalite#175: give the playing view model to multiview. The coordinator dismisses this controller,
    /// and `handingOff` keeps that dismiss from stopping playback.
    func handOffToMultiview() {
        guard let onEnterMultiview else { return }
        #if os(tvOS)
        viewModel.cancelPendingPictureInPicture()
        #endif
        // Set before the call: the coordinator's dismiss of this controller must already see a hand-off.
        handingOff = true
        detached = true
        guard onEnterMultiview(viewModel) else {
            handingOff = false
            detached = false
            return
        }
        // The session owns lifecycle from here; a still-alive controller must not retune tile 1 beside it.
        let center = NotificationCenter.default
        center.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
        center.removeObserver(self, name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.removeObserver(self, name: UIApplication.willResignActiveNotification, object: nil)
        unbindForDismissal(path: "handOff", stops: false)
        // The grid has no transport bar to focus, and no Play/Pause to take a paused channel out of its pause.
        viewModel.hideControls()
        if viewModel.player.state == .paused { viewModel.player.play() }
    }

    var offersMultiview: Bool { (mode.offersMultiview || mode.returnsToMultiview) && viewModel.isLiveSession }

    /// Sodalite#149: the one word that says which kind of trip this was, short enough to read next to a
    /// playhead in a log line.
    private var lifecycleSessionFacts: String {
        let state: String
        switch viewModel.player.state {
        case .idle: state = "idle"
        case .loading: state = "loading"
        case .playing: state = "playing"
        case .paused: state = "paused"
        case .seeking: state = "seeking"
        case .ended: state = "ended"
        case .error: state = "error"
        }
        return "state=\(state) backend=\(viewModel.player.playbackBackend.rawValue)"
    }

    /// Fires for the app switcher AND for the tvOS screensaver, neither of which reaches
    /// `didEnterBackground`. On its own it changes nothing; it is here so the log says the screensaver
    /// happened at all, which is the fork Sodalite#149 turns on.
    @objc private func appWillResignActive() {
        guard viewModel.hasStartedPlaying else { return }
        LogTap.shared.note("[Lifecycle] #149 resignActive: \(lifecycleSessionFacts)")
    }

    @objc private func appDidEnterBackground() {
        if viewModel.hasStartedPlaying {
            LogTap.shared.note("[Lifecycle] #149 background: \(lifecycleSessionFacts)")
        }
        wasFullyBackgrounded = true
        // Sodalite#104: what the session looked like on the way out, so the return can tell one that
        // kept playing from one that was suspended. See `liveForegroundReturn`.
        backgroundedAt = Date()
        backgroundPlayhead = viewModel.player.currentTime
        backgroundWasPlaying = viewModel.player.state == .playing
        // Background audio / PiP keep the session running on purpose; the outage watchdog must not end one
        // the viewer cannot see, so it stops probing until we are back.
        viewModel.setAppActive(false)
        // Sodalite#184: from here until the way back has asked the server, a session that is not
        // playing writes nothing. See `SuspendedSessionReturn`.
        if viewModel.hasStartedPlaying, !viewModel.isLiveSession {
            #if os(iOS)
            let backgroundAudio = backgroundWasPlaying && viewModel.player.playbackBackend != .none
            #else
            let backgroundAudio = false
            #endif
            viewModel.holdReportsForSuspension(
                pictureInPictureActive: viewModel.player.pictureInPictureActive,
                backgroundAudioPlaying: backgroundAudio)
        }
        armLiveSuspensionRelease()
        refreshTopShelfForSuspension()
    }

    /// Home pressed mid-title leaves the player without a stop report, so nothing told the shelf
    /// that this item's resume position moved, and its cell is named after the old one. tvOS asks the
    /// extension for the shelf about a second later, and the extension cannot render the missing
    /// cell itself (25 MB ceiling, see `ResumeBarArtwork.existing`). So the position goes to the
    /// server now and the app renders before it is suspended; the extension shows remote artwork for
    /// the moment in between and is asked again once the files are there.
    private func refreshTopShelfForSuspension() {
        #if os(tvOS)
        guard viewModel.hasStartedPlaying, !viewModel.isLiveSession, shelfRefreshAssertion == .invalid else { return }
        // Same strong captures as the live release below, for the same reason: an assertion nobody
        // ends is a termination.
        shelfRefreshAssertion = UIApplication.shared.beginBackgroundTask(withName: "topshelf-refresh") {
            self.endShelfRefreshAssertion()
        }
        Task { @MainActor in
            await self.viewModel.reportProgress(whileHeld: true)
            await TopShelfRefresher.refresh()
            self.endShelfRefreshAssertion()
        }
        #endif
    }

    private func endShelfRefreshAssertion() {
        guard shelfRefreshAssertion != .invalid else { return }
        UIApplication.shared.endBackgroundTask(shelfRefreshAssertion)
        shelfRefreshAssertion = .invalid
    }

    /// How long a backgrounded live session waits for the engine to give its pipeline up before the
    /// tuner is closed (#147). Comfortably past iOS's own 15 s paused-teardown grace window, and
    /// inside the background-task assertion that holds the app up for the wait, so the close has a
    /// runway rather than the last moment before suspension. tvOS tears down on the way in and never
    /// reaches the far end of this.
    static let liveSuspensionTeardownWait: TimeInterval = 18

    /// Sodalite#147: close a live session server-side when the app is going away rather than when the
    /// viewer leaves the player.
    ///
    /// A session that ends with the Apple TV (sleep, a television switched off, a kill while
    /// suspended) runs no teardown at all, and Jellyfin never reaps an open live stream, so the tuner
    /// and its growing `.ts` are held until the server restarts (#70). The app is still running at
    /// this moment, so this is the last point where anything can be said about it.
    private func armLiveSuspensionRelease() {
        viewModel.liveTunerReleasedWhileSuspended = false
        guard viewModel.isLiveSession, viewModel.activeLiveTuner != nil else { return }
        liveSuspensionRelease?.cancel()
        // A second trip while the first release is still waiting: its assertion would be overwritten
        // below and never ended (audit PHOST-205).
        endLiveSuspensionAssertion()
        let token = UUID()
        liveSuspensionToken = token
        // Without the assertion the wait and the close both die at suspension, which is the same as
        // never having sent them. Both closures hold this controller strongly on purpose: an
        // assertion nobody ends is a termination, and a weak reference that has gone is exactly the
        // case where nobody would.
        liveSuspensionAssertion = UIApplication.shared.beginBackgroundTask(
            withName: "live-tuner-release"
        ) {
            self.liveSuspensionRelease?.cancel()
            self.endLiveSuspensionAssertion()
        }
        liveSuspensionRelease = Task { @MainActor in
            await self.viewModel.releaseLiveSessionForSuspension(
                waitingForTeardownUpTo: Self.liveSuspensionTeardownWait)
            // A newer arming owns the slot and the assertion by now.
            guard self.liveSuspensionToken == token else { return }
            self.liveSuspensionRelease = nil
            self.endLiveSuspensionAssertion()
        }
    }

    private func endLiveSuspensionAssertion() {
        guard liveSuspensionAssertion != .invalid else { return }
        UIApplication.shared.endBackgroundTask(liveSuspensionAssertion)
        liveSuspensionAssertion = .invalid
    }

    /// AetherEngine #127 host adoption: the engine's paused-background grace window (and PiP keepalive)
    /// can hold the pipeline alive across a real backgrounding; only a torn-down session (backend .none)
    /// pays the reload. Reloading a live pipeline would throw away exactly the rebuild the window avoided.
    nonisolated static func foregroundReturnNeedsReload(state: PlaybackState, backend: PlaybackBackend) -> Bool {
        state != .playing && backend == .none
    }

    /// Sodalite#104: what a LIVE session needs when the app comes back from a real backgrounding.
    ///
    /// A suspended app reads nothing, so a live session that was playing when it went away comes back
    /// behind reality by the whole suspension, and its producer's frontier is that far in the past.
    /// Nothing in the DVR window can close the gap, because the window holds what was READ and the
    /// reading stopped where the suspension began: the badge can even read LIVE, since the playhead
    /// really is next to a frontier that stopped moving. Only a tune reaches the broadcast again.
    /// That is the "turn the television off and on and the channel is behind, with no way back to
    /// live" half of the report.
    ///
    /// The signal is not the engine's state but whether the playhead MOVED across the gap: background
    /// audio and the tvOS PiP keepalive keep a session running, and one that kept playing is exactly
    /// as live as it was. A session the viewer had PAUSED keeps its position, because the pause is
    /// theirs and the engine's resume clamp already says what the buffer could still hold; a torn-down
    /// pipeline tunes whatever the intent was, since there is nothing left to resume.
    enum LiveForegroundReturn: Equatable { case retune, resume }

    /// A gap this short leaves the session inside one segment of live, which the edge tolerance
    /// covers, and a tune would cost a rebuffer for nothing.
    nonisolated static let liveForegroundStaleSeconds: TimeInterval = 5
    /// The playhead is sampled either side of a gap measured on a different clock, and a session that
    /// played through pays a moment of it to the resume itself.
    nonisolated static let liveForegroundAdvanceSlack: TimeInterval = 2

    /// Sodalite#104 round 4: whether a retune on the way back comes back paused.
    ///
    /// The retune used to take the VOD return's rule ("hold paused on the resumed frame, an auto-resume
    /// after a sleep gap is startling") whatever the viewer had left, so a channel that was PLAYING when
    /// the television went off came back paused. On the software path that pause landed before the tune
    /// had a frame, and the reporter got a black screen with a frozen clock and no way out but Back. A
    /// retune is not a resume at a position the viewer has to find again: it lands on the broadcast, so
    /// it keeps the transport the viewer left, and only a session they had paused comes back paused.
    nonisolated static func liveRetuneHoldsPaused(wasPlaying: Bool) -> Bool {
        !wasPlaying
    }

    nonisolated static func liveForegroundReturn(
        needsReload: Bool,
        tunerReleased: Bool = false,
        wasPlaying: Bool,
        backgroundSeconds: TimeInterval,
        playheadAdvance: TimeInterval
    ) -> LiveForegroundReturn {
        // Sodalite#147: the suspension closed this session server-side, so there is no stream left to
        // resume onto whatever the engine still believes about its own transport.
        if tunerReleased { return .retune }
        if needsReload { return .retune }
        guard wasPlaying, backgroundSeconds > liveForegroundStaleSeconds else { return .resume }
        return playheadAdvance >= backgroundSeconds - liveForegroundAdvanceSlack ? .resume : .retune
    }

    @objc private func appDidBecomeActive() {
        // Before every early return below: the watchdog is armed by the engine phase, not by this routine,
        // and it must resume probing on any return to the foreground.
        viewModel.setAppActive(true)
        // Cancels the WAIT only (#147). A release already past that point owns its own close, and the
        // flag it set is what the live branch below reads.
        liveSuspensionRelease?.cancel()
        guard viewModel.hasStartedPlaying else { return }

        // Sodalite#149: logged on EVERY return, including the one that goes on to do nothing. A trip that
        // never backgrounded the app leaves this routine at the guard below without a trace of its own, and
        // an absent reload then reads exactly like an absent log. This line tells the two apart.
        if wasFullyBackgrounded {
            let away = backgroundedAt.map { Date().timeIntervalSince($0) } ?? 0
            LogTap.shared.note(String(format: "[Lifecycle] #149 active after a background trip of %.1fs: %@",
                                      away, lifecycleSessionFacts))
        } else {
            LogTap.shared.note(
                "[Lifecycle] #149 active, never backgrounded (screensaver or app switcher): "
                + lifecycleSessionFacts)
        }

        // App switcher lands here without didEnterBackground; decoders + audio are still alive, so nothing to rebuild.
        guard wasFullyBackgrounded else { return }
        wasFullyBackgrounded = false

        // Background playback (PiP / background audio) kept the pipeline alive + playing (nothing to
        // reload, must NOT force it paused), and a paused pipeline can survive a quick app switch inside
        // the engine's grace window (backend stays non-.none). Only the torn-down path (background
        // disabled, or the paused-in-background teardown after the window) needs the reload below.
        // Cross-platform since tvOS PiP keepalive (5.11.0): a fullscreen restore from the Home screen
        // arrives with a live, playing pipeline; the unconditional tvOS reload paused it for nothing.
        let needsReload = Self.foregroundReturnNeedsReload(state: viewModel.player.state,
                                                           backend: viewModel.player.playbackBackend)

        // A live session cannot be reloaded at a position, and this is where that used to end in a
        // spinner that never stopped. The direct-ingest path is a custom, forward-only source: the
        // engine's rebuild reopens the retained reader where the playhead was, which such an origin
        // cannot serve, so `reloadAtCurrentPosition` refuses. Measured on a device: a channel paused
        // for four minutes, the app backgrounded, the pipeline torn down by the engine's grace window
        // (#127), and on the way back the reload did nothing at all, silently, for twenty minutes.
        //
        // The answer for live is not a rebuild, it is a tune: the DVR window died with the producer,
        // so there is no position to come back to and the live edge is where the viewer is going.
        // Sodalite#104: and a live session that survived the backgrounding is not automatically live,
        // so the decision is `liveForegroundReturn` rather than the torn-down gate alone.
        if viewModel.isLiveSession {
            let gapSeconds = backgroundedAt.map { Date().timeIntervalSince($0) } ?? 0
            let advance = viewModel.player.currentTime - backgroundPlayhead
            let tunerReleased = viewModel.liveTunerReleasedWhileSuspended
            let decision = Self.liveForegroundReturn(
                needsReload: needsReload,
                tunerReleased: tunerReleased,
                wasPlaying: backgroundWasPlaying,
                backgroundSeconds: gapSeconds,
                playheadAdvance: advance)
            // Always, whichever way it goes: the numbers are what tells a suspension apart from a
            // session that played through, and a report about one cannot be read without them.
            LogTap.shared.note(String(
                format: "[Live] #104 foreground return: away %.1fs, playhead %+.1fs, "
                + "was %@, pipeline %@, tuner %@ -> %@",
                gapSeconds, advance,
                backgroundWasPlaying ? "playing" : "paused",
                needsReload ? "torn down" : "alive",
                tunerReleased ? "released on the way out" : "held",
                decision == .retune ? "tuning again" : "resuming in place")
                + (viewModel.player.sessionReloadRefusal.map { " (engine refuses a rebuild: \($0))" }
                   ?? ""))
            guard decision == .retune else { return }
            // tvOS deactivates the AVAudioSession on background; without re-arming it the resume drives
            // a synchronizer with no live session (state .playing but no audio, no frames advance).
            try? AVAudioSession.sharedInstance().setActive(true)
            let holdPaused = Self.liveRetuneHoldsPaused(wasPlaying: backgroundWasPlaying)
            viewModel.beginBackgroundReload()
            Task { @MainActor in
                await viewModel.retuneLiveStream()
                viewModel.finishBackgroundReload(holdPaused: holdPaused)
            }
            return
        }

        guard needsReload else {
            viewModel.progressReportsHeldForSuspension = false
            return
        }

        // Real background return: VT + AVIO are dead, reload from current position then hold paused on the resumed frame (auto-resume after a sleep gap is startling). load() returns once the panel handshake settles, NOT once audio flows, so the trailing pause can land while AVPlayer is still waitingToPlayAtSpecifiedRate re-buffering the AVIO reconnect. If the user presses Play during the slow reload that intent must win or it clobbers the resume ("play does nothing, press again"); beginBackgroundReload/finishBackgroundReload arbitrate.
        // Sodalite#184: the server is asked first, since another client may have moved this item on
        // while the session slept. See `SuspendedSessionReturn`.
        let suspendedAt = backgroundedAt ?? Date()
        let awaySeconds = Date().timeIntervalSince(suspendedAt)
        let position = viewModel.currentPosition
        viewModel.beginBackgroundReload()
        Task { @MainActor in
            let movedOn = await viewModel.serverMovedOnWhileSuspended(since: suspendedAt,
                                                                      position: position)
            // Back pressed while the server was being asked: that dismissal already ran, held.
            guard !viewModel.didStopPlayback else { return }
            let decision = SuspendedSessionReturn.decide(awaySeconds: awaySeconds, serverMovedOn: movedOn)
            LogTap.shared.note(String(
                format: "[Lifecycle] #184 return after %.0fs: server %@ -> %@",
                awaySeconds,
                movedOn.map { $0 ? "moved on" : "unchanged" } ?? "did not answer",
                decision.logLabel))
            switch decision {
            case .close(let reportsStop):
                if reportsStop {
                    viewModel.progressReportsHeldForSuspension = false
                } else {
                    viewModel.stopReportVetoed = true
                }
                dismissPlayer(byViewer: false)
            case .reload:
                viewModel.progressReportsHeldForSuspension = false
                // tvOS deactivates the AVAudioSession on background; without re-arming it the post-reload resume drives a synchronizer with no live session (state .playing but no audio, no frames advance).
                try? AVAudioSession.sharedInstance().setActive(true)
                try? await viewModel.player.reloadAtCurrentPosition()
                viewModel.finishBackgroundReload()
            }
        }
    }

    // MARK: - Press Handlers (state machine)

    /// Stats panel captures every press while mounted (not SwiftUI-focusable; our @objc gestures sit between SwiftUI and the remote) so nav is routed at the press-handler level: up/down scroll, select/menu dismiss, left/right inert.
    private var statsOverlayCapturesPresses: Bool {
        viewModel.showStatsOverlay
    }

    /// Indices into `PlayerViewModel.statsSectionAnchors` currently rendered. Not a mirror of the panel's
    /// gates any more but the same set the panel renders from (`statsSectionAvailability`): mirroring it by
    /// hand is what let the two drift, and a cursor pointing at an anchor nobody drew makes scrollTo a no-op
    /// and the cursor "stick" (the "up doesn't work" repro).
    private var availableStatsSectionIndices: [Int] {
        viewModel.statsSectionAvailability.sorted()
    }

    /// Step the stats cursor by `delta` through `availableStatsSectionIndices`, clamped. If current index dropped out (e.g. subtitles toggled while open), snap to the closest available index instead of sticking.
    private func advanceStatsCursor(by delta: Int) {
        let avail = availableStatsSectionIndices
        guard !avail.isEmpty else { return }
        let current = viewModel.statsSectionIndex
        let pos: Int
        if let exact = avail.firstIndex(of: current) {
            pos = exact
        } else {
            pos = avail.enumerated().min(by: { abs($0.element - current) < abs($1.element - current) })?.offset ?? 0
        }
        let newPos = max(0, min(avail.count - 1, pos + delta))
        viewModel.statsSectionIndex = avail[newPos]
    }

    @objc private func selectPressed() {
        endSwipeOnPress()
        if viewModel.isSubtitleDeletePromptVisible { viewModel.subtitleDeletePromptConfirm(); return }
        if viewModel.subtitleSearchVisible { viewModel.subtitleSearchConfirm(); return }
        // Error screen: its buttons are SwiftUI, and the overlay takes no interaction on tvOS, so the press
        // machine has to press them. Below the subtitle overlays on purpose, they render above the error.
        if viewModel.errorMessage != nil {
            if viewModel.commitErrorFocus() == .dismiss { dismissPlayer() }
            return
        }
        // Stats panel open: Select closes it (like Menu); the transport chip still toggles only when closed.
        if statsOverlayCapturesPresses {
            viewModel.showStatsOverlay = false
            return
        }
        // Segment skip over a transient scrub: the touchpad reports a tiny pan before its click, past the 40pt threshold, flipping isScrubbing/showControls; without this the tap-to-skip lands in commit-scrub. scrubMovedMeaningfully separates a deliberate drag (which must commit to its target) from the pre-click jitter, so only jitter skips here.
        if viewModel.activeSkipSegment != nil && !viewModel.isDropdownOpen
           && (!viewModel.showControls || viewModel.controlsFocus == .progressBar)
           && !viewModel.scrubMovedMeaningfully && !viewModel.isScanLatched {
            if viewModel.isScrubbing { viewModel.cancelScrub() }
            viewModel.skipActiveSegment()
            return
        }

        // Next-episode commandeers Select only when transport is hidden, else a surprise next would clobber an active interaction.
        if !viewModel.showControls && !viewModel.isDropdownOpen {
            if viewModel.showNextEpisodeOverlay {
                Task { await viewModel.playNextEpisode() }
                return
            }
        }
        // Sodalite#115: an edge click on the 1st-generation remote's surface means what a left/right
        // press means on the button remote. Deliberately narrow: every branch above keeps the click,
        // so an edge click can never take a button activation, a dropdown confirm or a segment skip.
        // It sits ABOVE the scrub commit so the second click of a burst reaches seekJump again and
        // accumulates to +20 instead of committing the first jump (the coalescing from #114). A swipe's
        // scrub is the exception: there the click confirms the swipe, see `appliesOver`.
        #if os(tvOS)
        if !viewModel.isDropdownOpen,
           !viewModel.showControls || viewModel.controlsFocus == .progressBar,
           SiriRemoteEdgeClick.appliesOver(isScrubbing: viewModel.isScrubbing, readout: viewModel.seekReadout,
                                           swipedSeconds: viewModel.swipedSeconds),
           let direction = remoteSurface.consumeEdgeDirection() {
            if viewModel.isScanLatched {
                viewModel.stepLatchedScan(direction: direction)
            } else {
                viewModel.seekJumpByConfiguredInterval(direction: direction)
            }
            return
        }
        #endif
        if viewModel.isDropdownOpen {
            viewModel.confirmDropdownSelection()
        } else if viewModel.showControls && viewModel.controlsFocus != .progressBar {
            viewModel.activateControl(viewModel.controlsFocus)
        } else if viewModel.isScrubbing {
            // Sodalite#186 round 3: landing a scan plays from there, the way the system player does.
            viewModel.commitScrub(thenPlay: viewModel.isScanLatched && !viewModel.isPlaying)
        } else {
            // Sodalite#58, unconditional since #114: a click on hidden controls pauses or resumes, the
            // way the system player behaves. togglePlayPause raises the transport itself, so the click
            // still gives feedback. Live differs, see `hiddenControlsSelect`.
            switch Self.hiddenControlsSelect(isLive: viewModel.isLiveSession, controlsVisible: viewModel.showControls) {
            case .showControls: viewModel.showControlsTemporarily()
            case .togglePlayback: viewModel.togglePlayPause()
            }
        }
    }

    /// What a click does once nothing above it has claimed the press.
    ///
    /// On VOD, Up and Down open the bar without touching playback, so the click can pause. On live
    /// they change the channel (Sodalite#173), which left a long press as the only way to the bar.
    /// So on live the first click opens it, and the second, with the bar up on the progress bar,
    /// pauses as before.
    enum HiddenControlsSelect: Equatable {
        case showControls
        case togglePlayback
    }

    nonisolated static func hiddenControlsSelect(isLive: Bool, controlsVisible: Bool) -> HiddenControlsSelect {
        isLive && !controlsVisible ? .showControls : .togglePlayback
    }

    /// Sodalite#104: what the Play/Pause button means while a scrub is pending.
    ///
    /// A touchpad pan previews and waits for a confirming press; Select has always been able to give
    /// it (`selectPressed`), and Play was not, so it toggled the transport instead. Measured from a
    /// field log: the press PAUSED the session with the target still pending, the picture froze on
    /// the frame it stood on, the behind-live delta then grew a second per second, and two further
    /// presses were needed before anything moved. Play over a swiped-to position means go there and
    /// play, so it commits, and it resumes only if the session was not already running.
    enum PlayPausePress: Equatable {
        case toggle
        case commitScrub(thenPlay: Bool)
    }

    nonisolated static func playPausePress(isScrubbing: Bool, isPlaying: Bool) -> PlayPausePress {
        isScrubbing ? .commitScrub(thenPlay: !isPlaying) : .toggle
    }

    @objc private func playPausePressed() {
        endSwipeOnPress()
        if viewModel.isSubtitleDeletePromptVisible { return }
        if viewModel.subtitleSearchVisible { return }
        switch Self.playPausePress(isScrubbing: viewModel.isScrubbing, isPlaying: viewModel.isPlaying) {
        case .commitScrub(let thenPlay):
            viewModel.commitScrub(thenPlay: thenPlay)
        case .toggle:
            viewModel.togglePlayPause()
        }
    }

    @objc private func menuPressed() {
        if viewModel.isSubtitleDeletePromptVisible { viewModel.subtitleDeletePromptDismiss(); return }
        if viewModel.subtitleSearchVisible {
            viewModel.dismissSubtitleSearch()
            viewModel.scheduleControlsHide()
            return
        }
        // Cancel next-episode countdown only hijacks Menu when transport is hidden; with controls open Menu behaves normally and the countdown keeps running.
        if viewModel.showNextEpisodeOverlay && !viewModel.showControls && !viewModel.isDropdownOpen {
            viewModel.cancelNextEpisode()
            return
        }
        // Stats panel intercepts Menu when it's the only thing open: close it, don't exit the player.
        if viewModel.showStatsOverlay {
            viewModel.showStatsOverlay = false
            return
        }
        if viewModel.isDropdownOpen {
            viewModel.trackDropdown = .none
            viewModel.scheduleControlsHide()
        } else if viewModel.isScrubbing {
            viewModel.noteScrubDiscarded("Menu")
            viewModel.cancelScrub()
        } else if viewModel.showControls {
            if viewModel.controlsFocus != .progressBar {
                viewModel.controlsFocus = .progressBar
            } else {
                viewModel.hideControls()
            }
        } else {
            dismissPlayer()
        }
    }

    @objc private func leftPressed() {
        if viewModel.isSubtitleDeletePromptVisible { viewModel.subtitleDeletePromptToggleFocus(); return }
        if viewModel.subtitleSearchVisible { viewModel.subtitleSearchMoveLeft(); return }
        // Behind an error screen the session is over; without this the press seeks a dead player.
        if viewModel.errorMessage != nil { viewModel.moveErrorFocus(by: -1); return }
        // Stats panel: horizontal nav is inert (no rows behind it to target).
        if statsOverlayCapturesPresses { return }
        if viewModel.isDropdownOpen { stepHighlightedSubtitleOffset(by: -1); return }
        if viewModel.isScanLatched { viewModel.stepLatchedScan(direction: -1); return }
        #if os(tvOS)
        if ringClickConfirmsJog() { viewModel.commitScrub(); return }
        #endif
        if viewModel.showControls && viewModel.controlsFocus != .progressBar {
            stepTransportFocus(direction: -1)
            viewModel.scheduleControlsHide()
        } else {
            viewModel.seekJumpByConfiguredInterval(direction: -1)
        }
    }

    @objc private func rightPressed() {
        if viewModel.isSubtitleDeletePromptVisible { viewModel.subtitleDeletePromptToggleFocus(); return }
        if viewModel.subtitleSearchVisible { viewModel.subtitleSearchMoveRight(); return }
        if viewModel.errorMessage != nil { viewModel.moveErrorFocus(by: 1); return }
        if statsOverlayCapturesPresses { return }
        if viewModel.isDropdownOpen { stepHighlightedSubtitleOffset(by: 1); return }
        if viewModel.isScanLatched { viewModel.stepLatchedScan(direction: 1); return }
        #if os(tvOS)
        if ringClickConfirmsJog() { viewModel.commitScrub(); return }
        #endif
        if viewModel.showControls && viewModel.controlsFocus != .progressBar {
            stepTransportFocus(direction: 1)
            viewModel.scheduleControlsHide()
        } else {
            viewModel.seekJumpByConfiguredInterval(direction: 1)
        }
    }

    /// Left/right are otherwise inert in a dropdown; on the subtitle menu's timing row they step it,
    /// and on the audio menu's shaping rows they step the setting one value (a hold too).
    private func stepHighlightedSubtitleOffset(by steps: Int) {
        if case .audio(let idx) = viewModel.trackDropdown {
            let rows = viewModel.audioMenuRows
            guard rows.indices.contains(idx) else { return }
            viewModel.stepAudioSetting(rows[idx], by: steps.signum())
            return
        }
        guard case .subtitle(let idx) = viewModel.trackDropdown,
              viewModel.subtitleMenuRows.indices.contains(idx),
              viewModel.subtitleMenuRows[idx] == .offset else { return }
        viewModel.stepSubtitleOffset(by: steps)
    }

    @objc private func leftHeld(_ gesture: UILongPressGestureRecognizer) {
        handleHold(gesture, direction: -1)
    }

    @objc private func rightHeld(_ gesture: UILongPressGestureRecognizer) {
        handleHold(gesture, direction: 1)
    }

    /// Sodalite#104 round 3: what a Select press held past the hold threshold means.
    ///
    /// The hold exists to delete a highlighted external subtitle (Feature #4), and the short tap waits
    /// for it to fail before it fires. So a click held a third of a second anywhere else used to do
    /// nothing at all: over a pending scrub no seek, no pause and no log line, which a device capture
    /// cannot tell from a press that never arrived. A hold with nothing to delete is a click.
    enum SelectHold: Equatable {
        case deleteSubtitle(streamIndex: Int)
        case click
    }

    static func selectHold(dropdown: PlayerViewModel.TrackDropdown,
                           rows: [SubtitleMenuRow],
                           externalStreamIndices: Set<Int>) -> SelectHold {
        guard case .subtitle(let idx) = dropdown, rows.indices.contains(idx),
              case .track(let streamIndex) = rows[idx],
              externalStreamIndices.contains(streamIndex) else { return .click }
        return .deleteSubtitle(streamIndex: streamIndex)
    }

    /// Set when a hold began with nothing to delete, so its release is taken as the click it was.
    private var selectHoldIsClick = false

    @objc private func selectHeld(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            let external = Set(viewModel.displaySubtitleStreams.filter { $0.isExternal == true }.map(\.index))
            switch Self.selectHold(dropdown: viewModel.trackDropdown, rows: viewModel.subtitleMenuRows,
                                   externalStreamIndices: external) {
            case .deleteSubtitle(let streamIndex):
                selectHoldIsClick = false
                viewModel.requestSubtitleDeletion(streamIndex: streamIndex)
            case .click:
                selectHoldIsClick = true
            }
        case .ended:
            guard selectHoldIsClick else { return }
            selectHoldIsClick = false
            LogTap.shared.note("[Remote] Select held past the hold threshold with nothing to delete: taken as a click")
            selectPressed()
        case .cancelled, .failed:
            selectHoldIsClick = false
        default:
            break
        }
    }

    /// A scan from a directional long press, which keeps running after the release (Sodalite#186); gated like the tap-skip path so a hold while navigating buttons or with stats/dropdown up is ignored.
    private func handleHold(_ gesture: UILongPressGestureRecognizer, direction: Int) {
        switch gesture.state {
        case .began:
            // A held press on the timing row jumps a whole second instead of spooling the video.
            if viewModel.isDropdownOpen { stepHighlightedSubtitleOffset(by: direction * 10); return }
            if statsOverlayCapturesPresses || viewModel.isDropdownOpen || viewModel.subtitleSearchVisible || viewModel.isSubtitleDeletePromptVisible { return }
            if viewModel.showControls && viewModel.controlsFocus != .progressBar { return }
            viewModel.beginContinuousSeek(direction: direction)
        case .ended, .cancelled, .failed:
            viewModel.latchContinuousSeek()
        default:
            break
        }
    }

    /// Step focus through transport buttons, built dynamically so a stream missing audio/subtitle tracks has no dead stops.
    private func stepTransportFocus(direction: Int) {
        // Live has its own control row (LiveTransportBar); the VOD list does not apply.
        let order = viewModel.isLiveSession ? viewModel.liveTransportFocusOrder : viewModel.transportFocusOrder
        if let next = PlayerViewModel.steppedTransportFocus(
            order: order, current: viewModel.controlsFocus, direction: direction) {
            viewModel.controlsFocus = next
        }
    }

    #if os(tvOS)
    private func routeLiveZap(_ key: LiveZapInput.Key) -> Bool {
        let action = LiveZapInput.action(
            for: key, isLive: viewModel.isLiveSession, showControls: viewModel.showControls,
            errorVisible: viewModel.errorMessage != nil,
            overlayCapturesInput: viewModel.isSubtitleDeletePromptVisible || viewModel.subtitleSearchVisible
                || statsOverlayCapturesPresses || viewModel.isDropdownOpen,
            remoteIdle: remoteIdleBeforePress)
        switch action {
        case .zap(let delta): viewModel.requestZap(by: delta); return true
        case .wake: viewModel.showZapWakeBanner(); return true
        case .ignore: return true
        case .passThrough: return false
        }
    }

    @objc private func pageUpPressed() { _ = routeLiveZap(.pageUp) }
    @objc private func pageDownPressed() { _ = routeLiveZap(.pageDown) }
    #endif

    @objc private func upPressed() {
        // A latched scan keeps the bar up and the focus on it until it lands or is thrown away.
        if viewModel.isScanLatched { return }
        #if os(tvOS)
        if routeLiveZap(.up) { return }
        #endif
        noteVerticalPress()
        upNavigate()
        #if os(tvOS)
        // The thumb is still down, and what it does next belongs to the new focus.
        jogTouchFocus = viewModel.showControls ? viewModel.controlsFocus : .progressBar
        #endif
    }

    private func upNavigate() {
        if viewModel.isSubtitleDeletePromptVisible { return }
        if viewModel.subtitleSearchVisible { viewModel.subtitleSearchMoveUp(); return }
        if viewModel.errorMessage != nil { return }
        // Stats panel: step the section cursor (advanceStatsCursor skips unrendered anchors, see availableStatsSectionIndices).
        if statsOverlayCapturesPresses {
            advanceStatsCursor(by: -1)
            return
        }
        if viewModel.isDropdownOpen {
            moveDropdownHighlight(by: -1)
        } else if viewModel.showControls {
            switch viewModel.controlsFocus {
            case .progressBar:
                // Live: Up lands on the leftmost rendered control, whichever that is for this channel.
                // Reading the same order the bar renders from is what keeps the two in step.
                if viewModel.isLiveSession {
                    if let first = viewModel.liveTransportFocusOrder.first {
                        viewModel.controlsFocus = first
                    }
                    viewModel.scheduleControlsHide()
                    break
                }
                // Read the rendered order rather than restate its gates: this used to be a hand-written
                // chain that had to be kept in step with two other copies, and drifting from them is
                // how Up lands on a button that is not on screen. With every control hidden
                // (Sodalite#194) there is nothing above the bar, so focus stays on it.
                if let landing = PlayerViewModel.upLanding(in: viewModel.transportFocusOrder) {
                    viewModel.controlsFocus = landing
                }
                viewModel.scheduleControlsHide()
            case .restartButton, .skipSegmentButton, .nextEpisodeButton, .chapterButton, .episodeButton, .audioButton, .subtitleButton, .qualityButton, .speedButton, .pictureButton, .upscaleButton, .pipButton, .multiviewButton, .infoButton, .returnToLiveButton:
                viewModel.scheduleControlsHide()
            }
        } else {
            viewModel.showControlsTemporarily()
        }
    }

    #if os(tvOS)
    /// Sodalite#167: a thumb resting on the clickpad lands on Up's reveal from hidden.
    private func surfaceRested() {
        guard SiriRemoteRestingTouch.revealsTransport(
            showControls: viewModel.showControls,
            overlayCapturesInput: viewModel.isSubtitleDeletePromptVisible || viewModel.subtitleSearchVisible
                || viewModel.errorMessage != nil || statsOverlayCapturesPresses || viewModel.isDropdownOpen,
            nextEpisodePromptVisible: viewModel.showNextEpisodeOverlay
        ) else { return }
        viewModel.showControlsTemporarily()
    }
    #endif

    @objc private func downPressed() {
        if viewModel.isScanLatched { return }
        #if os(tvOS)
        if routeLiveZap(.down) { return }
        #endif
        noteVerticalPress()
        if viewModel.showControls, !viewModel.isDropdownOpen, viewModel.controlsFocus == .progressBar,
           TransportSwipe.downPressWasTheSwipe(
               sinceSwipeToTimeline: lastSwipeToTimeline.map { Date().timeIntervalSince($0) }) {
            lastSwipeToTimeline = nil
            return
        }
        downNavigate()
        #if os(tvOS)
        jogTouchFocus = viewModel.showControls ? viewModel.controlsFocus : .progressBar
        #endif
    }

    /// Only a click that had controls to step through. One that brought them up is often followed by a
    /// swipe to the buttons straight away.
    private func noteVerticalPress() {
        if viewModel.showControls { lastVerticalPress = Date() }
    }

    private func downNavigate() {
        if viewModel.isSubtitleDeletePromptVisible { return }
        if viewModel.subtitleSearchVisible { viewModel.subtitleSearchMoveDown(); return }
        if viewModel.errorMessage != nil { return }
        if statsOverlayCapturesPresses {
            advanceStatsCursor(by: 1)
            return
        }
        if viewModel.isDropdownOpen {
            moveDropdownHighlight(by: 1)
        } else if viewModel.showControls {
            if viewModel.controlsFocus != .progressBar {
                viewModel.controlsFocus = .progressBar
                viewModel.scheduleControlsHide()
            } else {
                viewModel.hideControls()
            }
        } else {
            viewModel.showControlsTemporarily()
        }
    }

    // MARK: - Dropdown highlight navigation (tvOS arrow presses)

    private func moveDropdownHighlight(by offset: Int) {
        switch viewModel.trackDropdown {
        case .chapter(let idx):
            let count = viewModel.chapters.count
            guard count > 0 else { return }
            let newIdx = max(0, min(count - 1, idx + offset))
            viewModel.trackDropdown = .chapter(highlighted: newIdx)
        case .episode(let idx):
            let count = viewModel.seasonEpisodes.count
            guard count > 0 else { return }
            let newIdx = max(0, min(count - 1, idx + offset))
            viewModel.trackDropdown = .episode(highlighted: newIdx)
        case .audio(let idx):
            let count = viewModel.audioMenuRows.count
            guard count > 0 else { return }
            let newIdx = max(0, min(count - 1, idx + offset))
            viewModel.trackDropdown = .audio(highlighted: newIdx)
        case .subtitle(let idx):
            let count = viewModel.subtitleMenuRows.count
            guard count > 0 else { return }
            let newIdx = max(0, min(count - 1, idx + offset))
            viewModel.trackDropdown = .subtitle(highlighted: newIdx)
        case .secondarySubtitle(let idx):
            // Back + Off + candidate streams
            let count = viewModel.secondarySubtitleCandidates.count + 2
            guard count > 0 else { return }
            let newIdx = max(0, min(count - 1, idx + offset))
            viewModel.trackDropdown = .secondarySubtitle(highlighted: newIdx)
        case .speed(let idx):
            let count = viewModel.offeredSpeeds.count
            let newIdx = max(0, min(count - 1, idx + offset))
            viewModel.trackDropdown = .speed(highlighted: newIdx)
        case .quality(let idx):
            let count = viewModel.pickerQualities.count
            let newIdx = max(0, min(count - 1, idx + offset))
            viewModel.trackDropdown = .quality(highlighted: newIdx)
        case .picture(let idx):
            viewModel.trackDropdown = .picture(highlighted: viewModel.pictureHighlight(from: idx, moving: offset))
        case .none:
            break
        }
    }

    private func sendDismiss() {
        dismissSent = true
        onDismiss()
    }

    /// `byViewer` is false when the app closes the player on its own after a long suspension.
    private func dismissPlayer(byViewer: Bool = true) {
        #if os(iOS)
        // End the orientation session before the dismissal starts. The mask itself stays in force until
        // the modal is off screen, so this VC and the app root keep agreeing on an orientation for the
        // whole transition (a disagreement there stalls the rotation, leaving the video black + the modal up).
        PlayerOrientation.unlock(session: orientationSession)
        viewModel.stopVolumeObservation()
        #endif
        let stops = mode.stopsOnDismiss && !handingOff
        unbindForDismissal(path: "dismissPlayer", stops: stops)
        // A tile's full screen: Back returns to the grid with the tile still playing. A handed-off
        // controller was already given away, its dismiss belongs to the coordinator.
        guard stops else {
            detached = true
            if !handingOff { sendDismiss() }
            // The coordinator may be zooming back to the grid, or waiting for the zoom in to land first.
            if presentingViewController != nil, !isBeingDismissed, !isBeingPresented { dismiss(animated: false) }
            return
        }
        // stopPlayback fire-and-forgets the reportStop call (DrHurt #12); called inline so synchronous teardown finishes before onDismiss and the back press hits the dismiss animation immediately.
        if byViewer { viewModel.announceEndIfWatched() }
        viewModel.stopPlayback()
        PlayerHostDiagnostics.noteAftermath("stop")
        sendDismiss()
        #if os(tvOS)
        PiPSessionCoordinator.shared.playerDidDismiss(self)
        #endif
        // Fallback: if the host-driven dismiss above did not take (a stale captured launcher host after a
        // tvOS PiP restore, or a stale host reference on iOS), dismiss self via its real presenter.
        if presentingViewController != nil { dismiss(animated: false) }
    }

    // MARK: - Pan (Touchpad Scrubbing)

    private var lastDropdownStep: CGFloat = 0
    private var panAxis: PlayerPanAxis = .undetermined
    private var verticalStepFired = false
    private var horizontalStepFired = false
    private var scrubCommitted = false
    /// Set when a click lands while the thumb is still swiping. The pan keeps sending `.changed` until
    /// the thumb lifts, and its translation still holds the whole swipe, so after a commit the next
    /// update opened a fresh scrub that far again from the new position (#115). The rest of that pan
    /// is ignored until the lift.
    private var panSpentByPress = false
    /// For `TransportSwipe`: the last up or down click, and the last swipe that landed on the timeline.
    private var lastVerticalPress: Date?
    private var lastSwipeToTimeline: Date?

    /// A click ends the swipe it lands in: whatever it does to the timeline, the thumb's further travel
    /// is not more of the same swipe.
    private func endSwipeOnPress() {
        if panAxis == .horizontal && scrubCommitted { panSpentByPress = true }
    }

    /// Vertical travel (pt) to fire up/down, one fire per gesture (single-shot like arrow keys).
    private static let verticalFireThreshold: CGFloat = 150
    /// Horizontal travel (pt) to fire left/right for transport-button nav (not scrubbing).
    private static let horizontalFireThreshold: CGFloat = 150
    /// Min velocity (pt/s) for a step-firing pan to count as intentional; filters resting-finger drift that accumulates past the distance threshold and steals focus (real swipes are >1000 pt/s).
    private static let stepMinVelocity: CGFloat = 400
    /// Min velocity (pt/s) for a horizontal pan to commit to scrubbing; lower than stepMinVelocity so a slow deliberate drag still scrubs while resting-finger drift doesn't. Initial-commit gate only.
    private static let scrubCommitMinVelocity: CGFloat = 200
    /// Touchpad travel (pt) per dropdown item (cumulative-translation nav). Kept well above verticalFireThreshold (150) because indirect touches over-report translation, so a flick at 120pt jumped 3-4 rows.
    private static let dropdownStepSize: CGFloat = 300

    #if os(tvOS)
    /// The span a ring jog maps across, or nil while it may not act. It scrubs playing or paused, with
    /// nothing else owning the remote. From the buttons above the timeline it takes a longer circle
    /// (`buttonRowArmSweep`) and brings focus back down with it. A thumb resting on the ring while watching cannot move the playhead, because
    /// arming needs a rest or a sweep along the ring and nothing moves before a 10 degree turn.
    private func jogSpan() -> Double? {
        guard viewModel.preferences.touchpadScrubGesture == .ring,
              !viewModel.isSubtitleDeletePromptVisible, !viewModel.subtitleSearchVisible,
              viewModel.errorMessage == nil, !statsOverlayCapturesPresses, !viewModel.isDropdownOpen,
              !viewModel.showNextEpisodeOverlay,
              // Holding a ring direction to scan also rests the thumb on the ring.
              viewModel.continuousSeekTask == nil, !viewModel.isScanLatched
        else { return nil }
        let span = viewModel.scrubReferenceDuration
        return span > 0 ? span : nil
    }

    private func handleJog(_ event: SiriRemoteJog.Event) {
        switch event {
        case .began:
            jogMoved = false
        case .moved(let seconds):
            if !jogMoved {
                jogMoved = true
                panConsumedByJog = true
                jogTouchFocus = .progressBar
                // The circle drove the focus pan before the jog engaged.
                if viewModel.showControls, viewModel.controlsFocus != .progressBar {
                    viewModel.controlsFocus = .progressBar
                }
            }
            viewModel.jogScrub(seconds: seconds)
        case .ended:
            // A jog that never moved leaves the open scrub alone: it may be a press-skip's or a scan's,
            // and the lapse timer would throw it away (the swipe path guards the same).
            guard jogMoved, viewModel.continuousSeekTask == nil else { return }
            lastJogEnd = Date()
            // Same as a swipe that lifted: the scrub waits for the confirming click, or lapses.
            viewModel.scrubPanEnded()
        }
    }

    /// With the ring chosen, a left or right click while a jog scrub is open, or just after one, is
    /// the thumb pressing where it stopped circling. As a skip it moved the target by the interval and
    /// the viewer landed ten seconds off.
    private func ringClickConfirmsJog() -> Bool {
        guard viewModel.preferences.touchpadScrubGesture == .ring, viewModel.isScrubbing, jogMoved else { return false }
        if remoteJog.isEngaged { return true }
        guard let lastJogEnd else { return false }
        return Date().timeIntervalSince(lastJogEnd) < 0.5
    }
    #endif

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        #if os(tvOS)
        // Decided afresh for every touch, so a jog that ended without a pan (rest, then lift) or a
        // pan that ended before the jog cannot leave the flag on for the next swipe.
        if gesture.state == .began { panConsumedByJog = false }
        if remoteJog.isEngaged, jogMoved { panConsumedByJog = true }
        if panConsumedByJog {
            if gesture.state == .ended || gesture.state == .cancelled {
                panConsumedByJog = false
                panAxis = .undetermined
                verticalStepFired = false
                horizontalStepFired = false
                scrubCommitted = false
                lastDropdownStep = 0
            }
            return
        }
        #endif
        if gesture.state == .began { panSpentByPress = false }
        if panSpentByPress {
            // No scrubPanEnded at the lift either: the press owns the scrub now, and the idle lapse
            // that call arms would sit on top of a press-skip's pending commit.
            if gesture.state == .ended || gesture.state == .cancelled {
                panSpentByPress = false
                panAxis = .undetermined
                verticalStepFired = false
                horizontalStepFired = false
                scrubCommitted = false
            }
            return
        }
        // Error screen and subtitle delete prompt: one horizontal swipe = one step between their buttons, like
        // a click. Without this the error screen's swipe fell through to the scrub branch below and the
        // prompt swallowed it, so only clicks moved the highlight.
        if viewModel.errorMessage != nil || viewModel.isSubtitleDeletePromptVisible {
            switch gesture.state {
            case .began:
                panAxis = .undetermined
                horizontalStepFired = false
            case .changed:
                let t = gesture.translation(in: view)
                if panAxis == .undetermined {
                    panAxis = PlayerPanAxis.resolve(translation: t)
                }
                let v = gesture.velocity(in: view)
                guard panAxis == .horizontal, !horizontalStepFired,
                      abs(t.x) >= Self.horizontalFireThreshold,
                      abs(v.x) >= Self.stepMinVelocity
                else { break }
                horizontalStepFired = true
                if t.x < 0 { leftPressed() } else { rightPressed() }
            case .ended, .cancelled:
                panAxis = .undetermined
                horizontalStepFired = false
            default:
                break
            }
            return
        }
        // Subtitle search overlay: swipes route through the arrow-key @objc handlers via the cumulative dropdownStepSize model (one step per item, no overshoot).
        if viewModel.subtitleSearchVisible {
            switch gesture.state {
            case .began:
                panAxis = .undetermined
                lastDropdownStep = 0
            case .changed:
                let t = gesture.translation(in: view)
                if panAxis == .undetermined {
                    panAxis = PlayerPanAxis.resolve(translation: t)
                }
                guard panAxis != .undetermined else { break }
                let delta = panAxis == .horizontal ? t.x : t.y
                let currentStep = (delta / Self.dropdownStepSize).rounded(.towardZero)
                if currentStep != lastDropdownStep {
                    let steps = Int(currentStep - lastDropdownStep)
                    let forward = steps > 0
                    for _ in 0..<abs(steps) {
                        if panAxis == .horizontal {
                            forward ? rightPressed() : leftPressed()
                        } else {
                            forward ? downNavigate() : upNavigate()
                        }
                    }
                    lastDropdownStep = currentStep
                }
            case .ended, .cancelled:
                panAxis = .undetermined
                lastDropdownStep = 0
            default:
                break
            }
            return
        }
        // Stats overlay: vertical swipes step the section cursor, horizontal swipes are swallowed so they don't scrub behind the panel.
        if statsOverlayCapturesPresses {
            switch gesture.state {
            case .began:
                panAxis = .undetermined
                verticalStepFired = false
                scrubCommitted = false
            case .changed:
                let t = gesture.translation(in: view)
                if panAxis == .undetermined {
                    panAxis = PlayerPanAxis.resolve(translation: t)
                }
                if panAxis == .vertical, !verticalStepFired {
                    let v = gesture.velocity(in: view)
                    if abs(t.y) >= Self.verticalFireThreshold,
                       abs(v.y) >= Self.stepMinVelocity {
                        verticalStepFired = true
                        if t.y < 0 { upNavigate() } else { downNavigate() }
                    }
                }
                // Horizontal axis swallowed: overlay has no left/right nav.
            case .ended, .cancelled:
                panAxis = .undetermined
                verticalStepFired = false
                scrubCommitted = false
            default:
                break
            }
            return
        }

        if viewModel.isDropdownOpen {
            // Vertical swipe navigates dropdown; cumulative translation / dropdownStepSize = items, prevents over-scroll on fast swipes.
            switch gesture.state {
            case .began:
                lastDropdownStep = 0
            case .changed:
                let ty = gesture.translation(in: view).y
                let stepSize = Self.dropdownStepSize
                let currentStep = (ty / stepSize).rounded(.towardZero)
                if currentStep != lastDropdownStep {
                    let steps = Int(currentStep - lastDropdownStep)
                    moveDropdownHighlight(by: steps)
                    lastDropdownStep = currentStep
                }
            case .ended, .cancelled:
                lastDropdownStep = 0
            default:
                break
            }
            return
        }

        // Lock pan to a dominant axis. Vertical = arrow-key nav. Horizontal conditional: scrub when progress bar focused or controls hidden, else single-shot left/right between transport buttons.
        let horizontalScrubs =
            !viewModel.showControls
            || viewModel.controlsFocus == .progressBar
        // Sodalite#114: with touchpad scrubbing off the horizontal swipe is inert. Deliberately a
        // second gate rather than folding it into horizontalScrubs, which would drop the swipe into
        // the button-nav branch below and turn the gesture the user switched off into a skip.
        // Sodalite#281: with the ring chosen the swipe is inert in the same way, the two never share
        // one thumb.
        let panScrubs = horizontalScrubs && viewModel.preferences.touchpadScrubGesture == .swipe

        switch gesture.state {
        case .began:
            panAxis = .undetermined
            verticalStepFired = false
            horizontalStepFired = false
            scrubCommitted = false
        case .changed:
            let t = gesture.translation(in: view)

            if panAxis == .undetermined {
                panAxis = PlayerPanAxis.resolve(translation: t)
            }

            switch panAxis {
            case .horizontal:
                if horizontalScrubs {
                    guard panScrubs else { return }
                    if !scrubCommitted {
                        let v = gesture.velocity(in: view)
                        guard abs(v.x) >= Self.scrubCommitMinVelocity else { return }
                        scrubCommitted = true
                        // Zero out pre-commit drift so the first scrub frame starts at 0, not the sub-threshold offset.
                        gesture.setTranslation(.zero, in: view)
                        return
                    }
                    let width = max(view.bounds.width, 1)
                    viewModel.scrub(delta: t.x / width)
                } else {
                    let v = gesture.velocity(in: view)
                    guard !horizontalStepFired,
                          abs(t.x) >= Self.horizontalFireThreshold,
                          abs(v.x) >= Self.stepMinVelocity
                    else { return }
                    horizontalStepFired = true
                    if t.x < 0 { leftPressed() } else { rightPressed() }
                }
            case .vertical:
                let v = gesture.velocity(in: view)
                guard !verticalStepFired,
                      abs(t.y) >= Self.verticalFireThreshold,
                      abs(v.y) >= Self.stepMinVelocity
                else { return }
                verticalStepFired = true
                let onTimeline = !viewModel.showControls || viewModel.controlsFocus == .progressBar
                // A press-skip about to commit is no scrub the viewer is steering.
                guard TransportSwipe.stepsFocus(
                    onTimeline: onTimeline,
                    scrubOpen: viewModel.showControls && viewModel.isScrubbing && viewModel.skipCommitTask == nil,
                    sinceVerticalPress: lastVerticalPress.map { Date().timeIntervalSince($0) })
                else { return }
                if t.y < 0 {
                    upNavigate()
                } else {
                    downNavigate()
                    if !onTimeline { lastSwipeToTimeline = Date() }
                }
            case .undetermined:
                break
            }
        case .ended, .cancelled:
            // Only finalise when actually scrubbing; horizontal-into-nav never touched the timeline,
            // and neither did a swipe with scrubbing switched off. Without the second half a swipe
            // landing inside a press-skip's commit idle would park that skip on a discard timer.
            if panAxis == .horizontal && panScrubs {
                viewModel.scrubPanEnded()
            }
            panAxis = .undetermined
            verticalStepFired = false
            horizontalStepFired = false
            scrubCommitted = false
        default:
            break
        }
    }

}
#endif

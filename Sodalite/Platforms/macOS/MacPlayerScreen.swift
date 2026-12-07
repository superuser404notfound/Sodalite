import SwiftUI
import AppKit
import AetherEngine

/// The Mac's player: the engine's render surface with a pointer-and-keyboard transport over it.
///
/// Deliberately not a port of `PlayerOverlayView`. That overlay is display-only by construction
/// because `PlayerHostController` owns every press and moves a cursor through the controls for it,
/// which is what a remote needs and what a pointer makes pointless. Here the controls are ordinary
/// SwiftUI controls that handle their own clicks, and the keyboard reaches them through
/// `onKeyPress` rather than through a responder chain.
struct MacPlayerScreen: View {
    let viewModel: PlayerViewModel
    let theme: ResolvedAppearanceTheme
    let onDismiss: () -> Void

    /// The chrome hides itself while the pointer is still and comes back when it moves, so a window
    /// left alone is just the picture. Keyboard transport works either way.
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var keyMonitor: Any?
    @State private var hostWindow = HostWindowReference()
    @State private var menuOpen = false
    @State private var pictureInPicture = MacPictureInPicture()

    private var titleLines: PlayerTitleLines { PlayerTitleLines(item: viewModel.item, spoilerPolicy: viewModel.spoilerPolicy) }

    var body: some View {
        ZStack {
            Color.black
            AetherPlayerSurface(engine: viewModel.player)
                // Fill (Auto) greys out against the window it is shown in (Sodalite#118).
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { viewModel.pictureSurfaceSize = $0 }
            // The title bar is hidden, so the picture is the handle. A layer of its own, under the
            // chrome, so dragging never steals a press meant for the transport (Apple's Destination
            // Video sample layers it the same way).
            Color.clear
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents(true)

            MacSubtitleLayer(viewModel: viewModel, controlsVisible: controlsVisible)

            if viewModel.isLoading, viewModel.errorMessage == nil {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
            }

            if let message = viewModel.errorMessage {
                errorPanel(message: message)
            } else {
                chrome
                    .opacity(controlsVisible ? 1 : 0)
                    .animation(.easeInOut(duration: 0.2), value: controlsVisible)
                MacPlayerPrompts(viewModel: viewModel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 24)
                    .padding(.bottom, controlsVisible ? 110 : 32)
                    .animation(.easeInOut(duration: 0.2), value: controlsVisible)
            }

            if viewModel.showStatsOverlay, viewModel.errorMessage == nil {
                StatsOverlayView(
                    player: viewModel.player,
                    diagnostics: viewModel.player.diagnostics,
                    facts: viewModel.statsSourceFacts,
                    activeSubtitleIndex: viewModel.activeSubtitleIndex,
                    scrollSectionIndex: viewModel.statsSectionIndex,
                    availableSections: viewModel.statsSectionAvailability,
                    isLiveSession: viewModel.isLiveSession,
                    liveChannel: viewModel.liveChannel,
                    liveRoute: viewModel.liveRoute,
                    liveStreamID: viewModel.activeLiveTuner?.rawValue,
                    playMethod: viewModel.activePlayMethod,
                    isOnPlexRelay: viewModel.playsOverPlexRelay,
                    onClose: { viewModel.showStatsOverlay = false }
                )
            }

            if viewModel.subtitleSearchVisible {
                SubtitleSearchView(viewModel: viewModel, tint: theme.palette.control.color)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .background(HostWindowReader(reference: hostWindow))
        .frame(minWidth: 720, minHeight: 405)
        .frame(idealWidth: 1280, idealHeight: 720)
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.25), value: viewModel.showStatsOverlay)
        .animation(.easeInOut(duration: 0.25), value: viewModel.subtitleSearchVisible)
        // The other platforms' delete prompt is a remote cursor; a pointer gets the system dialog.
        .confirmationDialog(
            Text("player.subtitle.delete.title"),
            isPresented: Binding(
                get: { if case .confirm = viewModel.subtitleDeleteState { true } else { false } },
                set: { if !$0, case .confirm = viewModel.subtitleDeleteState { viewModel.subtitleDeletePromptDismiss() } }
            ),
            titleVisibility: .visible
        ) {
            Button(String(localized: "player.subtitle.delete.confirm", defaultValue: "Delete"), role: .destructive) {
                viewModel.subtitleDeletePromptConfirmDelete()
            }
            Button(String(localized: "common.cancel", defaultValue: "Cancel"), role: .cancel) {
                viewModel.subtitleDeletePromptDismiss()
            }
        }
        .alert(
            deleteErrorText,
            isPresented: Binding(
                get: { if case .error = viewModel.subtitleDeleteState { true } else { false } },
                set: { if !$0 { viewModel.subtitleDeletePromptDismiss() } }
            )
        ) {
            Button(String(localized: "common.ok", defaultValue: "OK")) { viewModel.subtitleDeletePromptDismiss() }
        }
        .tint(theme.palette.control.color)
        .onChange(of: viewModel.isLoading) { _, loading in
            if !loading { fitWindow(to: viewModel.videoSize) }
        }
        .onChange(of: viewModel.serverEndedNotice) { _, notice in
            guard let notice else { return }
            close()
            PlayerNotice.show(notice)
        }
        .onChange(of: controlsVisible) { _, visible in
            setWindowChromeVisible(visible)
        }
        .onContinuousHover { phase in
            if case .active = phase { revealControls() }
        }
        // An open menu holds the chrome: hiding it under the pointer would take the menu's anchor
        // with it. NSMenu reports its tracking for the menus SwiftUI builds too.
        // The app's menu bar is not one of the transport's menus and has no anchor in the chrome.
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { note in
            guard hostWindow.window?.isKeyWindow == true, note.object as? NSMenu !== NSApp.mainMenu else { return }
            menuOpen = true
            hideTask?.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            guard menuOpen else { return }
            menuOpen = false
            revealControls()
        }
        .task {
            MacPlayerWindowSession.shared.startIfNeeded(viewModel)
            pictureInPicture.attach(to: viewModel) { [hostWindow] in hostWindow.window }
            revealControls()
        }
        // A monitor on the window rather than `onKeyPress`: that needs a focused view, and a click
        // anywhere on the picture lands on the drag layer, which takes focus away from it, so the
        // keys died the first time anyone moved the window.
        .onAppear {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.window === hostWindow.window, handle(event) else { return event }
                return nil
            }
        }
        .onDisappear {
            pictureInPicture.detach()
            hideTask?.cancel()
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
    }

    // MARK: - Chrome

    private var chrome: some View {
        VStack(spacing: 0) {
            // Centred in the title bar's band, the way QuickTime titles a window it has hidden the
            // title bar of: the traffic lights keep the leading corner and close the window.
            VStack(spacing: 2) {
                Text(titleLines.header)
                    .font(.headline)
                if let subtitle = titleLines.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 96)
            .padding(.top, 8)
            // Sodalite#251. Full screen hides the menu bar, and its clock with it.
            .overlay(alignment: .topTrailing) {
                if viewModel.preferences.showPlayerClock {
                    PlayerClockText()
                        .font(.headline)
                        .padding(.trailing, 24)
                        .padding(.top, 8)
                }
            }
            .background(alignment: .top) {
                LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 120)
                    .allowsHitTesting(false)
            }

            Spacer(minLength: 0)

            transport
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
                .background(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 180)
                        .allowsHitTesting(false)
                }
        }
        .foregroundStyle(.white)
    }

    private var transport: some View {
        VStack(spacing: 8) {
            // Bound to the view model's own scrub state, so a drag reads the position it is dragging
            // to while the committed one keeps arriving from the engine behind it.
            // A pre-roll plays under the movie's item, so the timeline, the jumps and the menus would all
            // act on the movie; only play/pause and full screen stay (Sodalite#244).
            let preroll = viewModel.isPlayingPreroll
            if !preroll {
                MacScrubBar(viewModel: viewModel, onInteraction: revealControls)
            }

            HStack(spacing: 16) {
                Text(viewModel.isScrubbing ? viewModel.scrubTime : viewModel.currentTime)
                    .monospacedDigit()
                    .opacity(preroll ? 0 : 1)

                Spacer(minLength: 0)

                if !preroll {
                    transportButton("gobackward.10") { skip(direction: -1) }
                }
                transportButton(viewModel.isPlaying ? "pause.fill" : "play.fill", size: .title) {
                    viewModel.togglePlayPause()
                }
                if !preroll {
                    transportButton("goforward.10") { skip(direction: 1) }
                }

                Spacer(minLength: 0)

                if !preroll {
                    MacPlayerMenus(viewModel: viewModel)
                }
                transportButton("arrow.up.left.and.arrow.down.right", size: .body, action: toggleFullScreen)
                // Holds its room while there is no estimate, so play/pause does not slide sideways
                // when a pre-roll ends or the title reaches its last second.
                PlayerEndTimeText(viewModel: viewModel, reservesSpace: !viewModel.isLiveSession)
                    .foregroundStyle(.white.opacity(0.75))
                Text(viewModel.remainingTime)
                    .monospacedDigit()
                    .opacity(preroll ? 0 : 1)
            }
            .font(.callout)
        }
    }

    private func transportButton(
        _ systemImage: String,
        size: Font = .title3,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            action()
            revealControls()
        } label: {
            Image(systemName: systemImage)
                .font(size)
                .frame(width: 40, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func errorPanel(message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: viewModel.errorIcon ?? "exclamationmark.triangle")
                .font(.system(size: 44))
            if let title = viewModel.errorTitle {
                Text(title).font(.title2.weight(.semibold))
            }
            Text(message)
                .font(.body)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
            HStack(spacing: 12) {
                if viewModel.canRetryAfterOutage {
                    Button("player.error.retry") { viewModel.retryAfterOutage() }
                }
                Button("common.back", action: close)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 8)
        }
        .foregroundStyle(.white)
        .padding(40)
    }

    private var deleteErrorText: String {
        if case .error(let message) = viewModel.subtitleDeleteState { return message }
        return ""
    }

    // MARK: - Input

    /// True when the key was the player's. Anything with Command, Control or Option held goes on
    /// to the menus, so Cmd-W and Ctrl-Cmd-F keep working.
    private func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 49:
            viewModel.togglePlayPause()
        case 123:
            skip(direction: -1)
        case 124:
            skip(direction: 1)
        case 53:
            // A running next-episode countdown is the first thing Escape stops, as Back does on
            // the other platforms. Then full screen, the way QuickTime does: Escape in full screen
            // means "give me the window back", and only then "close the player".
            if viewModel.subtitleSearchVisible {
                viewModel.dismissSubtitleSearch()
            } else if viewModel.showStatsOverlay {
                viewModel.showStatsOverlay = false
            } else if viewModel.isCountdownActive {
                viewModel.cancelNextEpisode()
            } else if isFullScreen {
                toggleFullScreen()
            } else {
                close()
            }
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f": toggleFullScreen()
            case "k": viewModel.togglePlayPause()
            // VLC's keys for subtitle timing, a tenth of a second per press.
            case "g" where viewModel.supportsSubtitleOffset: viewModel.stepSubtitleOffset(by: -1)
            case "h" where viewModel.supportsSubtitleOffset: viewModel.stepSubtitleOffset(by: 1)
            default: return false
            }
        }
        revealControls()
        return true
    }

    /// A keyboard or a click asks for the jump and gets it now: unlike a remote there is no burst
    /// of presses to coalesce, so there is nothing to wait for.
    private func skip(direction: Int) {
        viewModel.seekJumpByConfiguredInterval(direction: direction)
        viewModel.commitScrub()
    }

    private func revealControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, !menuOpen else { return }
            controlsVisible = false
        }
    }

    private func close() {
        hideTask?.cancel()
        onDismiss()
    }

    // MARK: - Window

    private var window: NSWindow? { hostWindow.window }

    private var isFullScreen: Bool {
        window?.styleMask.contains(.fullScreen) ?? false
    }

    /// The traffic lights go with the rest of the chrome, and so does the pointer, so a still
    /// window is nothing but the picture. Moving the mouse brings back all three.
    private func setWindowChromeVisible(_ visible: Bool) {
        if let titlebar = window?.standardWindowButton(.closeButton)?.superview {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                titlebar.animator().alphaValue = visible ? 1 : 0
            }
        }
        if !visible { NSCursor.setHiddenUntilMouseMoves(true) }
    }

    /// Locks the window to the picture's shape, so resizing never adds bars, and reshapes it once
    /// now around its current width. The window opens at 16:9 before the source is known.
    private func fitWindow(to videoSize: CGSize) {
        guard let window, videoSize.width > 0, videoSize.height > 0,
              !window.styleMask.contains(.fullScreen) else { return }
        window.contentAspectRatio = videoSize
        var frame = window.frame
        let content = window.contentRect(forFrameRect: frame)
        let height = (content.width * videoSize.height / videoSize.width).rounded()
        frame.origin.y += content.height - height
        frame.size.height += height - content.height
        window.setFrame(frame, display: true, animate: true)
    }

    private func toggleFullScreen() {
        window?.toggleFullScreen(nil)
    }
}

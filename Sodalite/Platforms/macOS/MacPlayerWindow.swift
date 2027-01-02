import SwiftUI
import AppKit

/// The one session the player window shows, handed over by whichever launcher started it.
///
/// A window scene cannot be given a view model directly (`openWindow` takes only a Codable value),
/// so the launchers park the session here and the scene reads it back. There is one player window,
/// not one per title: a second Play replaces what the window is showing rather than stacking a
/// second engine decoding beside the first.
@MainActor
@Observable
final class MacPlayerWindowSession {
    static let shared = MacPlayerWindowSession()
    static let windowID = "player"
    /// The one value the player window is opened with. Opening a `WindowGroup` by value brings the
    /// window already showing that value forward instead of adding another, which is what keeps
    /// this group to a single window.
    static let windowValue = "player"

    struct Entry {
        let viewModel: PlayerViewModel
        let theme: ResolvedAppearanceTheme
        /// Tells the launcher its player is gone, whichever way it went: Escape, the close button,
        /// or a newer session taking the window over.
        let onClose: () -> Void
    }

    private(set) var current: Entry?
    private var started = false
    /// The one display sleep assertion, held while the current session is playing and has no error,
    /// and for `displaySleepGrace` after that.
    @ObservationIgnored private var displaySleepActivity: NSObjectProtocol?
    /// Bumped on every teardown, so an `isPlaying` change still in flight from the old session cannot
    /// take the assertion again.
    @ObservationIgnored private var displaySleepGeneration = 0
    @ObservationIgnored private var displaySleepRelease: Task<Void, Never>?
    /// Nobody has touched the Mac for a whole episode when the next one loads, so without the
    /// assertion the display could sleep in that gap.
    private static let displaySleepGrace: Duration = .seconds(30)

    func show(_ entry: Entry) {
        let replaced = current
        if let replaced { tearDown(replaced) }
        current = entry
        started = false
        trackDisplaySleep()
        PlayerModalPresence.claimPlayerActive()
        replaced?.onClose()
    }

    /// Called by the screen whenever it appears. Only the first call starts playback: the screen
    /// appears again after every full screen transition, and that is not a new session.
    func startIfNeeded(_ viewModel: PlayerViewModel) {
        guard current?.viewModel === viewModel, !started else { return }
        started = true
        viewModel.beginPlayback()
    }

    /// Clears the window's session only if it is still this one, so a launcher tearing down late
    /// cannot close a player that a newer launcher has since put up.
    func end(_ viewModel: PlayerViewModel) {
        guard let ended = current, ended.viewModel === viewModel else { return }
        ended.viewModel.announceEndIfWatched()
        tearDown(ended)
        current = nil
        ended.onClose()
    }

    /// Cmd-Q skips the window's close path, so without this the server kept the last 10 s old progress
    /// and listed the device as playing until its own timeout (PTD-205). `stopPlayback` hands the stop
    /// report to a detached task, and the process is about to exit, so the main run loop is kept turning
    /// for a short bounded moment to let that request leave. A very slow server can still outlast it.
    func endForTermination() {
        guard let ended = current else { return }
        end(ended.viewModel)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.5))
    }

    static func installTerminationHook() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { MacPlayerWindowSession.shared.endForTermination() }
        }
    }

    /// Playback ends with the session, never with a view: SwiftUI takes the window's content off
    /// screen and back while it moves the window into and out of its full screen space, and a
    /// player stopped from `onDisappear` closed itself every time it went full screen.
    private func tearDown(_ entry: Entry) {
        // Released here by hand: `stopPlayback` drops the state sink and leaves `isPlaying` as it was.
        displaySleepGeneration += 1
        displaySleepRelease?.cancel()
        setDisplayKeptAwake(false)
        entry.viewModel.stopPlayback()
        PlayerModalPresence.releasePlayerActive()
    }

    /// Keeps the display awake while the current session plays. No AVKit player view does it for us on
    /// the Mac. Tracked by the session, not the screen, because the screen goes away and comes back
    /// around full screen while playback continues, and its window hides during Picture in Picture.
    private func trackDisplaySleep() {
        guard let viewModel = current?.viewModel else { return }
        let generation = displaySleepGeneration
        // `onChange` stays registered on the view model after a teardown, so it must not capture it.
        // Both properties are read every time: an engine failure can leave `isPlaying` true under the
        // error panel, and a retry clears the error without flipping `isPlaying` first.
        let keepsAwake = withObservationTracking {
            let isPlaying = viewModel.isPlaying
            let hasError = viewModel.errorMessage != nil
            return isPlaying && !hasError
        } onChange: { [weak self] in
            // Fires before the new value is stored: read it, and re-arm, on the next turn.
            Task { @MainActor [weak self] in
                guard let self, self.displaySleepGeneration == generation else { return }
                self.trackDisplaySleep()
            }
        }
        displaySleepRelease?.cancel()
        if keepsAwake {
            setDisplayKeptAwake(true)
        } else if displaySleepActivity != nil {
            displaySleepRelease = Task { [weak self] in
                try? await Task.sleep(for: Self.displaySleepGrace)
                guard !Task.isCancelled else { return }
                self?.setDisplayKeptAwake(false)
            }
        }
    }

    private func setDisplayKeptAwake(_ keepAwake: Bool) {
        if keepAwake {
            guard displaySleepActivity == nil else { return }
            displaySleepActivity = ProcessInfo.processInfo.beginActivity(
                options: .idleDisplaySleepDisabled, reason: "Playing video"
            )
        } else if let activity = displaySleepActivity {
            ProcessInfo.processInfo.endActivity(activity)
            displaySleepActivity = nil
        }
    }
}

/// The player window's scene. Not restored on relaunch: the session it would restore is gone.
///
/// A `WindowGroup`, not a single-instance `Window`, because SwiftUI makes a `Window` a full screen
/// auxiliary, a window that can only join another one's full screen space: the green button,
/// Ctrl-Cmd-F and the player's own F all did nothing, and `windowFullScreenBehavior(.enabled)` only
/// changes which of the two kinds of auxiliary it is.
struct MacPlayerWindowScene: Scene {
    private static func placement(on display: DisplayProxy) -> WindowPlacement {
        let visible = display.visibleRect
        let width = min(1280, visible.width * 2 / 3)
        let size = CGSize(width: width, height: (width * 9 / 16).rounded())
        return WindowPlacement(
            CGPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2),
            size: size
        )
    }

    var body: some Scene {
        WindowGroup("player.window.title", id: MacPlayerWindowSession.windowID, for: String.self) { _ in
            MacPlayerWindowContent()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        // Opens centred at 16:9 and at most two thirds of the display, and zooms back to that;
        // `MacPlayerScreen` reshapes it to the source once that is known.
        .defaultWindowPlacement { _, context in Self.placement(on: context.defaultDisplay) }
        .windowIdealPlacement { _, context in Self.placement(on: context.defaultDisplay) }
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
    }
}

private struct MacPlayerWindowContent: View {
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var hostWindow = HostWindowReference()
    private let session = MacPlayerWindowSession.shared

    var body: some View {
        Group {
            if let entry = session.current {
                MacPlayerScreen(viewModel: entry.viewModel, theme: entry.theme) {
                    session.end(entry.viewModel)
                }
                // A replaced session is a new screen, so the old one's onDisappear stops its engine.
                .id(ObjectIdentifier(entry.viewModel))
                .navigationTitle(PlayerTitleLines(item: entry.viewModel.item, spoilerPolicy: entry.viewModel.spoilerPolicy).header)
            } else {
                Color.black
            }
        }
        .background(HostWindowReader(reference: hostWindow))
        .onChange(of: session.current == nil) { _, ended in
            if ended { dismissWindow(id: MacPlayerWindowSession.windowID) }
        }
        // The window's own close button: the session has to end with it, or the launcher would
        // still believe its player is up. The close itself, not `onDisappear`, which also fires on
        // the way into full screen.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            guard let closing = note.object as? NSWindow, closing === hostWindow.window,
                  let viewModel = session.current?.viewModel else { return }
            session.end(viewModel)
        }
    }
}

/// What both launchers do with the session they build: put it in the window, and take it back out
/// when their binding says the player is over.
struct MacPlayerWindowPresenter: ViewModifier {
    @Binding var session: PlayerViewModel?
    let theme: ResolvedAppearanceTheme
    let onClose: () -> Void

    @Environment(\.openWindow) private var openWindow
    /// The session this launcher put in the window, so dropping it ends that one and never a newer
    /// one another launcher has put up since.
    @State private var shown: PlayerViewModel?

    func body(content: Content) -> some View {
        content
            .onChange(of: session.map(ObjectIdentifier.init), initial: true) { _, _ in
                if let previous = shown, previous !== session {
                    MacPlayerWindowSession.shared.end(previous)
                }
                shown = session
                guard let viewModel = session else { return }
                MacPlayerWindowSession.shared.show(.init(viewModel: viewModel, theme: theme, onClose: onClose))
                openWindow(id: MacPlayerWindowSession.windowID, value: MacPlayerWindowSession.windowValue)
            }
    }
}

/// The launch logic both Mac launchers shared by copy (audit PTD-R202): build the session once when
/// `isPresented` turns on and the thing to play is there, drop it when the binding turns off, and close
/// the player on a deep-link dismissal. `launchKey` is the id of what is to be played; it re-runs the
/// check when the item or context arrives after `isPresented` flipped, which the UIKit launchers
/// already handle by re-evaluating on every update.
struct MacPlayerSessionPresenter: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var session: PlayerViewModel?
    let theme: ResolvedAppearanceTheme
    let launchKey: String?
    let makeViewModel: () -> PlayerViewModel?

    @Environment(\.appState) private var appState

    func body(content: Content) -> some View {
        content
            .modifier(MacPlayerWindowPresenter(session: $session, theme: theme) {
                isPresented = false
            })
            .onChange(of: isPresented, initial: true) { _, _ in sync() }
            .onChange(of: launchKey) { _, _ in sync() }
            // A deep link tears the player down before it resolves the item it is opening.
            .onChange(of: appState.requestPlayerDismissal) { _, _ in
                isPresented = false
            }
    }

    private func sync() {
        if isPresented, session == nil, let viewModel = makeViewModel() {
            session = viewModel
        } else if !isPresented {
            session = nil
        }
    }
}

/// The window a view is in, read off the view itself rather than `NSApp.keyWindow`, which is the
/// library window whenever that one was clicked last.
final class HostWindowReference {
    weak var window: NSWindow?
}

struct HostWindowReader: NSViewRepresentable {
    let reference: HostWindowReference

    func makeNSView(context: Context) -> NSView {
        WindowTrackingView(reference: reference)
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowTrackingView: NSView {
        let reference: HostWindowReference

        init(reference: HostWindowReference) {
            self.reference = reference
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { reference.window = window }
        }
    }
}

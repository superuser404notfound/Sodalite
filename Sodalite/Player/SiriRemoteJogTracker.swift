#if os(tvOS)
import Foundation
import GameController

/// Sodalite#281: feeds the 2nd-generation Siri Remote's absolute thumb position into `SiriRemoteJog`
/// while a player is up, and hands each jog event to the host.
///
/// Separate from `SiriRemoteSurfaceTracker`, which owns the same handler slot on 1st-generation
/// remotes only, so the two never attach to one controller. The pad is put into absolute mode for the
/// player's lifetime and handed back in the mode it came in, because `RemoteTouchSource` (card tilt)
/// reads it relative once the player is gone.
@MainActor
final class SiriRemoteJogTracker {

    /// Remotes with the clickpad ring. Later remotes have so far reported the same category. The 1st
    /// generation has no ring, and the Control Center remote reports no position at all.
    private static let trackedCategories: Set<String> = [
        GCProductCategorySiriRemote2ndGen,
    ]

    /// Whether a jog may act right now and over what span it maps (the item, or a live window).
    /// nil means not now: the model is reset, so a jog in progress ends and nothing reaches the host.
    var allowed: () -> Double? = { nil }
    /// Whether the thumb landed while a button above the timeline was focused.
    var landedOnButtonRow: () -> Bool = { false }
    var onEvent: (SiriRemoteJog.Event) -> Void = { _ in }
    /// The thumb landed on the pad. The host notes what was focused then, because the circle itself
    /// can move focus before the jog engages.
    var onTouchBegan: () -> Void = {}

    private(set) var jog = SiriRemoteJog()
    private var observers: [NSObjectProtocol] = []
    private var attached: [ObjectIdentifier: GCController] = [:]
    private var absoluteBeforeAttach: [ObjectIdentifier: Bool] = [:]
    private var movedSeconds = 0.0
    private var touching = false

    var isEngaged: Bool { jog.isEngaged }

    func start() {
        guard observers.isEmpty else { return }
        // Re-scan instead of reading `note.object`, which is not Sendable (same reason as the 1st-gen
        // tracker).
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshControllers() }
            })
        }
        refreshControllers()
    }

    func stop() {
        // A player leaving mid-jog (PiP, a cover on top) still ends the jog, so its scrub gets the
        // usual 5 s discard instead of staying open.
        if jog.reset() == .ended { finish() }
        touching = false
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        for (id, controller) in attached {
            controller.microGamepad?.dpad.valueChangedHandler = nil
            controller.microGamepad?.reportsAbsoluteDpadValues = absoluteBeforeAttach[id] ?? false
        }
        attached.removeAll()
        absoluteBeforeAttach.removeAll()
    }

    private func refreshControllers() {
        let connected = GCController.controllers()
        let live = Set(connected.map(ObjectIdentifier.init))
        for id in attached.keys where !live.contains(id) {
            // A remote that drops off mid-jog sends no lift, so the jog would stay engaged and the next
            // touch would turn against the old angle.
            if jog.reset() == .ended { finish() }
            touching = false
            absoluteBeforeAttach.removeValue(forKey: id)
            attached.removeValue(forKey: id)?.microGamepad?.dpad.valueChangedHandler = nil
        }
        for controller in connected { attach(controller) }
    }

    private func attach(_ controller: GCController) {
        let id = ObjectIdentifier(controller)
        guard attached[id] == nil,
              Self.trackedCategories.contains(controller.productCategory),
              let pad = controller.microGamepad else { return }
        absoluteBeforeAttach[id] = pad.reportsAbsoluteDpadValues
        pad.reportsAbsoluteDpadValues = true
        pad.dpad.valueChangedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated { self?.ingest(x: x, y: y) }
        }
        attached[id] = controller
        LogTap.shared.note("[Jog] tracking \(controller.productCategory)")
    }

    private func ingest(x: Float, y: Float) {
        let lifted = x == 0 && y == 0
        if !lifted, !touching { onTouchBegan() }
        touching = !lifted
        let span = allowed()
        // A reading while the jog may not act still ends one in progress, and never starts one.
        guard let span else {
            if jog.reset() == .ended { finish() }
            return
        }
        guard let event = jog.ingest(x: x, y: y, at: ProcessInfo.processInfo.systemUptime, durationSeconds: span,
                                     fromButtonRow: landedOnButtonRow()) else {
            return
        }
        switch event {
        case .began:
            movedSeconds = 0
            LogTap.shared.note(String(format: "[Jog] engaged at x=%.2f y=%.2f, span %.0f s", x, y, span))
            onEvent(event)
        case .moved(let seconds):
            movedSeconds += seconds
            onEvent(event)
        case .ended:
            finish()
        }
    }

    private func finish() {
        LogTap.shared.note(String(format: "[Jog] ended, moved %+.1f s", movedSeconds))
        onEvent(.ended)
    }
}
#endif

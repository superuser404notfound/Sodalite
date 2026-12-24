#if os(macOS)
import AppKit
import AVKit
import Combine
import AetherEngine

/// Picture in Picture for the Mac player, on the engine's one window across items and playback paths
/// (AE#1334). While it floats, the player window steps aside; it comes back when the floating one closes.
@MainActor
final class MacPictureInPicture {
    private var session: PictureInPictureSession?
    private var subscriptions = Set<AnyCancellable>()
    private weak var viewModel: PlayerViewModel?
    private var window: () -> NSWindow? = { nil }

    func attach(to viewModel: PlayerViewModel, window: @escaping () -> NSWindow?) {
        guard self.viewModel == nil, PictureInPictureSession.isSupported else { return }
        self.viewModel = viewModel
        self.window = window
        let engine = viewModel.player
        let session = PictureInPictureSession(engine: engine)
        self.session = session
        viewModel.onPiPStartRequested = { [weak session] in session?.start() }
        session.onRestoreUserInterface = { [weak self] completion in
            self?.window()?.makeKeyAndOrderFront(nil)
            completion(true)
        }
        // The last episode or a film ran out in the window; the player window comes back with the end of it.
        viewModel.onPiPContentEnded = { [weak session] in session?.stop() }
        session.events.sink { [weak self] in self?.handle($0) }.store(in: &subscriptions)
        session.closesWindowWhenGivingUp(viewModel).store(in: &subscriptions)
        session.$isPossible
            .sink { [weak viewModel] in viewModel?.isPiPPossible = $0 }
            .store(in: &subscriptions)
        engine.$currentAVPlayer
            .map { _ in () }
            .merge(with: engine.$softwarePiPSource.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak viewModel, weak engine] in
                viewModel?.isPiPAvailable = engine?.nativePlayerLayer != nil || engine?.softwarePiPSource != nil
            }
            .store(in: &subscriptions)
    }

    func detach() {
        if session?.isActive == true { session?.stop() }
        subscriptions.removeAll()
        session = nil
        viewModel?.isPiPAvailable = false
        viewModel?.isPiPPossible = false
        viewModel?.onPiPStartRequested = nil
        viewModel?.onPiPContentEnded = nil
        viewModel?.onErrorShown = nil
        viewModel = nil
    }

    private func handle(_ event: PictureInPictureSession.Event) {
        LogTap.shared.note("[PiP] mac \(event)")
        switch event {
        case .willStart:
            window()?.orderOut(nil)
        case .failedToStart:
            window()?.makeKeyAndOrderFront(nil)
        case .didStop:
            window()?.makeKeyAndOrderFront(nil)
            // A subtitle pick in a native window hid the on-frame overlay for the rendition.
            if viewModel?.nativeSubtitleRenderingActive == true { viewModel?.exitNativeSubtitleRendering() }
        case .didStart, .willStop, .replacementStarted, .replaced, .replacementFailed:
            break
        }
    }
}
#endif

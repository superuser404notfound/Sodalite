#if os(tvOS)
import AVKit
import UIKit
import AetherEngine

/// View whose backing layer IS an AVPlayerLayer, so bounds changes track autoresizing without manual layout.
final class PiPSourceView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// Host-built PiP for the tvOS player: AVKit exposes no API to trigger its own PiP from custom chrome,
/// so this owns an AVPictureInPictureController around a second full-size AVPlayerLayer that covers
/// AVKit's render layer with identical content (same AVPlayer, decode happens once).
@MainActor
final class PlayerPiPController: NSObject {
    let sourceView = PiPSourceView()

    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?

    var onPossibleChanged: ((Bool) -> Void)?
    var onWillStart: (() -> Void)?
    var onDidStart: (() -> Void)?
    var onFailedToStart: ((Error) -> Void)?
    /// AVKit's restore completion MUST be answered exactly once; forwarded to the session coordinator.
    var onRestoreRequested: ((@escaping (Bool) -> Void) -> Void)?
    var onDidStop: (() -> Void)?

    var isActive: Bool { controller?.isPictureInPictureActive ?? false }
    /// Sodalite#175 diagnostics: whether a PiP controller and its source layer still hold a player.
    var diagnosticFacts: String {
        "\(controller == nil ? "none" : (isActive ? "active" : "armed"))/layer=\(sourceView.playerLayer.player == nil ? "nil" : "set")"
    }
    var isPossible: Bool { controller?.isPictureInPicturePossible ?? false }

    /// (Re)binds the source layer to the engine's current AVPlayer; nil unbinds (SW path / teardown).
    /// Rebinding on the SAME controller keeps an active PiP window across engine reloads (audio switch,
    /// next episode); whether the window survives the player swap is a device-verify item.
    func bind(player: AVPlayer?) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        guard let player else {
            // An engine reload publishes a nil gap (stopInternal) before the fresh player arrives; tearing
            // anything down here would close an open PiP window mid next-episode/audio-switch. While the
            // window is up, keep the controller AND the layer's old (stopped) player until the fresh bind
            // swaps it; a source layer without a player is a system reason to close the window.
            if !isActive {
                sourceView.playerLayer.player = nil
                possibleObservation?.invalidate()
                possibleObservation = nil
                controller = nil
                onPossibleChanged?(false)
            }
            return
        }
        sourceView.playerLayer.player = player
        guard controller == nil else { return }
        guard let pip = AVPictureInPictureController(playerLayer: sourceView.playerLayer) else {
            LogTap.shared.note("[PiP] controller init failed (layer rejected)")
            return
        }
        pip.delegate = self
        controller = pip
        possibleObservation = pip.observe(\.isPictureInPicturePossible, options: [.new, .initial]) { [weak self] pip, _ in
            let possible = pip.isPictureInPicturePossible
            LogTap.shared.note("[PiP] possible=\(possible)")
            Task { @MainActor [weak self] in self?.onPossibleChanged?(possible) }
        }
    }

    func start() { controller?.startPictureInPicture() }
    func stop() { controller?.stopPictureInPicture() }

    func setVideoGravity(_ gravity: AVLayerVideoGravity) {
        guard sourceView.playerLayer.videoGravity != gravity else { return }
        sourceView.playerLayer.videoGravity = gravity
    }

    /// The Fill zoom, so the source layer over AVKit's video matches it (Sodalite#118).
    func setPictureTransform(_ transform: CGAffineTransform, animated: Bool) {
        guard sourceView.playerLayer.affineTransform() != transform else { return }
        PlayerHostController.setTransform(transform, on: sourceView.playerLayer, animated: animated)
    }
}

// @preconcurrency: AVKit delivers these on the main thread; the MainActor-isolated methods keep willStart
// synchronous so pipActive is set BEFORE the handoff dismiss runs and the restore completion crosses without a Sendable fight.
extension PlayerPiPController: @preconcurrency AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {
        LogTap.shared.note("[PiP] willStart")
        onWillStart?()
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        LogTap.shared.note("[PiP] didStart")
        onDidStart?()
    }

    func pictureInPictureController(
        _ c: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        LogTap.shared.note("[PiP] failedToStart: \(error.localizedDescription)")
        onFailedToStart?(error)
    }

    func pictureInPictureController(
        _ c: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        LogTap.shared.note("[PiP] restore requested")
        onRestoreRequested?(completionHandler)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        LogTap.shared.note("[PiP] didStop")
        onDidStop?()
    }
}
#endif

#if os(iOS)
import AVFoundation
import UIKit

/// Holds the engine's native layer in the view hierarchy, where a Picture in Picture window can open from.
final class PiPPictureView: UIView {
    private var shown: AVPlayerLayer?

    func show(_ next: AVPlayerLayer?) {
        guard next !== shown || layer.sublayers?.count ?? 0 > 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for old in layer.sublayers ?? [] where old !== next { old.removeFromSuperlayer() }
        if let next, next.superlayer !== layer {
            layer.addSublayer(next)
            next.frame = bounds
        }
        CATransaction.commit()
        shown = next
    }

    func setZoom(_ transform: CGAffineTransform, animated: Bool) {
        guard CATransform3DGetAffineTransform(layer.sublayerTransform) != transform else { return }
        PlayerHostController.setTransform(transform, on: layer, keyPath: "sublayerTransform", animated: animated)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shown?.frame = bounds
        CATransaction.commit()
    }
}
#endif

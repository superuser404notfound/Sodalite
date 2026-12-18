import Testing
import QuartzCore
@testable import Sodalite

/// Sodalite#271: on iOS the zoom moves from AVKit's render layer to its parent's sublayerTransform, which
/// pivots on the parent's anchor point instead of the layer's position.
@MainActor
struct PictureZoomContainerTests {
    private func layers(child: CGRect, parent: CGRect) -> (CALayer, CALayer) {
        let parentLayer = CALayer()
        parentLayer.bounds = CGRect(origin: .zero, size: parent.size)
        let childLayer = CALayer()
        childLayer.frame = child
        parentLayer.addSublayer(childLayer)
        return (childLayer, parentLayer)
    }

    @Test("a full-screen render layer gets the zoom unchanged")
    func fullScreenIsTheZoomItself() {
        let (child, parent) = layers(child: CGRect(x: 0, y: 0, width: 402, height: 874),
                                     parent: CGRect(x: 0, y: 0, width: 402, height: 874))
        let zoom = CGAffineTransform(scaleX: 1.3, y: 1.3).translatedBy(x: 0, y: 12)
        #expect(PlayerHostController.containerTransform(zoom, for: child, in: parent) == zoom)
    }

    @Test("an offset render layer still zooms around its own centre")
    func offsetLayerKeepsItsCentre() {
        let (child, parent) = layers(child: CGRect(x: 40, y: 100, width: 300, height: 500),
                                     parent: CGRect(x: 0, y: 0, width: 402, height: 874))
        let zoom = CGAffineTransform(scaleX: 1.5, y: 1.5)
        let result = PlayerHostController.containerTransform(zoom, for: child, in: parent)
        // In the parent's pivot-relative space the child's centre is a fixed point of the zoom.
        let pivot = CGPoint(x: 201, y: 437)
        let centre = CGPoint(x: child.position.x - pivot.x, y: child.position.y - pivot.y)
        let moved = centre.applying(result)
        #expect(abs(moved.x - centre.x) < 0.001)
        #expect(abs(moved.y - centre.y) < 0.001)
    }
}

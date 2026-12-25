import Testing
import QuartzCore
import AetherEngine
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

    /// Where AVKit puts a 2.39 film on an iPhone 17 in landscape (iOS 27.2 simulator), after the zoom.
    private func islandLayerOnScreen(_ choice: PictureChoice) -> CGRect {
        let screen = CGSize(width: 874, height: 402)
        let video = CGRect(x: 0, y: 0, width: 772, height: 323.275)
        let frame = CGRect(x: 51, y: 39.333, width: 772, height: 323.333)
        let (child, parent) = layers(child: frame, parent: CGRect(origin: .zero, size: screen))
        var zoom = CGAffineTransform.identity
        if let area = choice.area(presentationAspect: 3840.0 / 1608.0, detected: nil) {
            zoom = PictureFillGeometry.transform(presentationSize: video.size, area: area, bounds: screen,
                                                 scaling: choice.scaling)
        }
        let placed = PlayerHostController.screenTransform(
            zoom: zoom, videoRect: video, layerBounds: child.bounds, layerCentre: child.position,
            screen: screen, screenCentre: CGPoint(x: 437, y: 201))
        let onParent = PlayerHostController.containerTransform(placed, for: child, in: parent)
        return video.offsetBy(dx: frame.minX - 437, dy: frame.minY - 201).applying(onParent).offsetBy(dx: 437, dy: 201)
    }

    @Test("a 2.39 film reaches both screen edges past the Dynamic Island", arguments: [PictureChoice.original, .fit])
    func wideFilmUsesTheFullWidth(choice: PictureChoice) {
        let shown = islandLayerOnScreen(choice)
        #expect(abs(shown.minX) < 0.01)
        #expect(abs(shown.width - 874) < 0.01)
        #expect(abs(shown.midY - 201) < 0.01)
        #expect(shown.height < 402)
    }

    @Test("Fill at the film's own ratio covers the screen height")
    func fillAtTheFilmsRatioCovers() {
        let shown = islandLayerOnScreen(.fill(.r239))
        #expect(abs(shown.height - 402) < 0.5)
        #expect(shown.width > 874)
        #expect(abs(shown.midX - 437) < 0.01)
    }
}

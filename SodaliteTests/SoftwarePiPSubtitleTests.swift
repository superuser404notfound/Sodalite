import AetherEngine
import Testing
@testable import Sodalite

@Suite("Subtitle pick during Picture in Picture")
struct SoftwarePiPSubtitleTests {
    @Test("only a native session hands its subtitles to the window's rendition")
    func nativeOnly() {
        #expect(PlayerViewModel.subtitlePickNeedsNativeRendition(pictureInPictureActive: true, backend: .native))
        #expect(!PlayerViewModel.subtitlePickNeedsNativeRendition(pictureInPictureActive: true, backend: .software))
        #expect(!PlayerViewModel.subtitlePickNeedsNativeRendition(pictureInPictureActive: false, backend: .native))
    }
}

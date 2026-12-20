import AetherEngine
import Testing
@testable import Sodalite

struct BitstreamPassthroughModeTests {
    @Test("each setting hands the engine its codecs and the DTS-HD transport")
    func loadOptions() {
        let base = LoadOptions()
        let off = base.withBitstreamPassthrough(.off)
        #expect(off.audioBitstreamPassthroughCodecs.isEmpty)
        #expect(!off.audioBitstreamDTSHDHighBitRate)

        #expect(base.withBitstreamPassthrough(.compressed).audioBitstreamPassthroughCodecs == [.ac3, .eac3, .dts])

        let sonos = base.withBitstreamPassthrough(.trueHD)
        #expect(sonos.audioBitstreamPassthroughCodecs == [.ac3, .eac3, .dts, .trueHD], "DTS-HD goes as its core")
        #expect(!sonos.audioBitstreamDTSHDHighBitRate)

        let lossless = base.withBitstreamPassthrough(.lossless)
        #expect(lossless.audioBitstreamPassthroughCodecs == Set(BitstreamCodec.allCases))
        #expect(!lossless.audioBitstreamDTSHDHighBitRate)

        let wide = base.withBitstreamPassthrough(.losslessHighBitRate)
        #expect(wide.audioBitstreamPassthroughCodecs == Set(BitstreamCodec.allCases))
        #expect(wide.audioBitstreamDTSHDHighBitRate)
    }

    @Test("a stored value from 1.2 builds still reads")
    func storedValues() {
        #expect(BitstreamPassthroughMode(rawValue: "off") == .off)
        #expect(BitstreamPassthroughMode(rawValue: "compressed") == .compressed)
        #expect(BitstreamPassthroughMode(rawValue: "lossless") == .lossless)
    }
}

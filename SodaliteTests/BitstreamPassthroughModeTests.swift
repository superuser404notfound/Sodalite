import AetherEngine
import Testing
@testable import Sodalite

struct BitstreamPassthroughModeTests {
    @Test("each preset hands the engine its codecs")
    func presets() {
        let base = LoadOptions()
        let off = base.withBitstreamPassthrough(.off)
        #expect(off.audioBitstreamPassthroughCodecs.isEmpty)
        #expect(!off.audioBitstreamDTSHDHighBitRate)
        #expect(base.withBitstreamPassthrough(.compressed).audioBitstreamPassthroughCodecs == [.ac3, .eac3, .dts])
        let lossless = base.withBitstreamPassthrough(.lossless)
        #expect(lossless.audioBitstreamPassthroughCodecs == Set(BitstreamCodec.allCases))
        #expect(!lossless.audioBitstreamDTSHDHighBitRate)
    }

    @Test("a custom selection sends exactly its formats")
    func custom() {
        let base = LoadOptions()
        // A Samsung soundbar without DTS: Dolby and TrueHD, no DTS at all (AetherEngine#1302).
        let samsung = BitstreamCustomSelection(dolby: true, trueHD: true, dts: false, dtsHD: false)
        #expect(base.withBitstreamPassthrough(.custom, custom: samsung).audioBitstreamPassthroughCodecs
                == [.ac3, .eac3, .trueHD])
        // A Sonos: TrueHD whole, DTS-HD as its core (AetherEngine#1327).
        let sonos = BitstreamCustomSelection(dolby: true, trueHD: true, dts: true, dtsHD: false)
        #expect(base.withBitstreamPassthrough(.custom, custom: sonos).audioBitstreamPassthroughCodecs
                == [.ac3, .eac3, .dts, .trueHD])
        var wide = BitstreamCustomSelection(dolby: true, trueHD: true, dts: true, dtsHD: true, dtsHDHighBitRate: true)
        #expect(base.withBitstreamPassthrough(.custom, custom: wide).audioBitstreamDTSHDHighBitRate)
        wide.dtsHD = false
        #expect(!base.withBitstreamPassthrough(.custom, custom: wide).audioBitstreamDTSHDHighBitRate,
                "eight channels only count for DTS-HD sent whole")
    }

    @Test("DTS:X decodes only when a custom selection asks for it")
    func dtsXDecodes() {
        let base = LoadOptions()
        let selection = BitstreamCustomSelection(dolby: true, trueHD: false, dts: true, dtsHD: true, decodesDTSX: true)
        let custom = base.withBitstreamPassthrough(.custom, custom: selection)
        #expect(custom.audioBitstreamDecodesDTSX)
        #expect(!custom.withBitstreamPassthrough(.lossless, custom: selection).audioBitstreamDecodesDTSX)
        #expect(BitstreamCustomSelection(stored: selection.stored) == selection)
        #expect(!BitstreamCustomSelection(stored: "dolby,dts,dtsHD").decodesDTSX)
    }

    @Test("Sodalite never asks for the undocumented media clock property")
    func mediaClockStaysOff() {
        for mode in BitstreamPassthroughMode.allCases {
            #expect(!LoadOptions().withBitstreamPassthrough(mode).audioBitstreamMediaClock)
        }
    }

    @Test("a custom selection survives storage, and an unknown name reads as off")
    func customStorage() {
        let selection = BitstreamCustomSelection(dolby: true, trueHD: false, dts: true, dtsHD: true,
                                                 dtsHDHighBitRate: true)
        #expect(BitstreamCustomSelection(stored: selection.stored) == selection)
        #expect(BitstreamCustomSelection(stored: "dolby,mpegH") == BitstreamCustomSelection(dolby: true, trueHD: false,
                                                                                             dts: false, dtsHD: false))
        #expect(BitstreamCustomSelection(stored: "").codecs.isEmpty)
    }

    @Test("custom starts from the preset it replaces")
    func seeds() {
        #expect(BitstreamPassthroughMode.lossless.seed.codecs == Set(BitstreamCodec.allCases))
        #expect(BitstreamPassthroughMode.compressed.seed.codecs == [.ac3, .eac3, .dts])
    }

    @Test("a stored value from 1.2 builds still reads")
    func storedValues() {
        #expect(BitstreamPassthroughMode(rawValue: "off") == .off)
        #expect(BitstreamPassthroughMode(rawValue: "compressed") == .compressed)
        #expect(BitstreamPassthroughMode(rawValue: "lossless") == .lossless)
    }
}

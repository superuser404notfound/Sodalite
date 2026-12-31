import AetherEngine
import Foundation
import Testing
@testable import Sodalite

struct BitstreamFormatsTests {
    @Test("each switch hands the engine its codecs")
    func codecs() {
        let base = LoadOptions()
        #expect(base.withBitstreamPassthrough(nil).audioBitstreamPassthroughCodecs.isEmpty)
        #expect(base.withBitstreamPassthrough(BitstreamFormats()).audioBitstreamPassthroughCodecs == [.ac3, .eac3, .dts])
        #expect(BitstreamFormats(dtsHD: true).codecs == [.ac3, .eac3, .dts, .dtsHD])
        #expect(BitstreamFormats(dts: false).codecs == [.ac3, .eac3])
        #expect(BitstreamFormats(dts: false, dtsHD: true).codecs == [.ac3, .eac3], "DTS off hides DTS-HD")
        #expect(BitstreamFormats(dolby: false, dts: false).codecs.isEmpty)
    }

    @Test("DTS:X decodes only where DTS-HD would go whole")
    func dtsX() {
        let base = LoadOptions()
        #expect(!base.withBitstreamPassthrough(BitstreamFormats(dtsHD: true)).audioBitstreamDecodesDTSX)
        let decoding = base.withBitstreamPassthrough(BitstreamFormats(dtsHD: true, dtsX: false))
        #expect(decoding.audioBitstreamDecodesDTSX)
        #expect(!decoding.withBitstreamPassthrough(nil).audioBitstreamDecodesDTSX)
        #expect(!BitstreamFormats(dtsHD: false, dtsX: false).decodesDTSX)
    }

    @Test("dialnorm is ignored only on request, and only where Dolby goes out")
    func dialnorm() {
        let base = LoadOptions()
        #expect(!base.withBitstreamPassthrough(BitstreamFormats()).audioBitstreamIgnoresDialnorm)
        let ignoring = base.withBitstreamPassthrough(BitstreamFormats(ignoresDialnorm: true))
        #expect(ignoring.audioBitstreamIgnoresDialnorm)
        #expect(!ignoring.withBitstreamPassthrough(nil).audioBitstreamIgnoresDialnorm)
        #expect(!base.withBitstreamPassthrough(BitstreamFormats(dolby: false, ignoresDialnorm: true)).audioBitstreamIgnoresDialnorm)
    }

    @Test("Sodalite never asks for what needs the undocumented media clock")
    func staysPublic() {
        for formats in [nil, BitstreamFormats(), BitstreamFormats(dtsHD: true)] {
            let options = LoadOptions().withBitstreamPassthrough(formats)
            #expect(!options.audioBitstreamMediaClock)
            #expect(!options.audioBitstreamDTSHDHighBitRate)
            #expect(!options.audioBitstreamPassthroughCodecs.contains(.trueHD))
        }
    }

    @Test("the formats survive storage")
    func storage() {
        for formats in [BitstreamFormats(), BitstreamFormats(dtsHD: true, dtsX: false),
                        BitstreamFormats(ignoresDialnorm: true), BitstreamFormats(dolby: false, dts: false)] {
            #expect(BitstreamFormats(stored: formats.stored) == formats)
        }
    }

    @Test("a value from the 1.2 betas carries over", arguments: [
        ("off", nil, false, BitstreamFormats()),
        ("compressed", "dolby,trueHD", true, BitstreamFormats()),
        ("lossless", nil, true, BitstreamFormats(dtsHD: true)),
        ("custom", "dolby,trueHD", true, BitstreamFormats(dts: false)),
        ("custom", "dolby,trueHD,dts,dtsHD,dtsHDHighBitRate", true, BitstreamFormats(dtsHD: true)),
        ("off", "dolby", false, BitstreamFormats(dts: false)),
    ] as [(String, String?, Bool, BitstreamFormats)])
    func migration(mode: String, formats: String?, isOn: Bool, expected: BitstreamFormats) {
        let restored = BitstreamFormats.restore(mode: mode, formats: formats)
        #expect(restored.isOn == isOn)
        #expect(restored.formats == expected)
    }

    @Test("changing one format under an old preset keeps the rest of it")
    @MainActor func presetThenChange() throws {
        let suite = "bitstreamFormats.presetThenChange"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("lossless", forKey: "playback.bitstreamPassthrough")
        DevicePreferences(store: defaults).bitstreamFormats.dolby = false
        let reread = DevicePreferences(store: defaults)
        #expect(reread.bitstreamPassthrough)
        #expect(reread.bitstreamFormats == BitstreamFormats(dolby: false, dtsHD: true))
    }
}

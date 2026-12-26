import AetherEngine

/// tvOS: the formats that go to the receiver undecoded while Bitstream to Receiver is on. A device value, it
/// describes what hangs on this box's HDMI port. Each format has its own switch because sinks differ: some
/// Samsung soundbars play DTS as silence, others do that only with DTS-HD (AetherEngine#1302).
///
/// TrueHD is not here. It needs eight channels, and those need an audio property Apple does not document,
/// which an App Store app may not use. The engine decodes TrueHD instead.
struct BitstreamFormats: Equatable, Sendable {
    /// Dolby Digital and Dolby Digital Plus (Atmos included).
    var dolby = true
    /// Dolby tracks go out with a dialogue level of -31, so the receiver does not turn them down. Only counts
    /// with `dolby`. Off by default, a receiver may then play an Atmos track without Atmos.
    var ignoresDialnorm = false
    /// DTS, and the DTS core of a DTS-HD track that `dtsHD` does not send whole.
    var dts = true
    /// DTS-HD MA whole. Only counts with `dts`. Off by default, some sinks stay silent.
    var dtsHD = false
    /// DTS:X whole. Only counts with `dtsHD`. Its loudest frames only fit as their DTS core, and a receiver
    /// can drop out at every switch, so it can decode while other DTS still goes.
    var dtsX = true

    var codecs: Set<BitstreamCodec> {
        var set = Set<BitstreamCodec>()
        if dolby { set.formUnion([.ac3, .eac3]) }
        if dts {
            set.insert(.dts)
            if dtsHD { set.insert(.dtsHD) }
        }
        return set
    }

    /// With only the core going out there is nothing to switch between, so DTS:X can go like any other DTS.
    var decodesDTSX: Bool { dts && dtsHD && !dtsX }
}

/// Stored as one string of names. The 1.2 betas wrote a preset (`compressed`, `lossless`) or `custom` with
/// the same names plus two for TrueHD and eight channels, which read as nothing now.
extension BitstreamFormats {
    static let storedOff = "off"
    static let storedOn = "custom"

    var stored: String {
        var names: [String] = []
        if dolby { names.append("dolby") }
        if ignoresDialnorm { names.append("ignoresDialnorm") }
        if dts { names.append("dts") }
        if dtsHD { names.append("dtsHD") }
        if !dtsX { names.append("dtsXDecoded") }
        return names.joined(separator: ",")
    }

    init(stored: String) {
        let names = Set(stored.split(separator: ",").map(String.init))
        self.init(dolby: names.contains("dolby"), ignoresDialnorm: names.contains("ignoresDialnorm"),
                  dts: names.contains("dts"), dtsHD: names.contains("dtsHD"),
                  dtsX: !names.contains("dtsXDecoded"))
    }

    /// `mode` is the stored on or off value, `formats` the stored names.
    static func restore(mode: String?, formats: String?) -> (isOn: Bool, formats: BitstreamFormats) {
        switch mode {
        case "compressed": (true, BitstreamFormats())
        case "lossless": (true, BitstreamFormats(dtsHD: true))
        default: (mode == storedOn, formats.map(BitstreamFormats.init(stored:)) ?? BitstreamFormats())
        }
    }
}

extension LoadOptions {
    /// Nil decodes everything.
    func withBitstreamPassthrough(_ formats: BitstreamFormats?) -> LoadOptions {
        var options = self
        options.audioBitstreamPassthroughCodecs = formats?.codecs ?? []
        options.audioBitstreamDecodesDTSX = formats?.decodesDTSX ?? false
        options.audioBitstreamIgnoresDialnorm = formats.map { $0.dolby && $0.ignoresDialnorm } ?? false
        return options
    }
}

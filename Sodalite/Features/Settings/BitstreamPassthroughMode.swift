import AetherEngine

/// tvOS: which tracks go to the receiver undecoded (AetherEngine `audioBitstreamPassthroughCodecs`). A device
/// value, it describes what hangs on this box's HDMI port. Two presets cover most setups; `custom` takes
/// the formats one by one, for a sink that decodes some and not others (a Sonos without DTS-HD, a Samsung
/// soundbar without any DTS that plays DTS bursts as silence, AetherEngine#1302).
enum BitstreamPassthroughMode: String, CaseIterable, Sendable, Identifiable {
    /// The engine decodes everything, as before.
    case off
    /// Dolby Digital, Dolby Digital Plus (Atmos included) and the DTS core. Works through a TV on eARC.
    case compressed
    /// Every format, TrueHD and DTS-HD MA / DTS:X whole. Only a sink on the Apple TV's own HDMI output can
    /// take TrueHD: on every TV-in-between setup tested, its eight channels were mixed down.
    case lossless
    /// The formats in `BitstreamCustomSelection`.
    case custom

    var id: String { rawValue }
    var titleKey: String { "settings.playback.bitstream.\(rawValue)" }

    /// What a custom selection starts from the first time it is picked: the preset it replaces.
    var seed: BitstreamCustomSelection {
        switch self {
        case .off, .compressed, .custom: BitstreamCustomSelection(dolby: true, trueHD: false, dts: true, dtsHD: false)
        case .lossless: BitstreamCustomSelection(dolby: true, trueHD: true, dts: true, dtsHD: true)
        }
    }
}

/// The formats a custom bitstream setting sends. Stored as one string of names, so a name a later build
/// adds or drops reads as off instead of failing the whole value.
struct BitstreamCustomSelection: Equatable, Sendable {
    /// Dolby Digital and Dolby Digital Plus (Atmos included).
    var dolby: Bool
    /// TrueHD, Atmos included, over eight channels.
    var trueHD: Bool
    /// DTS, and the core of a DTS-HD track that `dtsHD` does not send whole.
    var dts: Bool
    /// DTS-HD MA / DTS:X whole.
    var dtsHD: Bool
    /// DTS-HD over eight channels at 192 kHz instead of stereo. Only counts with `dtsHD`.
    var dtsHDHighBitRate = false
    /// DTS:X decodes while other DTS still goes, for a receiver that drops out when DTS:X frames only fit as
    /// their core (AetherEngine#1302). Over eight channels it still goes whole.
    var decodesDTSX = false

    var codecs: Set<BitstreamCodec> {
        var set = Set<BitstreamCodec>()
        if dolby { set.formUnion([.ac3, .eac3]) }
        if trueHD { set.insert(.trueHD) }
        if dts { set.insert(.dts) }
        if dtsHD { set.insert(.dtsHD) }
        return set
    }

    private static let names: [(String, WritableKeyPath<BitstreamCustomSelection, Bool>)] = [
        ("dolby", \.dolby), ("trueHD", \.trueHD), ("dts", \.dts), ("dtsHD", \.dtsHD),
        ("dtsHDHighBitRate", \.dtsHDHighBitRate), ("decodesDTSX", \.decodesDTSX),
    ]

    var stored: String { Self.names.filter { self[keyPath: $0.1] }.map(\.0).joined(separator: ",") }

    init(dolby: Bool, trueHD: Bool, dts: Bool, dtsHD: Bool, dtsHDHighBitRate: Bool = false,
         decodesDTSX: Bool = false) {
        self.dolby = dolby
        self.trueHD = trueHD
        self.dts = dts
        self.dtsHD = dtsHD
        self.dtsHDHighBitRate = dtsHDHighBitRate
        self.decodesDTSX = decodesDTSX
    }

    init(stored: String) {
        self.init(dolby: false, trueHD: false, dts: false, dtsHD: false)
        let on = Set(stored.split(separator: ",").map(String.init))
        for (name, path) in Self.names where on.contains(name) { self[keyPath: path] = true }
    }
}

extension LoadOptions {
    func withBitstreamPassthrough(_ mode: BitstreamPassthroughMode,
                                  custom: BitstreamCustomSelection? = nil) -> LoadOptions {
        var options = self
        options.audioBitstreamDecodesDTSX = false
        switch mode {
        case .off:
            options.audioBitstreamPassthroughCodecs = []
            options.audioBitstreamDTSHDHighBitRate = false
        case .compressed:
            options.audioBitstreamPassthroughCodecs = BitstreamCodec.compressed
            options.audioBitstreamDTSHDHighBitRate = false
        case .lossless:
            options.audioBitstreamPassthroughCodecs = BitstreamCodec.compressed.union(BitstreamCodec.lossless)
            options.audioBitstreamDTSHDHighBitRate = false
        case .custom:
            let selection = custom ?? mode.seed
            options.audioBitstreamPassthroughCodecs = selection.codecs
            options.audioBitstreamDTSHDHighBitRate = selection.dtsHD && selection.dtsHDHighBitRate
            options.audioBitstreamDecodesDTSX = selection.decodesDTSX
        }
        return options
    }
}

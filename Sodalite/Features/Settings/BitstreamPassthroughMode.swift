import AetherEngine

/// tvOS: which tracks go to the receiver undecoded (AetherEngine `audioBitstreamPassthroughCodecs`). A device
/// value, it describes what hangs on this box's HDMI port.
enum BitstreamPassthroughMode: String, CaseIterable, Sendable, Identifiable {
    /// The engine decodes everything, as before.
    case off
    /// Dolby Digital, Dolby Digital Plus (Atmos included) and the DTS core. Works through a TV on eARC.
    case compressed
    /// Adds TrueHD whole, DTS-HD still as its core. A Sonos decodes TrueHD but showed "Unknown audio input
    /// format" for DTS-HD sent whole (AetherEngine#1327).
    case trueHD
    /// Adds TrueHD and DTS-HD MA / DTS:X whole. Only an AV receiver on the Apple TV's own HDMI output can
    /// take them: on every TV-in-between setup tested, the eight channels TrueHD needs were mixed down.
    case lossless
    /// Lossless, with DTS-HD over eight channels at 192 kHz, so DTS:X peaks go whole instead of as core.
    /// A Samsung HW-Q990F locked on it, two Denons played it as noise (AetherEngine#1302).
    case losslessHighBitRate

    var id: String { rawValue }
    var titleKey: String { "settings.playback.bitstream.\(rawValue)" }

    var codecs: Set<BitstreamCodec> {
        switch self {
        case .off: []
        case .compressed: BitstreamCodec.compressed
        case .trueHD: BitstreamCodec.compressed.union([.trueHD])
        case .lossless, .losslessHighBitRate: BitstreamCodec.compressed.union(BitstreamCodec.lossless)
        }
    }
}

extension LoadOptions {
    func withBitstreamPassthrough(_ mode: BitstreamPassthroughMode) -> LoadOptions {
        var options = self
        options.audioBitstreamPassthroughCodecs = mode.codecs
        options.audioBitstreamDTSHDHighBitRate = mode == .losslessHighBitRate
        return options
    }
}

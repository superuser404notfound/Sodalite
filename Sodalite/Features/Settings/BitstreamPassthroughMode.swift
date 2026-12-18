import AetherEngine

/// tvOS: which tracks go to the receiver undecoded (AetherEngine `audioBitstreamPassthrough`). A device
/// value, it describes what hangs on this box's HDMI port.
enum BitstreamPassthroughMode: String, CaseIterable, Sendable, Identifiable {
    /// The engine decodes everything, as before.
    case off
    /// Dolby Digital, Dolby Digital Plus (Atmos included) and the DTS core. Works through a TV on eARC.
    case compressed
    /// Adds TrueHD and DTS-HD MA / DTS:X whole. Only an AV receiver on the Apple TV's own HDMI output can
    /// take them: on every TV-in-between setup tested, the eight channels TrueHD needs were mixed down.
    case lossless

    var id: String { rawValue }
    var titleKey: String { "settings.playback.bitstream.\(rawValue)" }
}

extension LoadOptions {
    func withBitstreamPassthrough(_ mode: BitstreamPassthroughMode) -> LoadOptions {
        var options = self
        options.audioBitstreamPassthrough = mode != .off
        options.audioBitstreamPassthroughLossless = mode == .lossless
        return options
    }
}

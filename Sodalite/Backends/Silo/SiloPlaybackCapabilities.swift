import Foundation

/// The v3 start body (`PlaybackStartBody`), built from what the engine plays, the way
/// `DirectPlayProfile` builds Jellyfin's device profile from the same `PlaybackCapabilities`.
///
/// Silo checks every object of it against a closed schema, so nothing goes in that the contract
/// does not name (`SiloPlaybackTests.startBodyDeclaresOnlyContractKeys`).
nonisolated struct SiloStartBody: Encodable, Sendable {
    let protocolVersion = 3
    let installationId: String
    let fileId: String
    let profileId: String
    let playbackAttemptId: String
    let qualityPreference: String
    /// Our rungs are bitrate caps, which is what Silo's `auto` plus a cap means.
    let bandwidthCapKbps: Int?
    let subtitleFidelityPreference = "compatible"
    /// Pins the file: a quality, track or recovery replan never swaps in another version.
    let allowAlternateVersions = false
    /// Seconds. Always sent: an omitted one makes Silo resume at its own saved point, and a remux
    /// timeline is cut there.
    let startPosition: Double
    let audioTrackId: String?
    let subtitleTrackId: String?
    let clientFeatures: [String]
    let clientCapabilities: SiloCodecCapabilities
    let clientPlaybackContext: SiloPlaybackContext

    /// MainActor for `StreamingQuality`, a settings type.
    @MainActor
    init(installationID: String, fileID: String, profileID: String, attemptID: String,
         options: RouteOpenOptions, subtitleTrackID: String?, capabilities: PlaybackCapabilities) {
        installationId = installationID
        fileId = fileID
        profileId = profileID
        playbackAttemptId = attemptID
        if let cap = options.quality.maxStreamingBitrate {
            qualityPreference = "auto"
            bandwidthCapKbps = cap / 1000
        } else {
            qualityPreference = "original"
            bandwidthCapKbps = nil
        }
        startPosition = (options.startPosition ?? .zero).inSeconds
        audioTrackId = options.audioTrack.map { SiloPlaybackFeatures.audioTrackID(fileID: fileID, ordinal: $0) }
        subtitleTrackId = subtitleTrackID
        clientFeatures = SiloPlaybackFeatures.client
        clientCapabilities = SiloCodecCapabilities(capabilities)
        clientPlaybackContext = SiloPlaybackContext(capabilities)
    }
}

nonisolated enum SiloPlaybackFeatures {
    /// What this client does with a plan. `paused_timeout_v1` is what makes Silo name a long pause
    /// (`playback_session_paused_timeout`) instead of answering as if an administrator had ended it.
    static let client = ["sequenced_progress_v1", "marker_segments_v1", "trickplay_v1", "paused_timeout_v1",
                         "subrip_sidecar_v1"]

    /// Measured on the local Silo: an `hls` class listing `mp4, mpegts` got `adaptation_unavailable`,
    /// this list (the one Silo's own Apple client sends) got `server_remux_hls`. Silo documents no
    /// closed vocabulary, so it stays exactly as measured.
    static let hlsContainers = ["hls", "mpegts", "fmp4", "mp4"]

    /// The audio track a start names: its place among the file's audio tracks.
    static func audioTrackID(fileID: String, ordinal: Int) -> String {
        "file:\(fileID):audio:\(ordinal)"
    }
}

/// `ClientCodecCapabilitiesV3`. `declared` evidence: the server matches the flat lists and does not
/// ask for the per-decoder detail Apple cannot enumerate.
nonisolated struct SiloCodecCapabilities: Encodable, Sendable {
    let videoEvidence = "declared"
    let audioEvidence = "declared"
    let codecsVideo: [String]
    let codecsVideoHardware: [String]
    let codecsAudio: [String]
    let containers: [String]
    /// The engine plays HDR on any panel and maps it down itself (`DirectPlayProfile` makes the same
    /// claim to Jellyfin), so this describes the player, not the screen.
    let hdr = true
    let hdrDetails = SiloHDRCapabilities(dolbyVisionProfiles: [5, 7, 8])

    init(_ capabilities: PlaybackCapabilities) {
        codecsVideo = capabilities.videoCodecs
        // VideoToolbox decodes these on every Apple TV, iPhone, iPad and Mac the app runs on.
        codecsVideoHardware = capabilities.videoCodecs.filter { ["h264", "hevc"].contains($0) }
        codecsAudio = capabilities.audioCodecs
        containers = capabilities.videoContainers
    }
}

/// `HDRCapabilitiesV3`.
nonisolated struct SiloHDRCapabilities: Encodable, Sendable {
    let hdr10 = true
    let hdr10Plus = true
    let hlg = true
    let dolbyVisionProfiles: [Int]
}

/// `ClientPlaybackContextV3`. `deliveries` is keyed by class: the server folds its four deliveries
/// into `original_http`, `progressive` and `hls`.
nonisolated struct SiloPlaybackContext: Encodable, Sendable {
    let protocolVersion = 3
    let formFactor: String
    let appVersion: String
    let appBuild: String?
    let device: SiloDeviceContext
    let output = SiloOutputContext()
    let deliveries: [String: SiloDeliveryCapability]

    init(_ capabilities: PlaybackCapabilities) {
        formFactor = SiloDeviceContext.formFactor
        appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        appBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        device = SiloDeviceContext()
        // No `progressive` class: that remux is one forward-only response without byte ranges, and
        // the engine has no way to reopen it at a position after a seek or a pause.
        deliveries = [
            "original_http": .originalHTTP(capabilities),
            "hls": .hls,
        ]
    }
}

nonisolated struct SiloDeviceContext: Encodable, Sendable {
    let platform = SiloDeviceHeaders.platform
    let osVersion: String
    let manufacturer = "Apple"
    let model = ClientDevice.modelIdentifier

    init() {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        osVersion = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    static var formFactor: String {
        #if os(tvOS)
        "tv"
        #elseif os(macOS)
        "desktop"
        #else
        ClientDevice.name == "iPad" ? "tablet" : "phone"
        #endif
    }
}

/// `OutputContextV3`. Every field is optional, and the app knows nothing about the sink it could
/// back up, so it stays empty.
nonisolated struct SiloOutputContext: Encodable, Sendable {}

/// `DeliveryCapabilityV3`.
nonisolated struct SiloDeliveryCapability: Encodable, Sendable {
    let enabled = true
    let supportedOnDevice = true
    let containers: [String]
    let videoCodecs: [String]
    let audioDecodeCodecs: [String]
    let audioPassthroughCodecs: [String] = []
    let hdrDetails: SiloHDRCapabilities?
    let subtitles: SiloDeliverySubtitles
    let features: [String] = []
    let authHeaderRefresh = false
    let validatedClaims: [String]
    let transformations: [String] = []

    /// The file itself, which the engine demuxes and decodes. It picks the audio track itself, and
    /// it maps HDR to the panel itself.
    static func originalHTTP(_ capabilities: PlaybackCapabilities) -> SiloDeliveryCapability {
        SiloDeliveryCapability(
            containers: capabilities.videoContainers,
            videoCodecs: capabilities.videoCodecs,
            audioDecodeCodecs: capabilities.audioCodecs,
            hdrDetails: nil,
            subtitles: SiloDeliverySubtitles(embeddedText: true, embeddedBitmap: true),
            validatedClaims: ["client_managed_dynamic_range_v1", "client_selected_audio_track_v1"]
        )
    }

    /// A Silo HLS stream, which AVPlayer plays through the engine's remote HLS route. The same codecs
    /// the Jellyfin transcode profile asks for; AVPlayer does not decode AV1 or VP9 over HLS on every
    /// device, and does not play a Dolby Vision profile 7 enhancement layer.
    static let hls = SiloDeliveryCapability(
        containers: SiloPlaybackFeatures.hlsContainers,
        videoCodecs: ["hevc", "h264"],
        audioDecodeCodecs: ["aac", "ac3", "eac3"],
        hdrDetails: SiloHDRCapabilities(dolbyVisionProfiles: [5, 8]),
        subtitles: SiloDeliverySubtitles(embeddedText: false, embeddedBitmap: false),
        validatedClaims: []
    )
}

/// `DeliverySubtitleCapabilitiesV3`. The app draws every subtitle itself, from a sidecar file or out
/// of the played file, text with its ASS styling and bitmaps alike.
nonisolated struct SiloDeliverySubtitles: Encodable, Sendable {
    let embeddedText: Bool
    let sidecarText = true
    let assStyling = true
    let embeddedBitmap: Bool
    let sidecarBitmap = true
    let fontAttachments = true
}

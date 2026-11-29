import Foundation

/// What a track carries.
nonisolated enum TrackKind: String, Codable, Sendable, Hashable {
    case video, audio, subtitle, embeddedImage, unknown

    /// A kind this build does not know reads as `.unknown`.
    init(from decoder: Decoder) throws {
        self = TrackKind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// A video track's dynamic range, as far as the badges and the tech line tell them apart.
nonisolated enum DynamicRange: Codable, Sendable, Hashable {
    case sdr
    case hdr10
    case hdr10Plus
    case hlg
    case dolbyVision
    /// Dolby Vision over an HDR10+ base layer, with or without an enhancement layer (Sodalite#211).
    case dolbyVisionHDR10Plus
    /// A range nobody tells apart, carried as the server's own label so the tech line still prints it.
    case other(String)
}

/// One audio, video or subtitle track of a file.
nonisolated struct MediaTrack: Codable, Sendable, Hashable, Identifiable {
    /// The backend's number for the track, which is also how menus and stored picks address it.
    /// Tracks only the engine sees use `1_000_000 + engine id` (`EngineSubtitleInventory`).
    let index: Int
    let kind: TrackKind
    let codec: String?
    let language: String?
    let displayTitle: String?
    let title: String?
    let isDefault: Bool?
    let isForced: Bool?
    let isExternal: Bool?
    let height: Int?
    let width: Int?
    let channels: Int?
    let dynamicRange: DynamicRange?
    let averageFrameRate: Double?
    let realFrameRate: Double?
    let profile: String?
    let bitRate: Int?
    let dvProfile: Int?
    /// The server's verdict on the field order.
    var isInterlaced: Bool?
    /// The SDH flag. Handed to the engine so a sidecar's native rendition is marked SDH in AVKit's
    /// menu (PiP, AirPlay).
    var isHearingImpaired: Bool?

    var id: Int { index }

    init(
        index: Int,
        kind: TrackKind,
        codec: String? = nil,
        language: String? = nil,
        displayTitle: String? = nil,
        title: String? = nil,
        isDefault: Bool? = nil,
        isForced: Bool? = nil,
        isExternal: Bool? = nil,
        height: Int? = nil,
        width: Int? = nil,
        channels: Int? = nil,
        dynamicRange: DynamicRange? = nil,
        averageFrameRate: Double? = nil,
        realFrameRate: Double? = nil,
        profile: String? = nil,
        bitRate: Int? = nil,
        dvProfile: Int? = nil,
        isInterlaced: Bool? = nil,
        isHearingImpaired: Bool? = nil
    ) {
        self.index = index
        self.kind = kind
        self.codec = codec
        self.language = language
        self.displayTitle = displayTitle
        self.title = title
        self.isDefault = isDefault
        self.isForced = isForced
        self.isExternal = isExternal
        self.height = height
        self.width = width
        self.channels = channels
        self.dynamicRange = dynamicRange
        self.averageFrameRate = averageFrameRate
        self.realFrameRate = realFrameRate
        self.profile = profile
        self.bitRate = bitRate
        self.dvProfile = dvProfile
        self.isInterlaced = isInterlaced
        self.isHearingImpaired = isHearingImpaired
    }
}

extension MediaTrack {
    private enum CodingKeys: String, CodingKey {
        case index, kind, codec, language, displayTitle, title, isDefault, isForced, isExternal
        case height, width, channels, dynamicRange, averageFrameRate, realFrameRate, profile, bitRate
        case dvProfile, isInterlaced, isHearingImpaired
    }

    /// Only the index is required; a value this build cannot read reads as nil.
    nonisolated init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            index: try c.decode(Int.self, forKey: .index),
            kind: c.lenient(TrackKind.self, forKey: .kind) ?? .unknown,
            codec: c.lenient(String.self, forKey: .codec),
            language: c.lenient(String.self, forKey: .language),
            displayTitle: c.lenient(String.self, forKey: .displayTitle),
            title: c.lenient(String.self, forKey: .title),
            isDefault: c.lenient(Bool.self, forKey: .isDefault),
            isForced: c.lenient(Bool.self, forKey: .isForced),
            isExternal: c.lenient(Bool.self, forKey: .isExternal),
            height: c.lenient(Int.self, forKey: .height),
            width: c.lenient(Int.self, forKey: .width),
            channels: c.lenient(Int.self, forKey: .channels),
            dynamicRange: c.lenient(DynamicRange.self, forKey: .dynamicRange),
            averageFrameRate: c.lenient(Double.self, forKey: .averageFrameRate),
            realFrameRate: c.lenient(Double.self, forKey: .realFrameRate),
            profile: c.lenient(String.self, forKey: .profile),
            bitRate: c.lenient(Int.self, forKey: .bitRate),
            dvProfile: c.lenient(Int.self, forKey: .dvProfile),
            isInterlaced: c.lenient(Bool.self, forKey: .isInterlaced),
            isHearingImpaired: c.lenient(Bool.self, forKey: .isHearingImpaired)
        )
    }
}

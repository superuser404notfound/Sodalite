import Foundation

nonisolated enum ItemType: String, Codable, Sendable {
    case movie = "Movie"
    case series = "Series"
    case season = "Season"
    case episode = "Episode"
    case musicAlbum = "MusicAlbum"
    case audio = "Audio"
    case boxSet = "BoxSet"
    case collectionFolder = "CollectionFolder"
    case folder = "Folder"
    case playlist = "Playlist"
    case tvChannel = "TvChannel"
    /// A file in a home-video library (and an extra); Jellyfin gives it no richer type (Sodalite#180).
    case video = "Video"
    case unknown

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        self = ItemType(rawValue: rawValue) ?? .unknown
    }
}

/// Chapter marker (from MKV/MP4 container or a tagger). `imageTag` is set only when the server generated a chapter thumbnail.
nonisolated struct ChapterInfo: Codable, Sendable, Equatable, Hashable {
    let startPositionTicks: Int64
    let name: String?
    let imageTag: String?
    /// Emby only (Sodalite#51): it keeps its intro and credits markers in the chapter list, as
    /// `IntroStart`, `IntroEnd` and `CreditsStart` next to plain `Chapter` entries.
    var markerType: String? = nil
    /// Emby only: the index its chapter image route takes. Markers share the numbering, so once
    /// they are left out of the list the position no longer matches it.
    var chapterIndex: Int? = nil

    enum CodingKeys: String, CodingKey {
        case startPositionTicks = "StartPositionTicks"
        case name = "Name"
        case imageTag = "ImageTag"
        case markerType = "MarkerType"
        case chapterIndex = "ChapterIndex"
    }

    /// A marker, not a chapter a viewer would jump to.
    var isMarker: Bool {
        guard let markerType else { return false }
        return markerType != "Chapter"
    }

    /// Start in seconds (10⁷ ticks/sec).
    var startSeconds: Double {
        Double(startPositionTicks) / 10_000_000
    }
}

/// One trickplay rendition (Jellyfin 10.9+ Trickplay API). A tile image is a sprite of
/// `tileWidth` x `tileHeight` thumbnails, each `width` x `height`; `interval` is the ms between
/// thumbnails. Present only when the server admin enabled Trickplay generation and the task ran.
nonisolated struct TrickplayInfo: Codable, Sendable, Equatable, Hashable {
    let width: Int
    let height: Int
    let tileWidth: Int
    let tileHeight: Int
    let thumbnailCount: Int
    let interval: Int
    let bandwidth: Int?

    enum CodingKeys: String, CodingKey {
        case width = "Width"
        case height = "Height"
        case tileWidth = "TileWidth"
        case tileHeight = "TileHeight"
        case thumbnailCount = "ThumbnailCount"
        case interval = "Interval"
        case bandwidth = "Bandwidth"
    }
}

nonisolated struct MediaStream: Codable, Sendable, Equatable, Identifiable {
    let index: Int
    let type: MediaStreamType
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
    let videoRange: String?
    let videoRangeType: String?
    let averageFrameRate: Double?
    let realFrameRate: Double?
    let profile: String?
    let bitRate: Int?
    let dvProfile: Int?
    /// Jellyfin's ffprobe verdict on the field order. A `var` with a default so the memberwise
    /// init in tests and previews keeps compiling without it.
    var isInterlaced: Bool? = nil
    /// Jellyfin 10.9+: the SDH flag. Handed to the engine so a sidecar's native rendition is marked
    /// SDH in AVKit's menu (PiP, AirPlay).
    var isHearingImpaired: Bool? = nil

    var id: Int { index }

    enum CodingKeys: String, CodingKey {
        case index = "Index"
        case type = "Type"
        case codec = "Codec"
        case language = "Language"
        case displayTitle = "DisplayTitle"
        case title = "Title"
        case isDefault = "IsDefault"
        case isForced = "IsForced"
        case isExternal = "IsExternal"
        case height = "Height"
        case width = "Width"
        case channels = "Channels"
        case videoRange = "VideoRange"
        case videoRangeType = "VideoRangeType"
        case averageFrameRate = "AverageFrameRate"
        case realFrameRate = "RealFrameRate"
        case profile = "Profile"
        case bitRate = "BitRate"
        case dvProfile = "DvProfile"
        case isInterlaced = "IsInterlaced"
        case isHearingImpaired = "IsHearingImpaired"
    }
}

nonisolated extension MediaStream {
    private enum EmbyKeys: String, CodingKey {
        case extendedVideoType = "ExtendedVideoType"
        case extendedVideoSubType = "ExtendedVideoSubType"
    }

    /// Jellyfin's fields, and where Jellyfin's HDR fields are missing, Emby's (Sodalite#51): Emby
    /// sends `ExtendedVideoType` and `ExtendedVideoSubType` instead of `VideoRangeType` and
    /// `DvProfile`, so they are translated into the Jellyfin values everything else reads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let emby = try decoder.container(keyedBy: EmbyKeys.self)
        let rangeType = try c.decodeIfPresent(String.self, forKey: .videoRangeType)
        let dvProfile = try c.decodeIfPresent(Int.self, forKey: .dvProfile)
        let extendedType = try? emby.decodeIfPresent(String.self, forKey: .extendedVideoType)
        let extendedSubType = try? emby.decodeIfPresent(String.self, forKey: .extendedVideoSubType)
        self.init(
            index: try c.decode(Int.self, forKey: .index),
            type: try c.decode(MediaStreamType.self, forKey: .type),
            codec: try c.decodeIfPresent(String.self, forKey: .codec),
            language: try c.decodeIfPresent(String.self, forKey: .language),
            displayTitle: try c.decodeIfPresent(String.self, forKey: .displayTitle),
            title: try c.decodeIfPresent(String.self, forKey: .title),
            isDefault: try c.decodeIfPresent(Bool.self, forKey: .isDefault),
            isForced: try c.decodeIfPresent(Bool.self, forKey: .isForced),
            isExternal: try c.decodeIfPresent(Bool.self, forKey: .isExternal),
            height: try c.decodeIfPresent(Int.self, forKey: .height),
            width: try c.decodeIfPresent(Int.self, forKey: .width),
            channels: try c.decodeIfPresent(Int.self, forKey: .channels),
            videoRange: try c.decodeIfPresent(String.self, forKey: .videoRange),
            videoRangeType: rangeType ?? EmbyVideoRange.rangeType(extendedType: extendedType, subType: extendedSubType),
            averageFrameRate: try c.decodeIfPresent(Double.self, forKey: .averageFrameRate),
            realFrameRate: try c.decodeIfPresent(Double.self, forKey: .realFrameRate),
            profile: try c.decodeIfPresent(String.self, forKey: .profile),
            bitRate: try c.decodeIfPresent(Int.self, forKey: .bitRate),
            dvProfile: dvProfile ?? EmbyVideoRange.dolbyVisionProfile(subType: extendedSubType),
            isInterlaced: try c.decodeIfPresent(Bool.self, forKey: .isInterlaced),
            isHearingImpaired: try c.decodeIfPresent(Bool.self, forKey: .isHearingImpaired)
        )
    }
}

/// Emby's HDR description in Jellyfin's terms.
nonisolated enum EmbyVideoRange {
    static func rangeType(extendedType: String?, subType: String?) -> String? {
        switch extendedType {
        case "Hdr10": return "HDR10"
        case "Hdr10Plus": return "HDR10Plus"
        case "HyperLogGamma": return "HLG"
        case "DolbyVision":
            // `DoviProfileXY`: X the profile, Y the compatibility id (1 HDR10, 2 SDR, 4 HLG).
            guard let digits = doviDigits(subType) else { return "DOVI" }
            if digits.profile == 7 { return "DOVIWithEL" }
            switch digits.compatibility {
            case 1: return "DOVIWithHDR10"
            case 2: return "DOVIWithSDR"
            case 4: return "DOVIWithHLG"
            default: return "DOVI"
            }
        default: return nil
        }
    }

    static func dolbyVisionProfile(subType: String?) -> Int? {
        doviDigits(subType)?.profile
    }

    private static func doviDigits(_ subType: String?) -> (profile: Int, compatibility: Int)? {
        guard let subType, subType.hasPrefix("DoviProfile") else { return nil }
        let digits = subType.dropFirst("DoviProfile".count)
        guard digits.count == 2, let profile = Int(digits.prefix(1)), let compat = Int(digits.suffix(1)) else { return nil }
        return (profile, compat)
    }
}

nonisolated enum MediaStreamType: String, Codable, Sendable {
    case video = "Video"
    case audio = "Audio"
    case subtitle = "Subtitle"
    case embeddedImage = "EmbeddedImage"
    case unknown

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        self = MediaStreamType(rawValue: rawValue) ?? .unknown
    }
}

nonisolated struct MediaSource: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let name: String?
    let path: String?
    let container: String?
    let size: Int64?
    let bitrate: Int?
    let supportsDirectPlay: Bool?
    let supportsDirectStream: Bool?
    let supportsTranscoding: Bool?
    let mediaStreams: [MediaStream]?
    /// `MediaSourceType`: Default, Grouping or Placeholder.
    let type: String?
    /// Jellyfin's `VideoType`, see `DiscFolder`.
    let videoType: String?

    /// A stand-in for versions the server resolves later. AIOMetadata's emulated Jellyfin lists two
    /// of them on every item ("Streams load when played", "Load the stream list") and swaps the real
    /// ones in when the item is fetched asking for `MediaSources`.
    var isPlaceholder: Bool { type == "Placeholder" }

    var isDiscFolder: Bool { DiscFolder.matches(videoType: videoType) }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case path = "Path"
        case container = "Container"
        case size = "Size"
        case bitrate = "Bitrate"
        case supportsDirectPlay = "SupportsDirectPlay"
        case supportsDirectStream = "SupportsDirectStream"
        case supportsTranscoding = "SupportsTranscoding"
        case mediaStreams = "MediaStreams"
        case type = "Type"
        case videoType = "VideoType"
    }
}

/// A Blu-ray (BDMV) or DVD (VIDEO_TS) folder, which Jellyfin reports through `VideoType` (Sodalite#185).
///
/// The server has no single file to hand over for one. It refuses direct play, and it answers even a
/// `Static=true` stream request by starting ffmpeg, so every request that expects the original bytes
/// (scrub stills, the HDR10+ probe) costs the server an encode session instead.
nonisolated enum DiscFolder {
    static func matches(videoType: String?) -> Bool {
        videoType == "BluRay" || videoType == "Dvd"
    }
}

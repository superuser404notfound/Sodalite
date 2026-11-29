import Foundation

// MARK: - PlaybackInfo Response

struct PlaybackInfoResponse: Codable, Sendable {
    let mediaSources: [PlaybackMediaSource]
    let playSessionId: String?

    enum CodingKeys: String, CodingKey {
        case mediaSources = "MediaSources"
        case playSessionId = "PlaySessionId"
    }
}

/// One source of a PlaybackInfo answer as the server sends it. VOD readers take the `OfferedSource`
/// it maps into (`JellyfinPlaybackRoute`); Live TV still reads it directly, through `version` and
/// `tracks` (`JellyfinMediaMapping.swift`), never `mediaStreams`.
struct PlaybackMediaSource: Codable, Sendable, Identifiable {
    let id: String
    let name: String?
    let path: String?
    let container: String?
    let size: Int64?
    let bitrate: Int?
    let supportsDirectPlay: Bool?
    let supportsDirectStream: Bool?
    let supportsTranscoding: Bool?
    let transcodingUrl: String?
    let mediaStreams: [JellyfinMediaStreamDTO]?
    /// Set when PlaybackInfo opened a live tuner; echoed on stop + LiveStreams/Close to release it. Nil for VOD.
    let liveStreamId: String?
    /// Transcode reason(s) (e.g. `ContainerNotSupported`, `VideoCodecNotSupported`, `VideoBitrateNotSupported`); decisive signal for full video re-encode vs cheap remux, drives live copy-vs-encode tuning.
    let transcodeReasons: [String]?
    /// Jellyfin's `VideoType`, see `DiscFolder`.
    var videoType: String? = nil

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
        case transcodingUrl = "TranscodingUrl"
        case mediaStreams = "MediaStreams"
        case liveStreamId = "LiveStreamId"
        case transcodeReasons = "TranscodeReasons"
        case videoType = "VideoType"
    }
}

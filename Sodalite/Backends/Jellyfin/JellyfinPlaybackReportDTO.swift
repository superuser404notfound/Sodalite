import Foundation

// The bodies of `/Sessions/Playing`, `/Sessions/Playing/Progress` and `/Sessions/Playing/Stopped`.
// Built from a `PlaybackEvent`; the Emby fallback session id is filled in by `JellyfinPlaybackService`.

nonisolated struct JellyfinPlaybackStartDTO: Encodable, Sendable {
    let itemId: String
    let mediaSourceId: String
    var playSessionId: String?
    let positionTicks: Int64
    let canSeek: Bool
    let playMethod: PlayMethod
    let audioStreamIndex: Int?
    let subtitleStreamIndex: Int?

    enum CodingKeys: String, CodingKey {
        case itemId = "ItemId"
        case mediaSourceId = "MediaSourceId"
        case playSessionId = "PlaySessionId"
        case positionTicks = "PositionTicks"
        case canSeek = "CanSeek"
        case playMethod = "PlayMethod"
        case audioStreamIndex = "AudioStreamIndex"
        case subtitleStreamIndex = "SubtitleStreamIndex"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(itemId, forKey: .itemId)
        try c.encode(mediaSourceId, forKey: .mediaSourceId)
        try c.encodeIfPresent(playSessionId, forKey: .playSessionId)
        try c.encode(positionTicks, forKey: .positionTicks)
        try c.encode(canSeek, forKey: .canSeek)
        try c.encode(playMethod.jellyfinValue, forKey: .playMethod)
        try c.encodeIfPresent(audioStreamIndex, forKey: .audioStreamIndex)
        try c.encodeIfPresent(subtitleStreamIndex, forKey: .subtitleStreamIndex)
    }
}

nonisolated struct JellyfinPlaybackProgressDTO: Encodable, Sendable {
    let itemId: String
    let mediaSourceId: String
    var playSessionId: String?
    let positionTicks: Int64
    let isPaused: Bool
    let canSeek: Bool
    let playMethod: PlayMethod
    let audioStreamIndex: Int?
    let subtitleStreamIndex: Int?

    enum CodingKeys: String, CodingKey {
        case itemId = "ItemId"
        case mediaSourceId = "MediaSourceId"
        case playSessionId = "PlaySessionId"
        case positionTicks = "PositionTicks"
        case isPaused = "IsPaused"
        case canSeek = "CanSeek"
        case playMethod = "PlayMethod"
        case audioStreamIndex = "AudioStreamIndex"
        case subtitleStreamIndex = "SubtitleStreamIndex"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(itemId, forKey: .itemId)
        try c.encode(mediaSourceId, forKey: .mediaSourceId)
        try c.encodeIfPresent(playSessionId, forKey: .playSessionId)
        try c.encode(positionTicks, forKey: .positionTicks)
        try c.encode(isPaused, forKey: .isPaused)
        try c.encode(canSeek, forKey: .canSeek)
        try c.encode(playMethod.jellyfinValue, forKey: .playMethod)
        try c.encodeIfPresent(audioStreamIndex, forKey: .audioStreamIndex)
        try c.encodeIfPresent(subtitleStreamIndex, forKey: .subtitleStreamIndex)
    }
}

nonisolated struct JellyfinPlaybackStopDTO: Encodable, Sendable {
    let itemId: String
    let mediaSourceId: String
    var playSessionId: String?
    let positionTicks: Int64
    /// Non-nil only for live streams; tells the server which tuner to
    /// release on stop.
    let liveStreamId: String?

    enum CodingKeys: String, CodingKey {
        case itemId = "ItemId"
        case mediaSourceId = "MediaSourceId"
        case playSessionId = "PlaySessionId"
        case positionTicks = "PositionTicks"
        case liveStreamId = "LiveStreamId"
    }
}

extension JellyfinPlaybackStartDTO {
    nonisolated init(_ event: PlaybackEvent) {
        // Every caller names both today. The fallback stays for release, a new caller that forgets
        // them trips in tests instead of reporting a direct play of version "".
        if event.method == nil { assertionFailure("a start report needs a play method") }
        if event.versionID == nil { assertionFailure("a start report needs a version") }
        self.init(itemId: event.itemID, mediaSourceId: event.versionID ?? "", playSessionId: event.session?.rawValue,
                  positionTicks: event.position.jellyfinTicks, canSeek: true,
                  playMethod: event.method ?? .directPlay, audioStreamIndex: nil, subtitleStreamIndex: nil)
    }
}

extension JellyfinPlaybackProgressDTO {
    nonisolated init(_ event: PlaybackEvent) {
        if event.method == nil { assertionFailure("a progress report needs a play method") }
        if event.versionID == nil { assertionFailure("a progress report needs a version") }
        self.init(itemId: event.itemID, mediaSourceId: event.versionID ?? "", playSessionId: event.session?.rawValue,
                  positionTicks: event.position.jellyfinTicks, isPaused: event.isPaused, canSeek: true,
                  playMethod: event.method ?? .directPlay, audioStreamIndex: nil, subtitleStreamIndex: nil)
    }
}

extension JellyfinPlaybackStopDTO {
    nonisolated init(_ event: PlaybackEvent) {
        self.init(itemId: event.itemID, mediaSourceId: event.versionID ?? "", playSessionId: event.session?.rawValue,
                  positionTicks: event.position.jellyfinTicks, liveStreamId: event.liveTuner?.rawValue)
    }
}

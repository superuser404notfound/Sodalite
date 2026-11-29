import Foundation

/// A playback offer prefetched for ONE item, carrying the id it was fetched for.
///
/// The two never travel apart, because the stream URL is built from BOTH: `item.id` goes in the path
/// and the offer's source id into `MediaSourceId`. Crossed, that is
/// `/Videos/{other}/stream.mkv?MediaSourceId={this}`, which Jellyfin answers HTTP 400 (measured: the
/// matching pair returns 206) and the engine reports as "origins answered HTTP 400 for the source".
/// Sodalite#71 crossed them because the guard on the handover read a neighbouring field
/// (`currentEpisodeID`) rather than the offer's own identity.
struct PrefetchedPlaybackInfo: Sendable {
    let itemID: String
    /// The rung the offer was fetched at (Sodalite#87). An offer at another rung describes another
    /// stream. Its transcode route, or its direct-play verdict, belongs to that cap.
    let quality: StreamingQuality
    let offer: PlaybackOffer

    /// The offer if it describes `itemID` at `quality`, else nil. A caller that cannot say which
    /// item it is launching has no business using a prefetch.
    func matching(_ itemID: String, quality: StreamingQuality) -> PlaybackOffer? {
        self.itemID == itemID && self.quality == quality ? offer : nil
    }
}

// MARK: - Sessions

/// One entry of `GET /Sessions`, decoded down to the two fields a tuner sweep needs (#147).
///
/// Deliberately narrow: `NowPlayingItem` is a full item, and decoding it would drag this small
/// question into the date formats and optionality of the whole library model for nothing. The sweep
/// asks one thing, whether somebody else is on that channel, and these are the two fields that
/// answer it.
struct JellyfinSessionInfo: Decodable, Sendable {
    let deviceID: String?
    let nowPlayingItemID: String?

    private enum CodingKeys: String, CodingKey {
        case deviceId = "DeviceId"
        case nowPlayingItem = "NowPlayingItem"
    }

    private enum ItemKeys: String, CodingKey {
        case id = "Id"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try container.decodeIfPresent(String.self, forKey: .deviceId)
        let item = try? container.nestedContainer(keyedBy: ItemKeys.self, forKey: .nowPlayingItem)
        nowPlayingItemID = try? item?.decodeIfPresent(String.self, forKey: .id)
    }

    init(deviceID: String?, nowPlayingItemID: String?) {
        self.deviceID = deviceID
        self.nowPlayingItemID = nowPlayingItemID
    }
}

// MARK: - Session Reports

struct PlaybackStartReport: Encodable, Sendable {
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

struct PlaybackProgressReport: Encodable, Sendable {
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

struct PlaybackStopReport: Encodable, Sendable {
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

import Foundation

/// The recipe of a Plex source: the file's own route and its part id, plus what every timeline
/// report needs (the item and its length). None of it is a token.
nonisolated enum PlexRecipeKey: String {
    case itemID, partKey, partID, durationMs
}

extension PlaybackRouteRecipe {
    /// `playable` false keeps the part on the recipe but offers no method, so a warm builds nothing
    /// and the open says why (Plan 1 has no transcoder).
    nonisolated static func plex(itemID: String, partKey: String, partID: String?, durationMs: Int?,
                                 playable: Bool) -> PlaybackRouteRecipe {
        var payload = [PlexRecipeKey.itemID.rawValue: itemID, PlexRecipeKey.partKey.rawValue: partKey]
        payload[PlexRecipeKey.partID.rawValue] = partID
        payload[PlexRecipeKey.durationMs.rawValue] = durationMs.map(String.init)
        return PlaybackRouteRecipe(method: playable ? .directPlay : nil, payload: payload)
    }

    nonisolated subscript(plex key: PlexRecipeKey) -> String? { payload[key.rawValue] }
}

/// Media, parts, markers and the timeline in Plex's shapes, turned into the Domain's.
nonisolated enum PlexMediaMapping {
    /// One source per `Media`, played from its first part. A multi-part file plays part by part in
    /// Plex's own apps, which Plan 1 does not do.
    static func sources(_ detail: PlexMetadataDTO, capabilities: PlaybackCapabilities) -> [OfferedSource] {
        detail.media.compactMap { media in
            guard let version = PlexMapping.version(media), let part = media.parts.first,
                  let key = PlexMapping.nonEmpty(part.key) else { return nil }
            let duration = part.duration ?? media.duration ?? detail.duration
            let recipe = PlaybackRouteRecipe.plex(
                itemID: detail.ratingKey, partKey: key, partID: part.id.map(String.init), durationMs: duration,
                playable: isDirectPlayable(media, part: part, capabilities: capabilities))
            return OfferedSource(version: version, recipe: recipe)
        }
    }

    /// The engine opens the container and decodes the video and the audio it starts with. Plex names
    /// codecs as ffmpeg does, with a few of its own spellings. A codec the server did not name says
    /// nothing against the file.
    static func isDirectPlayable(_ media: PlexMediaDTO, part: PlexPartDTO, capabilities: PlaybackCapabilities) -> Bool {
        if let container = PlexMapping.nonEmpty(part.container) ?? PlexMapping.nonEmpty(media.container),
           !known(container, in: capabilities.videoContainers) { return false }
        let video = part.streams.first { $0.streamType == 1 }?.codec ?? media.videoCodec
        if let video = PlexMapping.nonEmpty(video), !known(video, in: capabilities.videoCodecs) { return false }
        let audios = part.streams.filter { $0.streamType == 2 }
        let audio = (audios.first { $0.selected == true } ?? audios.first { $0.isDefault == true } ?? audios.first)?.codec
            ?? media.audioCodec
        if let audio = PlexMapping.nonEmpty(audio), !known(audio, in: capabilities.audioCodecs) { return false }
        return true
    }

    private static let aliases: [String: String] = [
        "h265": "hevc", "mpeg2": "mpeg2video", "dts": "dca", "m4v": "mp4", "mpeg": "mpegts",
    ]

    private static func known(_ name: String, in list: [String]) -> Bool {
        let lower = name.lowercased()
        return list.contains(lower) || aliases[lower].map(list.contains) == true
    }

    /// Plex's `Marker[]`: intro, credits and commercial breaks, offsets in milliseconds. The first
    /// credits marker is the one the next-episode countdown wants.
    static func segments(_ markers: [PlexChapterDTO]) -> SkipSegments {
        var segments = SkipSegments()
        let sorted = markers.sorted { ($0.startTimeOffset ?? 0) < ($1.startTimeOffset ?? 0) }
        for marker in sorted {
            guard let start = marker.startTimeOffset, let end = marker.endTimeOffset, start < end else { continue }
            let range = Duration.milliseconds(start) ..< Duration.milliseconds(end)
            switch marker.type?.lowercased() {
            case "intro": if segments.intro == nil { segments.intro = range }
            case "credits": if segments.credits == nil { segments.credits = range }
            case "commercial": segments.commercials.append(range)
            default: break
            }
        }
        return segments
    }
}

/// What a `:/timeline` answer may carry: an administrator stopped the stream, or it was paused too
/// long. Either way the session is over and no further heartbeat goes out.
nonisolated struct PlexTimelineAnswerDTO: Decodable, Sendable {
    let terminationCode: Int?
    let terminationText: String?

    enum CodingKeys: String, CodingKey { case terminationCode, terminationText }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        terminationCode = c.lenientInt(forKey: .terminationCode)
        terminationText = c.lenientString(forKey: .terminationText)
    }
}

/// The playback routes of a Plex Media Server.
nonisolated enum PlexPlaybackEncoding {
    enum State: String { case playing, paused, stopped }

    /// `GET :/timeline`, every 10 s and on each change of state. All times are milliseconds;
    /// `playbackTime` is how long this session has actually played.
    static func timelineRequest(itemID: String, state: State, time: Int, duration: Int?, playbackTime: Int,
                                sessionID: String) -> PlexRequest {
        var query = [
            URLQueryItem(name: "ratingKey", value: itemID),
            URLQueryItem(name: "key", value: "/library/metadata/\(itemID)"),
            URLQueryItem(name: "state", value: state.rawValue),
            URLQueryItem(name: "time", value: String(max(time, 0))),
        ]
        if let duration { query.append(URLQueryItem(name: "duration", value: String(duration))) }
        query.append(URLQueryItem(name: "playbackTime", value: String(max(playbackTime, 0))))
        return PlexRequest("/:/timeline", query: query, headers: ["X-Plex-Session-Identifier": sessionID])
    }
}

import Foundation

/// The recipe of a Plex source: the file's own route and its part id, plus what every timeline
/// report needs (the item and its length). None of it is a token.
nonisolated enum PlexRecipeKey: String {
    case itemID, partKey, partID, durationMs
    /// Where the source sits in the detail (`Media[]`, then its `Part[]`), which is how the
    /// transcoder names it.
    case mediaIndex, partIndex
    /// The part's embedded streams as `<container index>:<stream id>,…`, for the server writes that
    /// address a stream by its Plex id (`PUT /library/parts/{id}?audioStreamID=`).
    case streamIDs
}

extension PlaybackRouteRecipe {
    /// `playable` false makes it a transcode: the warm builds nothing, and only the load's open asks
    /// the transcoder.
    nonisolated static func plex(itemID: String, partKey: String, partID: String?, durationMs: Int?,
                                 mediaIndex: Int = 0, partIndex: Int = 0,
                                 streamIDs: [Int: Int] = [:], playable: Bool) -> PlaybackRouteRecipe {
        var payload = [PlexRecipeKey.itemID.rawValue: itemID, PlexRecipeKey.partKey.rawValue: partKey,
                       PlexRecipeKey.mediaIndex.rawValue: String(mediaIndex),
                       PlexRecipeKey.partIndex.rawValue: String(partIndex)]
        payload[PlexRecipeKey.partID.rawValue] = partID
        payload[PlexRecipeKey.durationMs.rawValue] = durationMs.map(String.init)
        if !streamIDs.isEmpty {
            payload[PlexRecipeKey.streamIDs.rawValue] = streamIDs.sorted { $0.key < $1.key }
                .map { "\($0.key):\($0.value)" }.joined(separator: ",")
        }
        return PlaybackRouteRecipe(method: playable ? .directPlay : .transcode, payload: payload)
    }

    nonisolated subscript(plex key: PlexRecipeKey) -> String? { payload[key.rawValue] }

    /// `streamIDs` read back: container index to Plex stream id.
    nonisolated var plexStreamIDs: [Int: Int] {
        var map: [Int: Int] = [:]
        for pair in (payload[PlexRecipeKey.streamIDs.rawValue] ?? "").split(separator: ",") {
            let parts = pair.split(separator: ":")
            if parts.count == 2, let index = Int(parts[0]), let id = Int(parts[1]) { map[index] = id }
        }
        return map
    }
}

/// Media, parts, markers and the timeline in Plex's shapes, turned into the Domain's.
nonisolated enum PlexMediaMapping {
    /// One source per `Media`, played from its first part. A multi-part file plays part by part in
    /// Plex's own apps, which this backend does not do yet. A file the engine cannot open as it is
    /// goes through the transcoder.
    ///
    /// `requestedAudio` (a container index) is the audio a transcode of the source will carry when the
    /// source has it; else the part's selected audio, which the transcoder takes when the open names
    /// none. The player's audio menu under a transcode reads it as the track playing.
    ///
    /// `capabilities.maxStreamingBitrate` below the direct-play ceiling is a quality rung, which
    /// always goes through the transcoder (`PlexPlaybackService.openRoute`), so every source is a
    /// transcode there: the warm then fetches nothing, and the player names the start audio.
    static func sources(_ detail: PlexMetadataDTO, capabilities: PlaybackCapabilities,
                        requestedAudio: Int? = nil) -> [OfferedSource] {
        let atRung = capabilities.maxStreamingBitrate < PlaybackCapabilities.directPlayCeilingBitrate
        return detail.media.enumerated().compactMap { mediaIndex, media in
            guard let version = PlexMapping.version(media), let part = media.parts.first,
                  let key = PlexMapping.nonEmpty(part.key) else { return nil }
            // The item's length: the timeline reports a position on the item, not on one part.
            let duration = detail.duration ?? media.duration ?? part.duration
            var streamIDs: [Int: Int] = [:]
            for stream in part.streams where stream.key == nil {
                if let index = stream.index, let id = stream.id { streamIDs[index] = id }
            }
            let recipe = PlaybackRouteRecipe.plex(
                itemID: detail.ratingKey, partKey: key, partID: part.id.map(String.init), durationMs: duration,
                mediaIndex: mediaIndex, partIndex: 0, streamIDs: streamIDs, playable: !atRung && isDirectPlayable(media, part: part, capabilities: capabilities))
            let audio = part.streams.filter { $0.streamType == 2 && $0.key == nil }
            let carried = requestedAudio.flatMap { index in audio.contains { $0.index == index } ? index : nil }
                ?? audio.first { $0.selected == true }?.index
            return OfferedSource(version: version, recipe: recipe, requestedAudioTrack: carried)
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

    /// What one preview spans: 2 s (the server's own frame interval, measured), widened so a title
    /// has at most about 600 previews (a 2 h film gets 12 s). The route answers the nearest frame
    /// for any offset, so a coarser step costs density and nothing else.
    static func previewStep(durationMs: Int) -> Duration {
        .milliseconds(max(2000, durationMs / 600))
    }

    /// Whole milliseconds, the unit of a preview's offset.
    static func milliseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }

    /// The scrub previews of one version, only when the server says it holds them (`indexes="sd"`).
    /// Plex serves one JPEG per offset, so the rendition describes 1x1 tiles, one per preview, and the
    /// player's tile math needs no special case: tile `n` is the preview at `n * interval`.
    /// Previews are 320 px wide (measured).
    static func trickplay(for media: PlexMediaDTO) -> [String: [TrickplayRendition]]? {
        guard let id = PlexMapping.nonEmpty(media.id),
              let part = media.parts.first(where: { $0.indexes?.lowercased() == "sd" }),
              let duration = part.duration ?? media.duration, duration > 0 else { return nil }
        let interval = previewStep(durationMs: duration)
        let step = milliseconds(interval)
        return [id: [TrickplayRendition(width: previewWidth, height: previewHeight(media), tileWidth: 1, tileHeight: 1,
                                        thumbnailCount: (duration + step - 1) / step, interval: interval, bandwidth: nil)]]
    }

    static let previewWidth = 320

    /// The crop must never be taller than the delivered frame, or the store refuses it and every
    /// preview is blank. So: the display aspect where Plex gives one (an anamorphic file's width over
    /// height would be too tall), rounded down to an even number. Measured on the test server: 16:9
    /// titles come back 320x180.
    static func previewHeight(_ media: PlexMediaDTO) -> Int {
        var aspect = media.aspectRatio ?? 0
        if aspect <= 0, let w = media.width, let h = media.height, w > 0, h > 0 { aspect = Double(w) / Double(h) }
        guard aspect > 0 else { return 180 }
        let height = Int((Double(previewWidth) / aspect).rounded(.down))
        return max(height - height % 2, 2)
    }

    /// Plex's `Marker[]`: intro, credits and commercial breaks, offsets in milliseconds. Plex can mark
    /// credits, a post-credits scene and final credits; the first credits marker of that END run is the
    /// one the next-episode countdown wants. A credits marker far ahead of the last one (a two-parter in
    /// one file, credits halfway) is not part of it, measured with the same allowance
    /// `NextEpisodePolicy.endCredits` uses, the last credits' end standing in for the runtime.
    static func segments(_ markers: [PlexChapterDTO]) -> SkipSegments {
        var segments = SkipSegments()
        var credits: [Range<Duration>] = []
        let sorted = markers.sorted { ($0.startTimeOffset ?? 0) < ($1.startTimeOffset ?? 0) }
        for marker in sorted {
            guard let start = marker.startTimeOffset, let end = marker.endTimeOffset, start < end else { continue }
            let range = Duration.milliseconds(start) ..< Duration.milliseconds(end)
            switch marker.type?.lowercased() {
            case "intro": if segments.intro == nil { segments.intro = range }
            case "credits": credits.append(range)
            case "commercial": segments.commercials.append(range)
            default: break
            }
        }
        if let end = credits.map(\.upperBound).max() {
            let allowance = NextEpisodePolicy.creditsTailAllowance(runtime: end)
            segments.credits = credits.first { end - $0.upperBound <= allowance }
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
    /// `isMusic` adds `type=music`, which puts a track in the server's sessions as a track.
    /// `liveKey` is a tuned session's path: it stands in for the item's key, and `hasMDE=1` goes with
    /// it, as Plex's own clients send a live heartbeat.
    static func timelineRequest(itemID: String, state: State, time: Int, duration: Int?, playbackTime: Int,
                                sessionID: String, isMusic: Bool = false, liveKey: String? = nil) -> PlexRequest {
        var query = [
            URLQueryItem(name: "ratingKey", value: itemID),
            URLQueryItem(name: "key", value: liveKey ?? "/library/metadata/\(itemID)"),
            URLQueryItem(name: "state", value: state.rawValue),
            URLQueryItem(name: "time", value: String(max(time, 0))),
        ]
        if let duration { query.append(URLQueryItem(name: "duration", value: String(duration))) }
        query.append(URLQueryItem(name: "playbackTime", value: String(max(playbackTime, 0))))
        if isMusic { query.append(URLQueryItem(name: "type", value: "music")) }
        if liveKey != nil { query.append(URLQueryItem(name: "hasMDE", value: "1")) }
        return PlexRequest("/:/timeline", query: query, headers: ["X-Plex-Session-Identifier": sessionID])
    }
}

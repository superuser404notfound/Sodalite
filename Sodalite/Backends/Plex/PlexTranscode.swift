import Foundation

/// The universal transcoder's requests: the decision, the `start.m3u8` the engine plays, and the
/// session's ping and stop. Measured against PMS 1.43.6.
///
/// The client profile goes in the query, never in a header: the playlist URL is fetched by AVPlayer,
/// which sends none of our headers, and the decision and the start must name the same profile. A
/// header the server reads only raw; percent-encoded it answered 4005 ("No conversion profile found
/// for protocol hls"), while the query takes it percent-encoded like any value (`HTTPClient` encodes
/// `( ) * ' !` too).
nonisolated enum PlexTranscode {
    static let decisionPath = "/video/:/transcode/universal/decision"
    static let startPath = "/video/:/transcode/universal/start.m3u8"
    static let pingPath = "/video/:/transcode/universal/ping"
    static let stopPath = "/video/:/transcode/universal/stop"

    /// Other platform names answer 400, and `Generic` ships no transcode targets of its own, so the
    /// profile below is all the server knows about us.
    static let platform = "Generic"

    /// AVPlayer plays this route, and it decodes HEVC over HLS only in fMP4.
    private static let videoCodecs = ["hevc", "h264"]
    private static let audioCodecs = ["aac", "ac3", "eac3", "mp3"]

    /// `X-Plex-Client-Profile-Extra`: what the engine takes over HLS, plus a bitrate ceiling for a rung.
    static func profileExtra(from capabilities: PlaybackCapabilities, bitrateCapKbps: Int?) -> String {
        let video = videoCodecs.filter(capabilities.videoCodecs.contains)
        let audio = audioCodecs.filter(capabilities.audioCodecs.contains)
        var clauses = ["add-settings(DirectPlayStreamSelection=true)"]
        if let cap = bitrateCapKbps { clauses.append(bitrateLimitation(cap)) }
        clauses.append(videoTarget(context: "streaming", protocol: "hls", container: "mp4",
                                   video: video.isEmpty ? ["h264"] : video, audio: audio.isEmpty ? ["aac"] : audio))
        clauses.append("add-transcode-target(type=subtitleProfile&context=streaming&protocol=hls&container=webvtt&subtitleCodec=webvtt)")
        return clauses.joined(separator: "+")
    }

    /// The profile a download queue item is decided with. Without one the item ends in
    /// `decisionError` (measured). Original: a direct-play profile over http with everything the
    /// engine opens, so the server hands out the file as it is. A rung: a static transcode into an
    /// H.264 and AAC MP4 under the rung's ceiling, which the server writes before it serves it.
    static func downloadProfileExtra(from capabilities: PlaybackCapabilities, bitrateCapKbps: Int?) -> String {
        guard let cap = bitrateCapKbps else {
            return "add-direct-play-profile(type=videoProfile&protocol=http"
                + "&container=\(profileList(capabilities.videoContainers))"
                + "&videoCodec=\(profileList(capabilities.videoCodecs))"
                + "&audioCodec=\(profileList(capabilities.audioCodecs)))"
        }
        return [videoTarget(context: "static", protocol: "http", container: "mp4", video: ["h264"], audio: ["aac"]),
                bitrateLimitation(cap)].joined(separator: "+")
    }

    private static func videoTarget(context: String, protocol proto: String, container: String,
                                    video: [String], audio: [String]) -> String {
        "add-transcode-target(type=videoProfile&context=\(context)&protocol=\(proto)&container=\(container)"
            + "&videoCodec=\(video.joined(separator: ","))&audioCodec=\(audio.joined(separator: ",")))"
    }

    private static func bitrateLimitation(_ kbps: Int) -> String {
        "add-limitation(scope=videoCodec&scopeName=*&type=upperBound&name=video.bitrate&value=\(kbps)&replace=true)"
    }

    /// Plex's names are plain words; a spelling with other characters (`dts-hd`) has a plain twin in
    /// the engine's list and is left out rather than risk the profile parser.
    private static func profileList(_ names: [String]) -> String {
        var seen: Set<String> = []
        return names.map { $0.lowercased() }
            .filter { name in name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } && seen.insert(name).inserted }
            .joined(separator: ",")
    }

    /// The parameters the decision and the start share. `offset` is seconds; the playlist always
    /// covers the whole item and starts playing there (`#EXT-X-START`), so a seek anywhere stays
    /// inside it. Direct play is never offered: the transcoder is asked only when the file cannot or
    /// should not play as it is, and PMS answers "Direct play OK" for codecs the profile left out.
    static func query(itemID: String, mediaIndex: Int, partIndex: Int, options: RouteOpenOptions,
                      session: String, directStream: Bool, subtitles: SubtitleMode = .none) -> [URLQueryItem] {
        let offset = max(0, Int(options.startPosition?.inSeconds ?? 0))
        let flag = directStream ? "1" : "0"
        return [
            URLQueryItem(name: "path", value: "/library/metadata/\(itemID)"),
            URLQueryItem(name: "mediaIndex", value: String(mediaIndex)),
            URLQueryItem(name: "partIndex", value: String(partIndex)),
            URLQueryItem(name: "protocol", value: "hls"),
            URLQueryItem(name: "fastSeek", value: "1"),
            URLQueryItem(name: "directPlay", value: "0"),
            URLQueryItem(name: "directStream", value: flag),
            URLQueryItem(name: "directStreamAudio", value: flag),
            URLQueryItem(name: "subtitles", value: subtitles.rawValue),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "session", value: session),
            URLQueryItem(name: "hasMDE", value: "1"),
            URLQueryItem(name: "autoAdjustQuality", value: "0"),
            URLQueryItem(name: "mediaBufferSize", value: "102400"),
            URLQueryItem(name: "X-Plex-Session-Identifier", value: session),
            URLQueryItem(name: "X-Plex-Platform", value: platform),
            URLQueryItem(name: "X-Plex-Client-Profile-Name", value: platform),
        ]
    }

    // MARK: Live

    /// A tuned channel's codecs as they come off the air: H.264 and MPEG-2, HEVC where the engine
    /// takes it. MPEG-TS segments, so a broadcast is copied without being repackaged into fMP4.
    private static let liveVideoCodecs = ["h264", "hevc", "mpeg2video"]

    /// The live profile: an MPEG-TS target over HLS, so a broadcast is copied where the engine
    /// decodes it and encoded only where it does not.
    static func liveProfileExtra(from capabilities: PlaybackCapabilities) -> String {
        let video = liveVideoCodecs.filter { $0 == "h264" || capabilities.videoCodecs.contains($0) }
        let audio = audioCodecs.filter(capabilities.audioCodecs.contains)
        return ["add-settings(DirectPlayStreamSelection=true)",
                videoTarget(context: "streaming", protocol: "hls", container: "mpegts",
                            video: video, audio: audio.isEmpty ? ["aac"] : audio),
                "add-transcode-target(type=subtitleProfile&context=streaming&protocol=hls&container=webvtt&subtitleCodec=webvtt)",
        ].joined(separator: "+")
    }

    /// A tuned session's decision and start. `path` is the session path the tune answered (never a
    /// library item), `session` the transcoder's own id, and `X-Plex-Session-Identifier` the tune's,
    /// which ties the transcode to the tuner. `copyts=0` starts the stream's clock at zero. A tuned
    /// session is reachable only through the transcoder, so direct play is never asked.
    static func liveQuery(sessionPath: String, transcodeSession: String, tuneID: String) -> [URLQueryItem] {
        [
            URLQueryItem(name: "hasMDE", value: "1"),
            URLQueryItem(name: "path", value: sessionPath),
            URLQueryItem(name: "mediaIndex", value: "0"),
            URLQueryItem(name: "partIndex", value: "0"),
            URLQueryItem(name: "protocol", value: "hls"),
            URLQueryItem(name: "fastSeek", value: "1"),
            URLQueryItem(name: "directPlay", value: "0"),
            URLQueryItem(name: "directStream", value: "1"),
            URLQueryItem(name: "directStreamAudio", value: "1"),
            URLQueryItem(name: "autoAdjustQuality", value: "0"),
            URLQueryItem(name: "mediaBufferSize", value: "157286"),
            URLQueryItem(name: "session", value: transcodeSession),
            URLQueryItem(name: "subtitles", value: SubtitleMode.none.rawValue),
            URLQueryItem(name: "copyts", value: "0"),
            URLQueryItem(name: "X-Plex-Session-Identifier", value: tuneID),
            URLQueryItem(name: "X-Plex-Incomplete-Segments", value: "1"),
            URLQueryItem(name: "X-Plex-Platform", value: platform),
            URLQueryItem(name: "X-Plex-Client-Profile-Name", value: platform),
        ]
    }

    /// What the transcoder does with the part's selected subtitle. It never reads a stream id from
    /// the request, only the selection `PUT /library/parts/{id}` stored (measured by Plezy), and under
    /// `none` it ignores that selection (measured on PMS 1.43.6).
    ///
    /// Every embedded subtitle is burned under a transcode (ruling R21). PMS 1.43.6 has no file for an
    /// embedded stream (`/library/streams/{id}` answers 501, `/video/:/transcode/universal/subtitles`
    /// 400), and its `sidecar` mode only adds a WebVTT rendition to the HLS master, which the app does
    /// not read.
    enum SubtitleMode: String, Sendable {
        case none
        case burn
    }

    /// What the open writes to the part before it asks the decision (ruling R22: only what the viewer
    /// named, never a cleared subtitle). Indices are the offer's (`MediaTrack.index`): an embedded
    /// stream's container index, an external subtitle's `PlexExternalSubtitleIndex`.
    struct StreamChoice: Equatable, Sendable {
        /// nil leaves the part's stored audio as it is.
        var audioStreamID: Int?
        /// Only for a burn; nil leaves the stored subtitle as it is.
        var subtitleStreamID: Int?
        var subtitles: SubtitleMode

        init(source: OfferedSource, options: RouteOpenOptions) {
            let ids = source.recipe.plexStreamIDs
            let tracks = source.tracks ?? []
            audioStreamID = options.audioTrack.flatMap { index in
                tracks.contains { $0.kind == .audio && $0.index == index } ? ids[index] : nil
            }
            subtitles = .none
            // An external file is the app's to load (`/library/streams/{id}.{ext}`), so it never gets here
            // as a burn; an index the part does not list as an embedded subtitle burns nothing.
            guard let index = options.subtitleTrack,
                  tracks.contains(where: { $0.kind == .subtitle && $0.index == index && $0.isExternal != true }),
                  let id = ids[index] else { return }
            subtitleStreamID = id
            subtitles = .burn
        }
    }

    static func streamChoiceRequest(partID: String, audioStreamID: Int?, subtitleStreamID: Int?) -> PlexRequest? {
        var query: [URLQueryItem] = []
        if let audioStreamID { query.append(URLQueryItem(name: "audioStreamID", value: String(audioStreamID))) }
        if let subtitleStreamID { query.append(URLQueryItem(name: "subtitleStreamID", value: String(subtitleStreamID))) }
        guard !query.isEmpty else { return nil }
        query.append(URLQueryItem(name: "allParts", value: "1"))
        return PlexRequest(.put, "/library/parts/\(partID)", query: query)
    }

    /// The rung as Plex's video bitrate ceiling in kbit/s. nil for Original.
    @MainActor static func bitrateCapKbps(_ quality: StreamingQuality) -> Int? {
        quality.maxStreamingBitrate.map { $0 / 1000 }
    }

    static func decisionRequest(query: [URLQueryItem]) -> PlexRequest {
        PlexRequest(decisionPath, query: query, headers: [
            "X-Plex-Platform": platform,
            "X-Plex-Client-Profile-Name": platform,
        ])
    }

    static func pingRequest(session: String) -> PlexRequest {
        PlexRequest(pingPath, query: [URLQueryItem(name: "session", value: session)])
    }

    static func stopRequest(session: String) -> PlexRequest {
        PlexRequest(stopPath, query: [URLQueryItem(name: "session", value: session)])
    }

    /// A copy of the file's video and audio into HLS is a direct stream; anything encoded is a
    /// transcode. PMS 1.43 marks the part `transcode` even when every stream in it is `copy`
    /// (measured), so the streams decide.
    static func method(of decision: PlexDecisionDTO) -> PlayMethod {
        guard let part = decision.part else { return .transcode }
        if part.decision == "copy" { return .directStream }
        let streams = part.streams.filter { $0.streamType == 1 || $0.streamType == 2 }
        return !streams.isEmpty && streams.allSatisfy { $0.decision == "copy" } ? .directStream : .transcode
    }
}

/// `GET /video/:/transcode/universal/decision`. A code at or above 2000 is an error (Plex Web reads
/// it the same way): 2000 "Neither direct play nor conversion is available", 4005 "No conversion
/// profile found", and so on.
nonisolated struct PlexDecisionDTO: Decodable, Sendable {
    let generalDecisionCode: Int?
    let generalDecisionText: String?
    let transcodeDecisionCode: Int?
    let transcodeDecisionText: String?
    /// The part the server chose, with its own decision and each stream's.
    let part: Part?
    /// What the chosen media comes out as.
    let videoCodec: String?
    let audioCodec: String?

    nonisolated struct Part: Decodable, Sendable {
        let decision: String?
        let streams: [Stream]

        enum CodingKeys: String, CodingKey { case decision, streams = "Stream" }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            decision = c.lenientString(forKey: .decision)?.lowercased()
            streams = (try? c.decodeIfPresent([Stream].self, forKey: .streams)) ?? []
        }
    }

    nonisolated struct Stream: Decodable, Sendable {
        let streamType: Int?
        let decision: String?

        enum CodingKeys: String, CodingKey { case streamType, decision }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            streamType = c.lenientInt(forKey: .streamType)
            decision = c.lenientString(forKey: .decision)?.lowercased()
        }
    }

    private nonisolated struct Metadata: Decodable {
        let media: [Media]
        enum CodingKeys: String, CodingKey { case media = "Media" }
        init(from decoder: Decoder) throws {
            media = (try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent([Media].self, forKey: .media)) ?? []
        }
    }

    private nonisolated struct Media: Decodable {
        let selected: Bool?
        let parts: [Part]
        let videoCodec: String?
        let audioCodec: String?
        enum CodingKeys: String, CodingKey { case selected, parts = "Part", videoCodec, audioCodec }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            selected = c.lenientBool(forKey: .selected)
            parts = (try? c.decodeIfPresent([Part].self, forKey: .parts)) ?? []
            videoCodec = c.lenientString(forKey: .videoCodec)?.lowercased()
            audioCodec = c.lenientString(forKey: .audioCodec)?.lowercased()
        }
    }

    enum CodingKeys: String, CodingKey {
        case generalDecisionCode, generalDecisionText, transcodeDecisionCode, transcodeDecisionText
        case metadata = "Metadata"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generalDecisionCode = c.lenientInt(forKey: .generalDecisionCode)
        generalDecisionText = c.lenientString(forKey: .generalDecisionText)
        transcodeDecisionCode = c.lenientInt(forKey: .transcodeDecisionCode)
        transcodeDecisionText = c.lenientString(forKey: .transcodeDecisionText)
        let media = ((try? c.decodeIfPresent([Metadata].self, forKey: .metadata)) ?? []).first?.media ?? []
        let chosen = media.first { $0.selected == true } ?? media.first
        part = chosen?.parts.first
        videoCodec = chosen?.videoCodec
        audioCodec = chosen?.audioCodec
    }

    /// The server's sentence when the decision is an error, else nil. An error without a sentence
    /// answers an empty one, which the player replaces with its own.
    var refusal: String? {
        guard let code = generalDecisionCode ?? transcodeDecisionCode, code >= 2000 else { return nil }
        return generalDecisionText ?? transcodeDecisionText ?? ""
    }
}

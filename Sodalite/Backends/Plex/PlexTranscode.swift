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
        if let cap = bitrateCapKbps {
            clauses.append("add-limitation(scope=videoCodec&scopeName=*&type=upperBound&name=video.bitrate&value=\(cap)&replace=true)")
        }
        clauses.append("add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mp4"
                       + "&videoCodec=\((video.isEmpty ? ["h264"] : video).joined(separator: ","))"
                       + "&audioCodec=\((audio.isEmpty ? ["aac"] : audio).joined(separator: ",")))")
        clauses.append("add-transcode-target(type=subtitleProfile&context=streaming&protocol=hls&container=webvtt&subtitleCodec=webvtt)")
        return clauses.joined(separator: "+")
    }

    /// The parameters the decision and the start share. `offset` is seconds; the playlist always
    /// covers the whole item and starts playing there (`#EXT-X-START`), so a seek anywhere stays
    /// inside it. Direct play is never offered: the transcoder is asked only when the file cannot or
    /// should not play as it is, and PMS answers "Direct play OK" for codecs the profile left out.
    static func query(itemID: String, mediaIndex: Int, partIndex: Int, options: RouteOpenOptions,
                      session: String, directStream: Bool) -> [URLQueryItem] {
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
            URLQueryItem(name: "subtitles", value: "none"),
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
        enum CodingKeys: String, CodingKey { case selected, parts = "Part" }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            selected = c.lenientBool(forKey: .selected)
            parts = (try? c.decodeIfPresent([Part].self, forKey: .parts)) ?? []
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
        part = (media.first { $0.selected == true } ?? media.first)?.parts.first
    }

    /// The server's sentence when the decision is an error, else nil. An error without a sentence
    /// answers an empty one, which the player replaces with its own.
    var refusal: String? {
        guard let code = generalDecisionCode ?? transcodeDecisionCode, code >= 2000 else { return nil }
        return generalDecisionText ?? transcodeDecisionText ?? ""
    }
}

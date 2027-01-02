import Foundation

nonisolated enum SiloLiveTV {
    /// The guide route's own limits.
    static let guideWindow: TimeInterval = 6 * 3600
    static let guideRows = 50
    /// The line-up is read in blocks of this many channels, which neighbouring rows share.
    static let blockRows = 20

    // MARK: Requests

    static let capabilitiesRequest = SiloRequest("tv/capabilities", scope: .profile)

    /// Live channels only. A scheduled channel (Silo's own, made of library films) plays as a library
    /// file from a position, which this app does not do yet.
    static func channelsRequest(offset: Int, limit: Int, favoritesOnly: Bool) -> SiloRequest {
        SiloRequest("tv/channels", query: listQuery(favoritesOnly: favoritesOnly) + [
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "limit", value: String(min(max(limit, 1), 500))),
        ], scope: .profile)
    }

    static func guideRequest(rows: GuideRows, start: Date, end: Date) -> SiloRequest {
        var query: [URLQueryItem] = [
            URLQueryItem(name: "start", value: stamp(start)),
            URLQueryItem(name: "end", value: stamp(end)),
        ]
        switch rows {
        case .channel(let id):
            query.append(URLQueryItem(name: "channel_id", value: id))
        case .lineup(let offset, let limit):
            query += listQuery(favoritesOnly: false)
            query.append(URLQueryItem(name: "offset", value: String(offset)))
            query.append(URLQueryItem(name: "limit", value: String(min(max(limit, 1), guideRows))))
        }
        return SiloRequest("tv/guide", query: query, scope: .profile)
    }

    nonisolated enum GuideRows: Hashable, Sendable {
        case channel(String)
        case lineup(offset: Int, limit: Int)
    }

    static func onNowRequest(channelID: String) -> SiloRequest {
        SiloRequest("tv/on-now", query: [URLQueryItem(name: "channel_id", value: channelID),
                                         URLQueryItem(name: "upcoming", value: "5")], scope: .profile)
    }

    static func onNowRequest(cursor: String?, upcoming: Int, kind: String?) -> SiloRequest {
        var query = listQuery(favoritesOnly: false)
        if let kind { query.append(URLQueryItem(name: "program_kind", value: kind)) }
        query.append(URLQueryItem(name: "upcoming", value: String(upcoming)))
        query.append(URLQueryItem(name: "limit", value: "100"))
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return SiloRequest("tv/on-now", query: query, scope: .profile)
    }

    static func programRequest(id: String) -> SiloRequest {
        SiloRequest("tv/programs/\(id)", scope: .profile)
    }

    static func favoriteRequest(channelID: String, isFavorite: Bool) -> SiloRequest {
        SiloRequest(isFavorite ? .put : .delete, "tv/favorites/\(channelID)", scope: .profile)
    }

    static func startRequest(channelID: String, _ body: SiloTVStartBody, profile: SiloProfileBinding) -> SiloRequest {
        bound(SiloRequest(.post, "tv/channels/\(channelID)/session", body: body, scope: .profile, timeout: 30), profile)
    }

    static func sessionRequest(id: String, waitSeconds: Int?, profile: SiloProfileBinding,
                               timeout: TimeInterval = 20) -> SiloRequest {
        let query = waitSeconds.map { [URLQueryItem(name: "wait_seconds", value: String($0))] } ?? []
        return bound(SiloRequest("tv/sessions/\(id)", query: query, scope: .profile, timeout: timeout), profile)
    }

    static func heartbeatRequest(id: String, isPaused: Bool, profile: SiloProfileBinding) -> SiloRequest {
        bound(SiloRequest(.post, "tv/sessions/\(id)/heartbeat", body: SiloTVHeartbeatBody(isPaused: isPaused),
                          scope: .profile, timeout: 15), profile)
    }

    /// `release` closes the provider's connection at once instead of keeping it a few seconds, which
    /// a playlist account with one allowed stream needs for the next channel to open.
    static func stopRequest(id: String, release: Bool, profile: SiloProfileBinding?) -> SiloRequest {
        var request = SiloRequest(.delete, "tv/sessions/\(id)",
                                  query: release ? [URLQueryItem(name: "release", value: "true")] : [],
                                  scope: .profile, timeout: 20)
        request.profile = profile
        return request
    }

    private static func listQuery(favoritesOnly: Bool) -> [URLQueryItem] {
        var query = [URLQueryItem(name: "mode", value: "live")]
        if favoritesOnly { query.append(URLQueryItem(name: "favorites_only", value: "true")) }
        return query
    }

    private static func bound(_ request: SiloRequest, _ profile: SiloProfileBinding) -> SiloRequest {
        var request = request
        request.profile = profile
        request.keepsUnavailableProblem = true
        return request
    }

    private static func stamp(_ date: Date) -> String {
        date.formatted(.iso8601)
    }

    // MARK: Domain

    static func channel(_ dto: SiloTVChannelDTO) -> Channel {
        Channel(id: dto.id, name: dto.name ?? dto.number ?? dto.id, channelNumber: dto.number,
                artwork: ArtworkSet(primary: SiloArtworkResolver.ref(dto.logoUrl)),
                isFavorite: dto.favorite == true)
    }

    /// nil for a stretch without a listing: the guide draws its own placeholder there.
    static func program(_ dto: SiloTVProgramDTO, channel: SiloTVChannelDTO) -> Program? {
        guard dto.listing != "none" else { return nil }
        return Program(
            id: dto.id,
            channelId: channel.id,
            channelName: channel.name,
            name: dto.title ?? channel.name ?? "",
            overview: dto.description,
            startDate: dto.startAt,
            endDate: dto.endAt,
            genres: dto.categories,
            artwork: ArtworkSet(primary: SiloArtworkResolver.ref(dto.imageUrl)),
            isLive: dto.isLive,
            isNews: dto.kind == "news",
            isMovie: dto.kind == "movie",
            isSeries: dto.kind == "series",
            isKids: dto.kind == "kids",
            isSports: dto.kind == "sports",
            parentIndexNumber: dto.seasonNumber,
            indexNumber: dto.episodeNumber,
            episodeTitle: dto.subtitle,
            productionYear: dto.year)
    }

    private static let blockPrefix = "block|"

    static func program(_ block: SiloTVGuideDTO.Block, channel: SiloTVChannelDTO) -> Program {
        Program(id: blockPrefix + channel.id + "|" + stamp(block.startAt), channelId: channel.id,
                channelName: channel.name,
                name: String(localized: "livetv.guide.shortPrograms", defaultValue: "Short programs"),
                startDate: block.startAt, endDate: block.endAt)
    }

    /// Stands for a run of programs and has no page of its own on the server.
    static func isBlock(_ programID: String) -> Bool { programID.hasPrefix(blockPrefix) }

    static func kind(of category: GuideFilter.Category) -> String {
        switch category {
        case .sports: "sports"
        case .kids: "kids"
        case .news: "news"
        case .movies: "movie"
        }
    }

    static func matches(_ program: Program, category: GuideFilter.Category) -> Bool {
        switch category {
        case .sports: program.isSports == true
        case .kids: program.isKids == true
        case .news: program.isNews == true
        case .movies: program.isMovie == true
        }
    }

    static func matches(_ program: Program, category: LiveProgramCategory, now: Date) -> Bool {
        switch category {
        case .airing: program.isAiring(at: now)
        case .series: program.isSeries == true
        case .movies: program.isMovie == true
        case .sports: program.isSports == true
        case .kids: program.isKids == true
        case .news: program.isNews == true
        }
    }

    static func windows(from start: Date, to end: Date) -> [(start: Date, end: Date)] {
        var windows: [(start: Date, end: Date)] = []
        var at = start
        while at < end {
            let next = min(at.addingTimeInterval(guideWindow), end)
            // Sent in whole seconds, and the route refuses an end that is not after its start.
            if next.timeIntervalSince(at) >= 1 { windows.append((at, next)) }
            at = next
        }
        return windows
    }

    // MARK: Playing

    static func tracks(_ session: SiloTVSessionDTO) -> [MediaTrack] {
        let playback = session.playback
        let source = playback?.source
        let isDirect = session.delivery == "direct"
        // Named even when Silo does not say: the player takes an unnamed codec for a failed probe and
        // tunes a second time. Silo converts to H.264 and AAC where it does not pass a stream on.
        let video = (isDirect ? source?.videoCodec : playback?.video?.codec) ?? "h264"
        let picture = MediaTrack(index: 0, kind: .video, codec: video)
        if playback?.audio?.action == "none" { return [picture] }
        let audio = (isDirect ? source?.audioCodec : playback?.audio?.codec) ?? "aac"
        return [picture, MediaTrack(index: 1, kind: .audio, codec: audio, isDefault: true)]
    }

    static func method(_ session: SiloTVSessionDTO) -> PlayMethod {
        if session.delivery == "direct" { return .directPlay }
        return session.playback?.method == "transcode" ? .transcode : .directStream
    }

    /// The ends after which Silo's docs say not to start again without the viewer. After every other
    /// one a new session is fine.
    static func endedForGood(_ session: SiloTVSessionDTO, pausedFor: Duration) -> LiveTuneRefused? {
        guard session.state == "ended", let reason = session.endReason else { return nil }
        switch reason {
        case "stopped_by_admin", "outranked", "repeating_clip", "unsupported_source", "access_changed",
             "profile_changed", "signed_out":
            return LiveTuneRefused(message: refusal(type: session.refusal?.type, code: reason))
        // Also the end of a session that lost its connection for 45 seconds, which may open again.
        case "expired" where pausedFor >= pauseLimit(session):
            return LiveTuneRefused(message: String(localized: "player.notice.pausedTooLong",
                                                   defaultValue: "Paused too long, so the server ended playback."))
        default:
            return nil
        }
    }

    private static func pauseLimit(_ session: SiloTVSessionDTO) -> Duration {
        let window = session.timeshiftWindowSeconds ?? 0
        return .seconds(window > 0 ? window : 1800)
    }

    /// What the viewer reads when Silo does not open a channel. Silo's own `detail` is written for
    /// logs, and its docs say never to show it.
    static func refusal(type: String?, code: String?) -> String {
        switch (type, code) {
        case (_, "repeating_clip"):
            String(localized: "livetv.silo.refused.repeatingClip",
                   defaultValue: "The channel's source sends a short clip instead of the channel. Its account has usually expired or reached its connection limit.")
        case (_, "conversion_off"), (_, "conversion_limit"), (_, "conversion_too_slow"):
            String(localized: "livetv.silo.refused.conversion",
                   defaultValue: "The server would have to convert this channel, and it can't do that right now.")
        case ("tv_stream_stopped", _), (_, "stopped_by_admin"):
            String(localized: "livetv.silo.refused.stopped",
                   defaultValue: "An administrator stopped this channel.")
        case ("tv_stream_limit_reached", _), (_, "outranked"):
            String(localized: "multiview.error.tuner.body",
                   defaultValue: "The server could not open another channel right now. All tuners may be in use.")
        case ("tv_unsupported_source", _), ("tv_source_refused", _), ("not_found", _), ("capability_disabled", _),
             ("capability_unsupported", _), (_, "unsupported_source"):
            String(localized: "livetv.silo.refused.unsupported",
                   defaultValue: "The server can't play this channel.")
        case ("permission_denied", _), (_, "access_changed"), (_, "profile_changed"), (_, "signed_out"):
            String(localized: "livetv.silo.refused.denied",
                   defaultValue: "This profile isn't allowed to watch this channel.")
        default:
            String(localized: "livetv.silo.refused.unavailable",
                   defaultValue: "The channel's source doesn't answer right now. Try again later.")
        }
    }
}

nonisolated enum SiloLiveRecipeKey: String {
    case stream = "silo.live.stream"
    case master = "silo.live.master"
}

import Foundation

/// A guide entry's id. It carries what a recording asks for later (`guid`, for
/// `/media/subscriptions/template?guid=`) and is unique per airing, since one program can air
/// several times in a window. `<channel>|<beginsAt>|<guid>`; the guid goes last because it holds
/// colons and slashes of its own.
nonisolated struct PlexLiveProgramID: Equatable, Sendable {
    let channel: String
    let beginsAt: Int
    let guid: String

    var rawValue: String { "\(channel)|\(beginsAt)|\(guid)" }

    init(channel: String, beginsAt: Int, guid: String) {
        self.channel = channel
        self.beginsAt = beginsAt
        self.guid = guid
    }

    init?(rawValue: String) {
        let parts = rawValue.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let begins = Int(parts[1]), !parts[2].isEmpty else { return nil }
        self.init(channel: parts[0], beginsAt: begins, guid: parts[2])
    }
}

/// What closes a tune: the program it tuned, the session path and the tune's own
/// `X-Plex-Session-Identifier`. The handle names this one tune, never the channel, so a close can
/// only ever stop a session this install opened, even from the leftover sweep of a later launch.
/// `<ratingKey>|<key>|<tune id>`, the id last so the player's log token (the last 8 characters) is
/// a slice of a random id and not of the server's session path.
nonisolated struct PlexLiveTunerHandle: Equatable, Sendable {
    let ratingKey: String
    let key: String
    let tuneID: String

    var handle: LiveTunerHandle { LiveTunerHandle(rawValue: "\(ratingKey)|\(key)|\(tuneID)") }

    init(ratingKey: String, key: String, tuneID: String) {
        self.ratingKey = ratingKey
        self.key = key
        self.tuneID = tuneID
    }

    init?(_ handle: LiveTunerHandle) {
        let raw = handle.rawValue
        guard let last = raw.lastIndex(of: "|"), let first = raw.firstIndex(of: "|"), first < last else { return nil }
        let tune = String(raw[raw.index(after: last)...])
        let key = String(raw[raw.index(after: first)..<last])
        guard !tune.isEmpty, !key.isEmpty else { return nil }
        self.init(ratingKey: String(raw[..<first]), key: key, tuneID: tune)
    }
}

/// The Live TV requests and the mapping of their answers onto the Domain.
nonisolated enum PlexLiveTV {
    static let dvrsRequest = PlexRequest("/livetv/dvrs")
    static let providersRequest = PlexRequest("/media/providers")

    /// The cloud guide's channel list, which Plex Web asks before a provider's DVR line-up.
    static let cloudChannelsRequest = PlexRequest("/lineups/plex/channels")

    static func channelsRequest(provider identifier: String) -> PlexRequest {
        PlexRequest("/\(identifier)/lineups/dvr/channels")
    }

    /// Airings that end after `start` and begin before `end`, in epoch seconds. The names carry the
    /// comparison (`endsAt>=…`), as Plex's own clients send them.
    static func gridRequest(key: String, start: Date, end: Date) -> PlexRequest {
        PlexRequest(key, query: [
            URLQueryItem(name: "endsAt>", value: String(Int(start.timeIntervalSince1970))),
            URLQueryItem(name: "beginsAt<", value: String(Int(end.timeIntervalSince1970))),
        ])
    }

    /// Tuning waits for the tuner and the server's first look at the stream.
    static let tuneTimeout: TimeInterval = 60

    static func tuneRequest(dvr: String, channel: String, tuneID: String) -> PlexRequest {
        var request = PlexRequest(.post, "/livetv/dvrs/\(dvr)/channels/\(channel)/tune",
                                  query: [URLQueryItem(name: "X-Plex-Session-Identifier", value: tuneID)])
        request.timeout = tuneTimeout
        return request
    }

    /// The live heartbeat (`state` playing or paused, every 10 s) and the stop (`state=stopped`,
    /// time 0) both go through `PlexPlaybackEncoding.timelineRequest` with the session path as `key`.
    static func stopRequest(_ tuner: PlexLiveTunerHandle) -> PlexRequest {
        PlexPlaybackEncoding.timelineRequest(
            itemID: tuner.ratingKey, state: .stopped, time: 0, duration: nil, playbackTime: 0,
            sessionID: tuner.tuneID, liveKey: tuner.key)
    }

    /// The stop for a tune whose answer named no session: only the tune id and the channel.
    static func stopRequest(channel: String, tuneID: String) -> PlexRequest {
        PlexRequest("/:/timeline", query: [
            URLQueryItem(name: "ratingKey", value: channel),
            URLQueryItem(name: "state", value: PlexPlaybackEncoding.State.stopped.rawValue),
            URLQueryItem(name: "time", value: "0"),
        ], headers: ["X-Plex-Session-Identifier": tuneID])
    }

    /// The names an answer carries at the top and inside `MediaContainer`, never a value, for a log
    /// line about an answer that did not read.
    static func answerKeys(_ data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "not a JSON object (\(data.count) bytes)"
        }
        var keys = object.keys.sorted()
        if let container = object["MediaContainer"] as? [String: Any] {
            keys += container.keys.sorted().map { "MediaContainer.\($0)" }
        }
        return keys.joined(separator: ",")
    }

    // MARK: Mapping

    static func channel(_ dto: PlexLiveChannelsDTO.Channel, serverID: String?) -> Channel? {
        guard let key = dto.key, !key.isEmpty else { return nil }
        return Channel(id: key, name: dto.title ?? dto.number ?? key, channelNumber: dto.number,
                       artwork: ArtworkSet(primary: PlexArtworkResolver.ref(dto.thumb)), serverID: serverID)
    }

    /// One Domain program per airing. `channelID` turns the airing's channel identifier into the id
    /// of a channel in the line-up; an airing of a channel the line-up does not hold is left out.
    static func programs(_ dto: PlexLiveGridDTO.Program, serverID: String?,
                         channelID: (String) -> String?) -> [Program] {
        let isEpisode = dto.type == "episode"
        let genres = dto.genres
        let folded = Set(genres.map { $0.lowercased() })
        func flagged(_ names: String...) -> Bool { names.contains { name in folded.contains { $0.contains(name) } } }
        let isMovie = dto.type == "movie"
        let isSports = flagged("sport")
        let reference = programReference(dto)
        var artwork = ArtworkSet(primary: PlexArtworkResolver.ref(dto.thumb ?? dto.grandparentThumb))
        if let art = PlexArtworkResolver.ref(dto.art) { artwork.backdrops = [art] }

        return dto.airings.compactMap { airing in
            guard let identifier = airing.channelIdentifier ?? dto.channelID,
                  let channel = channelID(identifier),
                  let begins = airing.beginsAt, let ends = airing.endsAt, let reference else { return nil }
            return Program(
                id: PlexLiveProgramID(channel: identifier, beginsAt: begins, guid: reference).rawValue,
                channelId: channel,
                channelName: airing.channelCallSign,
                name: (isEpisode ? dto.grandparentTitle : nil) ?? dto.title ?? "",
                overview: dto.summary,
                startDate: Date(timeIntervalSince1970: TimeInterval(begins)),
                endDate: Date(timeIntervalSince1970: TimeInterval(ends)),
                genres: genres.isEmpty ? nil : genres,
                artwork: artwork,
                isLive: dto.live,
                isNews: flagged("news"),
                isMovie: isMovie,
                isSeries: isEpisode && !isSports,
                isKids: flagged("kids", "children"),
                isSports: isSports,
                seriesName: isEpisode ? dto.grandparentTitle : nil,
                parentIndexNumber: isEpisode ? dto.parentIndex : nil,
                indexNumber: isEpisode ? dto.index : nil,
                episodeTitle: isEpisode && dto.grandparentTitle != nil ? dto.title : nil,
                seriesTimerId: dto.seriesRuleID,
                productionYear: dto.year,
                serverID: serverID)
        }
    }

    /// What a program id carries for a recording: the guid the template is asked with.
    static func programReference(_ dto: PlexLiveGridDTO.Program) -> String? {
        dto.guid ?? dto.ratingKey ?? dto.key
    }

    /// What a guide chip or an overview row asks for, from the flags `programs` set.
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
        case .series: program.isSeries == true && program.isMovie != true && program.isSports != true
        case .movies: program.isMovie == true
        case .sports: program.isSports == true
        case .kids: program.isKids == true
        case .news: program.isNews == true
        }
    }

    /// The transcoder's output as the offer's tracks, so the player sees a known video codec and
    /// does not ask a second time at its re-encode cap (which would tune twice). The decision names
    /// what it writes; the tune's own media is the fallback.
    static func tracks(decision: PlexDecisionDTO, tune: PlexTuneDTO.Metadata) -> [MediaTrack] {
        var tracks: [MediaTrack] = []
        if let video = decision.videoCodec ?? tune.videoCodec {
            tracks.append(MediaTrack(index: 0, kind: .video, codec: video))
        }
        if let audio = decision.audioCodec ?? tune.audioCodec {
            tracks.append(MediaTrack(index: 1, kind: .audio, codec: audio, isDefault: true))
        }
        return tracks
    }
}

// MARK: Recordings

/// The DVR's recording rules (`/media/subscriptions`) and their grabs. Every route here answers the
/// owner 401 without Plex Pass (measured), which is the plan and not the token, so each request is
/// marked `unauthorizedIsAPlanLimit`.
nonisolated extension PlexLiveTV {
    private static func dvr(_ request: PlexRequest) -> PlexRequest {
        var request = request
        request.unauthorizedIsAPlanLimit = true
        return request
    }

    static let rulesRequest = dvr(PlexRequest("/media/subscriptions", query: [
        URLQueryItem(name: "includeGrabs", value: "1"),
    ]))

    static let scheduledRequest = dvr(PlexRequest("/media/subscriptions/scheduled"))

    static func templateRequest(guid: String) -> PlexRequest {
        dvr(PlexRequest("/media/subscriptions/template", query: [URLQueryItem(name: "guid", value: guid)]))
    }

    /// A new rule from one template entry: the entry's own parameters as they came, where it records
    /// to, its type and every setting at its value (else its default), as Plex's clients send it.
    static func createRequest(from rule: PlexSubscriptionDTO) -> PlexRequest {
        var query: [URLQueryItem] = []
        if let parameters = rule.parameters, !parameters.isEmpty {
            var parts = URLComponents()
            parts.percentEncodedQuery = parameters
            query += parts.queryItems ?? []
        }
        if let section = rule.targetSectionID { query.append(URLQueryItem(name: "targetLibrarySectionID", value: section)) }
        if let location = rule.targetLocationID {
            query.append(URLQueryItem(name: "targetSectionLocationID", value: location))
        }
        if let type = rule.type { query.append(URLQueryItem(name: "type", value: String(type))) }
        for setting in rule.settings {
            guard let id = setting.id, !id.isEmpty, let value = setting.value else { continue }
            query.append(URLQueryItem(name: "prefs[\(id)]", value: value))
        }
        return dvr(PlexRequest(.post, "/media/subscriptions", query: query))
    }

    static func cancelGrabRequest(id: String) -> PlexRequest {
        dvr(PlexRequest(.delete, "/media/grabbers/operations/\(id)"))
    }

    static func deleteRuleRequest(id: String) -> PlexRequest {
        dvr(PlexRequest(.delete, "/media/subscriptions/\(id)"))
    }

    /// A rule's finished recordings: the items of its target section that carry its guid. A series
    /// rule names the show, so its recordings are the episodes under that show's guid. The guid
    /// filters were measured on PMS 1.43.6; nil for a rule without a section or a guid.
    static func recordingsRequest(_ rule: PlexSubscriptionDTO) -> PlexRequest? {
        guard let section = rule.targetSectionID, !section.isEmpty,
              let guid = rule.subject?.guid, !guid.isEmpty else { return nil }
        let filter: [URLQueryItem]
        switch rule.type {
        case PlexSubscriptionDTO.seriesType:
            filter = [URLQueryItem(name: "type", value: "4"), URLQueryItem(name: "show.guid", value: guid)]
        case 1, 4:
            filter = [URLQueryItem(name: "type", value: String(rule.type ?? 0)), URLQueryItem(name: "guid", value: guid)]
        default:
            return nil
        }
        return PlexRequest("/library/sections/\(section)/all", query: filter)
    }

    static func seriesRule(_ rule: PlexSubscriptionDTO) -> SeriesRecordingRule? {
        guard rule.isSeries, let key = rule.key, !key.isEmpty else { return nil }
        return SeriesRecordingRule(id: key, name: rule.subject?.title ?? rule.title, overview: rule.subject?.summary)
    }

    /// A grab as a timer. Its program id is the one the guide gave the airing, so the guide's record
    /// dot finds it. `seriesRuleIDs` are the rules that record a whole show: only a grab of one of
    /// those names its rule, since a single-airing rule is cancelled through its grab.
    static func timer(_ operation: PlexGrabOperationDTO, seriesRuleIDs: Set<String>,
                      channelID: (String) -> String?) -> RecordingTimer? {
        let id = operation.id.flatMap { $0.isEmpty ? nil : $0 }
            ?? operation.key.flatMap { $0.split(separator: "/").last.map(String.init) }
        guard let id else { return nil }
        let program = operation.program
        let airing = program?.airings.first
        let identifier = airing?.channelIdentifier ?? program?.channelID
        var programID: String?
        if let program, let identifier, let begins = airing?.beginsAt, let reference = programReference(program) {
            programID = PlexLiveProgramID(channel: identifier, beginsAt: begins, guid: reference).rawValue
        }
        let isEpisode = program?.type == "episode"
        return RecordingTimer(
            id: id,
            programId: programID,
            channelId: identifier.map { channelID($0) ?? $0 },
            name: (isEpisode ? program?.grandparentTitle : nil) ?? program?.title,
            channelName: airing?.channelCallSign,
            startDate: airing?.beginsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            endDate: airing?.endsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            seriesTimerId: operation.subscriptionID.flatMap { seriesRuleIDs.contains($0) ? $0 : nil },
            status: status(operation.status))
    }

    /// Plex's grab states (Plezy's list). nil for a grab that names none, which Plex's clients read
    /// as scheduled too.
    static func status(_ raw: String?) -> RecordingTimer.Status? {
        switch raw {
        case nil, "": nil
        case "scheduled": .new
        case "grabbing", "recording", "inprogress", "in_progress": .inProgress
        case "complete", "completed": .completed
        case "cancelled", "canceled": .cancelled
        case "error", "failed": .error
        default: .unknown
        }
    }
}

nonisolated enum PlexLiveRecipeKey: String {
    /// The start playlist's query, percent-encoded, without the token.
    case startQuery
}

extension PlaybackRouteRecipe {
    nonisolated subscript(plexLive key: PlexLiveRecipeKey) -> String? { payload[key.rawValue] }
}

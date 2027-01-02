import Foundation

/// Live TV on a Silo (0.24 and later), for the channels of a tuner or a playlist. The server has it
/// off by default; then, and for a profile without access, the channel list is empty and the tab
/// stays hidden. Silo records nothing.
///
/// A tune opens a session. Where the server can, it hands over the channel's own transport stream,
/// which the engine plays as it is (MPEG-2, interlaced, AC-3). Otherwise it writes an HLS playlist.
@MainActor
final class SiloLiveTVService: LiveTVBackend {
    private let client: SiloClient
    private let installation: @MainActor (_ refresh: Bool) async throws -> String
    private let sessions: SiloLiveSessions
    private let pollInterval: Duration

    private var capabilities: (value: SiloTVCapabilitiesDTO?, at: ContinuousClock.Instant, profile: String?)?
    /// Each channel's place in the line-up, which lets the guide read neighbours together.
    private var offsets: (byChannel: [String: Int], profile: String?) = ([:], nil)
    private var onNow: (reads: [Int: (read: Task<[Program], Error>, at: ContinuousClock.Instant)], profile: String?) = ([:], nil)
    private var blocks: (reads: [GuideBlock: (read: Task<GuideAnswer, Error>, at: ContinuousClock.Instant)], profile: String?) = ([:], nil)

    private static let reuse: Duration = .seconds(60)
    /// Silo gives a slow source up to 30 seconds.
    private static let startLimit: Duration = .seconds(40)
    /// Channels the overview looks through, in pages of 100.
    private static let overviewPages = 5
    /// The same for the guide's genres, which should find every channel.
    private static let indexPages = 50
    private static let indexReuse: Duration = .seconds(300)

    init(client: SiloClient, sessions: SiloLiveSessions, pollInterval: Duration = .seconds(1),
         installation: @escaping @MainActor (_ refresh: Bool) async throws -> String) {
        self.client = client
        self.sessions = sessions
        self.pollInterval = pollInterval
        self.installation = installation
    }

    // MARK: Channels

    /// nil where the server has no TV routes at all (before 0.24).
    private func currentCapabilities(refresh: Bool) async throws -> SiloTVCapabilitiesDTO? {
        let profile = client.profileID
        if !refresh, let capabilities, capabilities.profile == profile,
           ContinuousClock.now - capabilities.at < Self.reuse { return capabilities.value }
        let value: SiloTVCapabilitiesDTO?
        do {
            value = try await client.send(SiloLiveTV.capabilitiesRequest, as: SiloTVCapabilitiesDTO.self)
        } catch let problem as SiloProblem where problem.status == 404 || problem.status == 501 {
            value = nil
        }
        if client.profileID == profile { capabilities = (value, .now, profile) }
        return value
    }

    func getChannels(userID: String, startIndex: Int, limit: Int, filter: GuideFilter) async throws -> ChannelPage {
        let empty = ChannelPage(items: [], totalRecordCount: 0)
        guard filter.kind != .radio,
              try await currentCapabilities(refresh: startIndex == 0)?.offersLive == true else { return empty }
        let profile = client.profileID
        let list: SiloTVChannelListDTO
        do {
            list = try await client.send(SiloLiveTV.channelsRequest(offset: startIndex, limit: limit,
                                                                    favoritesOnly: filter.favoritesOnly),
                                         as: SiloTVChannelListDTO.self)
        } catch let problem as SiloProblem where problem.code == "capability_disabled" {
            return empty
        }
        let items = list.items.values
        let dropped = list.items.dropped
        if !filter.favoritesOnly, client.profileID == profile {
            if offsets.profile != profile { offsets = ([:], profile) }
            // With an unreadable entry in the page the places after it are not known.
            if dropped == 0 {
                for (index, item) in items.enumerated() { offsets.byChannel[item.id] = startIndex + index }
            }
        }
        return ChannelPage(items: items.map(SiloLiveTV.channel), totalRecordCount: list.position?.total, dropped: dropped)
    }

    func setFavorite(userID: String, channelID: String, isFavorite: Bool) async throws {
        try await client.send(SiloLiveTV.favoriteRequest(channelID: channelID, isFavorite: isFavorite))
    }

    // MARK: Guide

    func getPrograms(channelIDs: [String], userID: String, start: Date, end: Date) async throws -> [Program] {
        guard !channelIDs.isEmpty else { return [] }
        let wanted = Set(channelIDs)
        var answer = GuideAnswer()
        // The guide asks for days, row by row as the viewer scrolls. Anything shorter is the player
        // asking about its one channel.
        if end.timeIntervalSince(start) > 2 * SiloLiveTV.guideWindow, offsets.profile == client.profileID {
            let places = Set(wanted.compactMap { offsets.byChannel[$0] }.map { $0 / SiloLiveTV.blockRows })
            for place in places.sorted() {
                let block = try await guideBlock(place, start: start, end: end)
                answer.programs += block.programs
                answer.channels.formUnion(block.channels)
            }
        }
        // Without a known place, or the line-up moved since the places were read.
        let missing = wanted.subtracting(answer.channels)
        if !missing.isEmpty {
            answer.programs += try await guide(missing.map(SiloLiveTV.GuideRows.channel), start: start, end: end).programs
        }
        let programs = Self.unique(answer.programs.filter { wanted.contains($0.channelId ?? "") })
        guard channelIDs.count == 1, let channelID = channelIDs.first, end.timeIntervalSince(start) <= 2 * SiloLiveTV.guideWindow,
              let block = programs.first(where: { $0.isAiring(at: Date()) && SiloLiveTV.isBlock($0.id) }) else { return programs }
        return await naming(block, in: programs, channelID: channelID)
    }

    /// The guide does not name the programs inside a block, so the one on air is asked for by channel.
    private func naming(_ block: Program, in programs: [Program], channelID: String) async -> [Program] {
        guard let answer = try? await client.send(SiloLiveTV.onNowRequest(channelID: channelID), as: SiloTVOnNowDTO.self),
              let item = answer.items.values.first, let now = item.now else { return programs }
        let named = ([now] + (item.upcoming?.values ?? [])).compactMap { SiloLiveTV.program($0.program, channel: item.channel) }
        return Self.unique(programs.filter { $0.id != block.id } + named)
    }

    private struct GuideBlock: Hashable {
        let place: Int
        let start: Date
        let end: Date
    }

    /// The rows of one block share one read, also while it is still out: the list asks for each row
    /// on its own as it appears.
    private func guideBlock(_ place: Int, start: Date, end: Date) async throws -> GuideAnswer {
        let profile = client.profileID
        if blocks.profile != profile { blocks = ([:], profile) }
        blocks.reads = blocks.reads.filter { ContinuousClock.now - $0.value.at < Self.reuse }
        let key = GuideBlock(place: place, start: start, end: end)
        if let known = blocks.reads[key] { return try await known.read.value }
        let rows = SiloLiveTV.GuideRows.lineup(offset: place * SiloLiveTV.blockRows, limit: SiloLiveTV.blockRows)
        let read = Task { try await self.guide([rows], start: start, end: end) }
        blocks.reads[key] = (read, .now)
        do {
            return try await read.value
        } catch {
            if blocks.reads[key]?.read == read { blocks.reads[key] = nil }
            throw error
        }
    }

    private struct GuideAnswer: Sendable {
        var programs: [Program] = []
        var channels: Set<String> = []
    }

    private func guide(_ rows: [SiloLiveTV.GuideRows], start: Date, end: Date) async throws -> GuideAnswer {
        let reads = rows.flatMap { row in SiloLiveTV.windows(from: start, to: end).map { (row, $0.start, $0.end) } }
        let client = client
        return try await withThrowingTaskGroup(of: GuideAnswer.self) { group in
            var answer = GuideAnswer()
            var next = reads.makeIterator()
            func add() {
                guard let (row, from, to) = next.next() else { return }
                group.addTask { try await Self.read(row, start: from, end: to, client: client) }
            }
            for _ in 0..<4 { add() }
            while let part = try await group.next() {
                answer.programs += part.programs
                answer.channels.formUnion(part.channels)
                add()
            }
            return answer
        }
    }

    /// One window of some rows. Silo cuts an answer that gets too large, in channels or in time, and
    /// the rest is read until it is complete.
    private static func read(_ rows: SiloLiveTV.GuideRows, start: Date, end: Date, client: SiloClient) async throws -> GuideAnswer {
        var answer = GuideAnswer()
        var pending = [(rows: rows, start: start)]
        var requests = 0
        while let next = pending.popLast(), requests < 20 {
            requests += 1
            let page: SiloTVGuideDTO
            do {
                page = try await client.send(SiloLiveTV.guideRequest(rows: next.rows, start: next.start, end: end),
                                             as: SiloTVGuideDTO.self)
            } catch let problem as SiloProblem where problem.code == "not_found" {
                continue
            }
            for row in page.items.values {
                answer.channels.insert(row.channel.id)
                answer.programs += row.cells.values.compactMap { cell in
                    if let block = cell.block { return SiloLiveTV.program(block, channel: row.channel) }
                    return cell.program.flatMap { SiloLiveTV.program($0, channel: row.channel) }
                }
                if let reached = page.end, reached > next.start, end.timeIntervalSince(reached) >= 1 {
                    pending.append((.channel(row.channel.id), reached))
                }
            }
            let count = page.items.values.count + page.items.dropped
            if case .lineup(let offset, let limit) = next.rows, page.page?.hasMore == true, count > 0, count < limit {
                pending.append((.lineup(offset: offset + count, limit: limit - count), next.start))
            }
        }
        return answer
    }

    func getProgramIndex(userID: String, window: GuideProgramWindow, genres: String?,
                         category: GuideFilter.Category?, cap: Int) async throws -> [Program] {
        let names = Set((genres ?? "").split(separator: "|").map { $0.lowercased() })
        func admits(_ program: Program) -> Bool {
            if !names.isEmpty, !(program.genres ?? []).contains(where: { names.contains($0.lowercased()) }) { return false }
            return category.map { SiloLiveTV.matches(program, category: $0) } ?? true
        }
        var found: [Program] = []
        switch window {
        case .airing:
            let now = Date()
            found = try await readOnNow(upcoming: 0, kind: category.map(SiloLiveTV.kind), pages: .max) { programs in
                programs.filter { $0.isAiring(at: now) && admits($0) }.count >= cap
            }.filter { $0.isAiring(at: now) && admits($0) }
        case .range(let start, let end):
            // The guide route takes eight requests for two days of 50 channels, which a large
            // line-up cannot afford. This looks at what is on and the next five of each channel.
            found = try await slots(pages: Self.indexPages, reuse: Self.indexReuse).filter {
                ($0.endDate ?? .distantPast) > start && ($0.startDate ?? .distantFuture) < end && admits($0)
            }
        }
        return Array(Self.unique(found).prefix(max(cap, 0)))
    }

    /// Silo keeps 14 days and does not say how far its guide reaches; the guide keeps its own axis.
    func getGuideInfo() async throws -> GuideRange { GuideRange(startDate: nil, endDate: nil) }

    /// What is on and the next five programs of each channel, read once for all rows of the overview.
    func getRecommendedPrograms(userID: String, category: LiveProgramCategory, limit: Int) async throws -> [Program] {
        let now = Date()
        let found = try await overview()
            .filter { ($0.endDate ?? now) > now && SiloLiveTV.matches($0, category: category, now: now) }
            .sorted { ($0.startDate ?? .distantPast) < ($1.startDate ?? .distantPast) }
        return Array(found.prefix(max(limit, 0)))
    }

    private func overview() async throws -> [Program] {
        try await slots(pages: Self.overviewPages, reuse: Self.reuse)
    }

    /// What is on and the next five of each channel, in the first `pages` hundreds of the line-up.
    private func slots(pages: Int, reuse: Duration) async throws -> [Program] {
        let profile = client.profileID
        if onNow.profile != profile { onNow = ([:], profile) }
        if let known = onNow.reads[pages], ContinuousClock.now - known.at < reuse { return try await known.read.value }
        let read = Task { try await self.readOnNow(upcoming: 5, kind: nil, pages: pages) { _ in false } }
        onNow.reads[pages] = (read, .now)
        do {
            return try await read.value
        } catch {
            if onNow.reads[pages]?.read == read { onNow.reads[pages] = nil }
            throw error
        }
    }

    private func readOnNow(upcoming: Int, kind: String?, pages: Int,
                           isEnough: ([Program]) -> Bool) async throws -> [Program] {
        guard try await currentCapabilities(refresh: false)?.offersLive == true else { return [] }
        var programs: [Program] = []
        var cursor: String?
        var page = 0
        repeat {
            let answer: SiloTVOnNowDTO
            do {
                answer = try await client.send(SiloLiveTV.onNowRequest(cursor: cursor, upcoming: upcoming, kind: kind),
                                               as: SiloTVOnNowDTO.self)
            } catch let problem as SiloProblem where problem.code == "invalid_cursor" && page > 0 {
                // The line-up changed while it was read. What is here is still right.
                break
            }
            for item in answer.items.values {
                let slots = [item.now].compactMap { $0 } + (item.upcoming?.values ?? [])
                programs += slots.compactMap { SiloLiveTV.program($0.program, channel: item.channel) }
            }
            cursor = answer.page?.hasMore == true ? answer.page?.nextCursor : nil
            page += 1
        } while cursor != nil && page < pages && !isEnough(programs)
        return Self.unique(programs)
    }

    /// A program that crosses two windows comes with both.
    private static func unique(_ programs: [Program]) -> [Program] {
        var seen: Set<String> = []
        return programs.filter { seen.insert($0.id).inserted }
    }

    func programOverview(programID: String) async throws -> String? {
        if SiloLiveTV.isBlock(programID) { return nil }
        return try await client.send(SiloLiveTV.programRequest(id: programID), as: SiloTVProgramDTO.self).description
    }

    // MARK: Watching

    func openLive(_ request: PlaybackRequest, maxStreamingBitrate: Int, enableDirectPlay: Bool) async throws -> PlaybackOffer {
        guard let profile = client.profileBinding else { throw RouteOpenError.noRoute }
        let offered = try await currentCapabilities(refresh: false)
        let direct = enableDirectPlay && offered?.liveDirect == true
        do {
            return try await open(request.itemID, profile: profile, direct: direct, offered: offered)
        } catch let problem as SiloProblem {
            LogTap.shared.note("[Silo] tune refused (\(problem.status) \(problem.code ?? "?") \(problem.errorCode ?? ""))")
            throw LiveTuneRefused(message: SiloLiveTV.refusal(type: problem.code, code: problem.errorCode))
        }
    }

    private func open(_ channelID: String, profile: SiloProfileBinding, direct: Bool,
                      offered: SiloTVCapabilitiesDTO?) async throws -> PlaybackOffer {
        var session: SiloTVSessionDTO
        let sender = sessions.sender()
        do {
            session = try await start(channelID, profile: profile, direct: direct, offered: offered, refresh: false)
        } catch let problem as SiloProblem where problem.code == "installation_changed" {
            session = try await start(channelID, profile: profile, direct: direct, offered: offered, refresh: true)
        } catch let problem as SiloProblem where direct && problem.code == "validation_failed" {
            // A cluster in the middle of an update: the server that took the start does not know
            // `direct` yet.
            session = try await start(channelID, profile: profile, direct: false, offered: offered, refresh: false)
        }
        for link in [session.masterUrl, session.streamUrl] { Self.registerGrant(link) }
        // Before the wait, so a start that takes long stays alive and every failure below closes it.
        sessions.open(id: session.id, profile: profile, release: offered?.liveDirect == true,
                      interval: .seconds(max(session.heartbeatIntervalSeconds ?? 15, 5)), sender: sender)
        do {
            session = try await ready(session, profile: profile, offered: offered)
            return try offer(session, channelID: channelID)
        } catch {
            try? await sessions.close(id: session.id)
            throw error
        }
    }

    private func start(_ channelID: String, profile: SiloProfileBinding, direct: Bool, offered: SiloTVCapabilitiesDTO?,
                       refresh: Bool) async throws -> SiloTVSessionDTO {
        var capabilities = SiloTVStartBody.Capabilities()
        if offered?.liveHevc == true {
            capabilities.videoCodecs = ["hevc"]
            capabilities.dynamicRanges = ["hdr10", "hlg"]
        }
        if direct { capabilities.direct = SiloTVStartBody.Direct() }
        if capabilities.videoCodecs != nil || direct {
            capabilities.maxWidth = 3840
            capabilities.maxHeight = 2160
        }
        // A new player id per tune. Silo ends the other sessions of a player, and each multiview tile
        // is one of its own; this app closes what it leaves itself.
        let body = SiloTVStartBody(installationId: try await installation(refresh),
                                   playerInstanceId: UUID().uuidString.lowercased(),
                                   attemptId: UUID().uuidString.lowercased(), clientCapabilities: capabilities)
        return try await client.send(SiloLiveTV.startRequest(channelID: channelID, body, profile: profile),
                                     as: SiloTVSessionDTO.self)
    }

    private func ready(_ started: SiloTVSessionDTO, profile: SiloProfileBinding,
                       offered: SiloTVCapabilitiesDTO?) async throws -> SiloTVSessionDTO {
        var session = started
        let deadline = ContinuousClock.now + Self.startLimit
        let holds = offered?.liveQuickStart == true
        var failures = 0
        while session.state == "starting" {
            guard ContinuousClock.now < deadline else { throw SiloProblem(status: 503, code: "dependency_unavailable") }
            let asked = ContinuousClock.now
            do {
                session = try await client.send(SiloLiveTV.sessionRequest(id: started.id, waitSeconds: holds ? 10 : nil,
                                                                          profile: profile), as: SiloTVSessionDTO.self)
                failures = 0
            } catch let problem as SiloProblem where problem.status < 500 {
                throw problem
            } catch {
                failures += 1
                if ErrorText.isCancellation(error) || failures == 3 { throw error }
            }
            // A server of a cluster that did not take the start answers at once instead of holding.
            if session.state == "starting", ContinuousClock.now - asked < pollInterval {
                try await Task.sleep(for: pollInterval)
            }
        }
        guard session.state != "ended" else {
            LogTap.shared.note("[Silo] the channel ended while it opened (\(session.endReason ?? "?"))")
            throw SiloProblem(status: 503, code: session.refusal?.type ?? session.endReason,
                              errorCode: session.refusal?.code ?? session.endReason)
        }
        return session
    }

    private func offer(_ session: SiloTVSessionDTO, channelID: String) throws -> PlaybackOffer {
        let isDirect = session.delivery == "direct"
        guard let link = isDirect ? session.streamUrl : session.masterUrl, !link.isEmpty else {
            throw RouteOpenError.noRoute
        }
        Self.registerGrant(link)
        let method = SiloLiveTV.method(session)
        let reasons = (session.playback?.reasons?.values ?? []).compactMap(\.code)
        LogTap.shared.note("[Silo] live session ready, \(isDirect ? "the source's own stream" : "playlist, \(method.label)")"
                           + (reasons.isEmpty ? "" : " (\(reasons.joined(separator: ",")))"))
        let source = OfferedSource(
            version: MediaVersion(id: channelID, container: "mpegts", tracks: SiloLiveTV.tracks(session)),
            recipe: PlaybackRouteRecipe(method: method, payload: [
                (isDirect ? SiloLiveRecipeKey.stream : .master).rawValue: link,
            ]),
            transcodeDelivery: isDirect ? nil : .playlist,
            liveTuner: LiveTunerHandle(rawValue: session.id),
            liveRoute: LiveRouteFacts(needsVideoReencode: false, isRealReencode: method == .transcode,
                                      offersAudioReencode: false, diagnosticReasons: reasons.sorted(), path: .other,
                                      rewindLimit: session.timeshiftWindowSeconds.map { .seconds(max($0, 0)) }))
        return PlaybackOffer(sources: [source], session: PlaybackSessionHandle(rawValue: session.id))
    }

    /// The grant sits in the path (`/tv/live/s/<grant>/…`) and opens the stream to anyone.
    private static func registerGrant(_ link: String?) {
        guard let parts = link.flatMap({ URLComponents(string: $0) })?.path.split(separator: "/"),
              let marker = parts.firstIndex(of: "s"), parts.indices.contains(marker + 1) else { return }
        LogSecrets.register(String(parts[marker + 1]))
    }

    /// Silo says nothing about a channel's stream without opening it.
    func peekLive(_ request: PlaybackRequest, maxStreamingBitrate: Int) async throws -> PlaybackOffer {
        PlaybackOffer(sources: [], session: nil)
    }

    func closeLive(_ tuner: LiveTunerHandle) async throws { try await sessions.close(id: tuner.rawValue) }

    func endedForGood(_ tuner: LiveTunerHandle) async -> LiveTuneRefused? {
        guard let held = await sessions.state(tuner.rawValue) else { return nil }
        return SiloLiveTV.endedForGood(held.session, pausedFor: held.pausedFor)
    }

    /// Closing the session ends its conversion too.
    func stopTranscode(_ session: PlaybackSessionHandle) async throws {}

    /// A handle names one session of this app, so no other client can be on it.
    func streamsOnAir() async throws -> [OnAirStream] { [] }

    var liveOpenTimeout: Duration { Self.startLimit + .seconds(30) }

    func liveServerRoutes(for source: OfferedSource) -> LiveServerRoutes {
        func url(_ key: SiloLiveRecipeKey) -> URL? {
            source.recipe.payload[key.rawValue].flatMap { SiloPlaybackService.streamURL($0, base: client.verifiedBaseURL) }
        }
        return LiveServerRoutes(transcode: url(.master), tunerFile: url(.stream), staticStream: nil)
    }

    // MARK: Recordings

    func getRecordings(userID: String, isInProgress: Bool?) async throws -> [MediaItem] { [] }
    func getTimers() async throws -> [RecordingTimer] { [] }
    func getSeriesTimers() async throws -> [SeriesRecordingRule] { [] }
    func createTimer(programID: String) async throws { throw BackendFeatureUnavailable() }
    func cancelTimer(timerID: String) async throws { throw BackendFeatureUnavailable() }
    func createSeriesTimer(programID: String) async throws { throw BackendFeatureUnavailable() }
    func cancelSeriesTimer(timerID: String) async throws { throw BackendFeatureUnavailable() }
}

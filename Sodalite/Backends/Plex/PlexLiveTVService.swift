import Foundation

/// Live TV on a Plex Media Server, in the sequence Plex's own clients use: the EPG providers
/// (`/media/providers`), the DVRs and their enabled channel mappings (`/livetv/dvrs`), each
/// provider's channels, the provider's grid for the guide, then a tune and the universal transcoder
/// for the picture. Built against fakes only: the test server has no tuner and no Plex Pass.
///
/// A server without a DVR, and a profile the server refuses Live TV (a friend or a managed user
/// gets 403), answers an empty channel list, so the tab stays hidden and nothing else asks.
///
/// Only `openLive` tunes. Channels, guide and overview reads never do, and neither does `peekLive`.
@MainActor
final class PlexLiveTVService: LiveTVBackend {
    private let client: PlexClient
    /// The playback service's ledger: the live player reports through that service, so the tuned
    /// session has to be one it knows for its heartbeat to go out.
    private let ledger: PlexPlaybackLedger
    private let engineCapabilities: @MainActor () -> PlaybackCapabilities

    private struct Lineup {
        var channels: [Channel] = []
        var dvrByChannel: [String: String] = [:]
        /// A guide airing's `channelIdentifier` (a channel's key or identifier) to the channel's id.
        var channelByIdentifier: [String: String] = [:]
        var gridKeys: [String] = []
        var at: ContinuousClock.Instant = .now
        /// The profile it was read for: a managed user's line-up and guide differ from the owner's.
        var token: String?
        /// Every provider failed; nothing worth keeping.
        var providersFailed = false
    }

    private var lineup: Lineup?
    private var loadingLineup: (read: Task<Lineup, Error>, token: String?)?
    /// One grid read per window and profile, shared by everything that asks for it while it is fresh
    /// (the guide asks per channel batch, the overview per category).
    private var grids: [GridWindow: (read: Task<[PlexLiveGridDTO.Program], Error>, at: ContinuousClock.Instant, token: String?)] = [:]
    private let lineupReuse: Duration = .seconds(600)
    private let gridReuse: Duration = .seconds(60)

    private struct GridWindow: Hashable {
        let start: Int
        let end: Int
    }

    init(client: PlexClient, ledger: PlexPlaybackLedger,
         engineCapabilities: @escaping @MainActor () -> PlaybackCapabilities = { .aetherEngine() }) {
        self.client = client
        self.ledger = ledger
        self.engineCapabilities = engineCapabilities
    }

    // MARK: Channels

    /// Plex pages nothing here, so the whole line-up is read and paged on the device. The first page
    /// reads it again; later pages reuse it.
    func getChannels(userID: String, startIndex: Int, limit: Int, filter: GuideFilter) async throws -> ChannelPage {
        // Plex keeps channel favorites on plex.tv, which this app does not read, and lists no radio.
        if filter.favoritesOnly || filter.kind == .radio {
            return ChannelPage(items: [], totalRecordCount: 0)
        }
        let lineup = try await currentLineup(refresh: startIndex == 0)
        let start = min(max(startIndex, 0), lineup.channels.count)
        let end = min(start + max(limit, 0), lineup.channels.count)
        return ChannelPage(items: Array(lineup.channels[start..<end]), totalRecordCount: lineup.channels.count)
    }

    /// Whether something read under `token` still belongs to the profile the client stands for now
    /// (the same token or a renewal of it).
    private func isCurrentProfile(_ token: String?) -> Bool {
        guard let token else { return client.verifiedAccessToken == nil }
        return client.currentToken(sameProfileAs: token) != nil
    }

    private func currentLineup(refresh: Bool) async throws -> Lineup {
        if !refresh, let lineup, ContinuousClock.now - lineup.at < lineupReuse, isCurrentProfile(lineup.token) {
            return lineup
        }
        if let loadingLineup, isCurrentProfile(loadingLineup.token) { return try await loadingLineup.read.value }
        let token = client.verifiedAccessToken
        let load = Task { try await self.readLineup(token: token) }
        loadingLineup = (load, token)
        defer { if loadingLineup?.read == load { loadingLineup = nil } }
        let fresh = try await load.value
        if !fresh.providersFailed { lineup = fresh }
        return fresh
    }

    private func readLineup(token: String?) async throws -> Lineup {
        guard let dvrs = try await refusedIsEmpty({ try await self.client.send(PlexLiveTV.dvrsRequest, as: PlexDvrsDTO.self) }),
              !dvrs.dvrs.isEmpty else { return Lineup(token: token) }
        guard let providers = try await refusedIsEmpty({
            try await self.client.send(PlexLiveTV.providersRequest, as: PlexMediaProvidersDTO.self)
        }) else { return Lineup(token: token) }
        let epg = providers.providers.filter(\.isLiveTV)
        guard !epg.isEmpty else { return Lineup(token: token) }

        var lineup = Lineup(token: token)
        var answers: [String: [PlexLiveChannelsDTO.Channel]] = [:]
        var failed: Set<String> = []
        var gridKeys: [String] = []
        for dvr in dvrs.dvrs {
            guard let dvrKey = dvr.key else { continue }
            let enabled = dvr.enabledChannelKeys
            for provider in Self.providers(for: dvr, in: epg) {
                guard let identifier = provider.identifier, let grid = provider.gridKey,
                      !failed.contains(identifier) else { continue }
                if answers[identifier] == nil {
                    guard let read = try await channels(of: identifier) else {
                        failed.insert(identifier)
                        continue
                    }
                    answers[identifier] = read
                }
                if !gridKeys.contains(grid) { gridKeys.append(grid) }
                for dto in answers[identifier] ?? [] {
                    guard let channel = PlexLiveTV.channel(dto, serverID: nil),
                          enabled?.contains(channel.id) ?? true,
                          lineup.dvrByChannel[channel.id] == nil else { continue }
                    lineup.dvrByChannel[channel.id] = dvrKey
                    lineup.channels.append(channel)
                    lineup.channelByIdentifier[channel.id] = channel.id
                    if let other = dto.identifier, lineup.channelByIdentifier[other] == nil {
                        lineup.channelByIdentifier[other] = channel.id
                    }
                }
            }
        }
        lineup.providersFailed = !failed.isEmpty && answers.isEmpty
        lineup.channels.sort(by: Self.byNumber)
        lineup.gridKeys = gridKeys
        lineup.at = .now
        return lineup
    }

    /// A provider's channels, the way Plex Web asks: the cloud guide's own route first, then the
    /// provider's DVR line-up when that is empty or fails. nil when both fail, so one broken provider
    /// costs its own channels and the others still answer.
    private func channels(of identifier: String) async throws -> [PlexLiveChannelsDTO.Channel]? {
        if identifier.hasPrefix("tv.plex.providers.epg") {
            do {
                let cloud = try await client.send(PlexLiveTV.cloudChannelsRequest, as: PlexLiveChannelsDTO.self).channels
                if !cloud.isEmpty { return cloud }
            } catch {
                if error is CancellationError { throw error }
                LogTap.shared.note("[Plex] cloud channel list unavailable, asking the DVR line-up: \(error.localizedDescription)")
            }
        }
        do {
            return try await client.send(PlexLiveTV.channelsRequest(provider: identifier), as: PlexLiveChannelsDTO.self).channels
        } catch {
            if error is CancellationError { throw error }
            LogTap.shared.note("[Plex] channels of provider \(identifier) failed, skipped: \(error.localizedDescription)")
            return nil
        }
    }

    /// The providers whose identifier or grid names the DVR's lineup, else every EPG provider (the
    /// lineup URL rarely names the provider literally).
    private static func providers(for dvr: PlexDvrsDTO.Dvr, in epg: [PlexMediaProvidersDTO.Provider])
        -> [PlexMediaProvidersDTO.Provider] {
        guard let lineup = dvr.lineup, !lineup.isEmpty else { return epg }
        let named = epg.filter { $0.identifier == lineup || ($0.gridKey ?? "").contains(lineup) }
        return named.isEmpty ? epg : named
    }

    private static func byNumber(_ a: Channel, _ b: Channel) -> Bool {
        switch (a.channelNumber, b.channelNumber) {
        case let (x?, y?) where x != y:
            return x.compare(y, options: [.numeric]) == .orderedAscending
        case (.some, nil): return true
        case (nil, .some): return false
        default:
            return a.name.compare(b.name, options: [.caseInsensitive, .numeric]) == .orderedAscending
        }
    }

    /// A 403 (a friend, a managed user) or a 404 (a server without the Live TV routes) means no Live
    /// TV for this profile, which is an answer and not an error.
    private func refusedIsEmpty<T>(_ read: () async throws -> T) async throws -> T? {
        do {
            return try await read()
        } catch APIError.httpError(let status, _) where status == 403 || status == 404 {
            return nil
        }
    }

    // MARK: Guide

    func getPrograms(channelIDs: [String], userID: String, start: Date, end: Date) async throws -> [Program] {
        guard !channelIDs.isEmpty else { return [] }
        let wanted = Set(channelIDs)
        return try await programs(start: start, end: end).filter { wanted.contains($0.channelId ?? "") }
    }

    func getProgramIndex(userID: String, window: GuideProgramWindow, genres: String?,
                         category: GuideFilter.Category?, cap: Int) async throws -> [Program] {
        let start: Date, end: Date
        switch window {
        case .airing:
            // Rounded to the minute like the overview, so repeated asks share one read.
            start = Self.minute(Date())
            end = start.addingTimeInterval(60)
        case .range(let from, let to):
            start = from
            end = to
        }
        let names = Set((genres ?? "").split(separator: "|").map { $0.lowercased() })
        let found = try await programs(start: start, end: end).filter { program in
            if !names.isEmpty, !(program.genres ?? []).contains(where: { names.contains($0.lowercased()) }) { return false }
            if let category, !PlexLiveTV.matches(program, category: category) { return false }
            return true
        }
        return Array(found.prefix(max(cap, 0)))
    }

    /// Plex names no guide horizon; the guide keeps its own axis.
    func getGuideInfo() async throws -> GuideRange { GuideRange(startDate: nil, endDate: nil) }

    /// The overview's rows from the next six hours of the grid, the window Plex's own clients read.
    func getRecommendedPrograms(userID: String, category: LiveProgramCategory, limit: Int) async throws -> [Program] {
        let now = Date()
        // Rounded to the minute, so the six rows the overview asks at once share one read.
        let start = Self.minute(now)
        let found = try await programs(start: start, end: start.addingTimeInterval(6 * 3600))
            .filter { PlexLiveTV.matches($0, category: category, now: now) && ($0.endDate ?? now) > now }
            .sorted { ($0.startDate ?? .distantPast) < ($1.startDate ?? .distantPast) }
        return Array(found.prefix(max(limit, 0)))
    }

    private static func minute(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded(.down) * 60)
    }

    private func programs(start: Date, end: Date) async throws -> [Program] {
        let lineup = try await currentLineup(refresh: false)
        guard !lineup.gridKeys.isEmpty else { return [] }
        let raw = try await grid(start: start, end: end, keys: lineup.gridKeys, token: lineup.token)
        var seen: Set<String> = []
        return raw.flatMap { dto in
            PlexLiveTV.programs(dto, serverID: nil) { lineup.channelByIdentifier[$0] }
        }.filter { seen.insert($0.id).inserted }
    }

    private func grid(start: Date, end: Date, keys: [String], token: String?) async throws -> [PlexLiveGridDTO.Program] {
        let window = GridWindow(start: Int(start.timeIntervalSince1970), end: Int(end.timeIntervalSince1970))
        grids = grids.filter { ContinuousClock.now - $0.value.at < gridReuse && isCurrentProfile($0.value.token) }
        if let kept = grids[window] { return try await kept.read.value }
        let client = client
        let read = Task {
            var programs: [PlexLiveGridDTO.Program] = []
            for key in keys {
                programs += try await client.send(PlexLiveTV.gridRequest(key: key, start: start, end: end),
                                                  as: PlexLiveGridDTO.self).programs
            }
            return programs
        }
        grids[window] = (read, .now, token)
        do {
            return try await read.value
        } catch {
            grids[window] = nil
            throw error
        }
    }

    // MARK: Watching

    /// The tune, then the transcoder's decision for the tuned session. The offer carries the start
    /// playlist's query (no token) for `liveServerRoutes`, the tuner handle that stops the tune, and
    /// the tune's id as the session the heartbeat reports under. A failure after the tune stops it
    /// again, since the player gets no handle to stop it with.
    func openLive(_ request: PlaybackRequest, maxStreamingBitrate: Int, enableDirectPlay: Bool) async throws -> PlaybackOffer {
        let channel = request.itemID
        var dvr = try await currentLineup(refresh: false).dvrByChannel[channel]
        if dvr == nil { dvr = try await currentLineup(refresh: true).dvrByChannel[channel] }
        guard let dvr else { throw RouteOpenError.noRoute }

        do {
            _ = try await client.admittedBaseURL()
        } catch APIError.serverUnreachable {
            throw RouteOpenError.noRoute
        }
        guard let openToken = client.verifiedAccessToken else { throw RouteOpenError.noRoute }

        let tuneID = UUID().uuidString.lowercased()
        LogSecrets.register(tuneID)
        let data = try await client.sendData(PlexLiveTV.tuneRequest(dvr: dvr, channel: channel, tuneID: tuneID),
                                             profileToken: openToken)
        let answer: PlexContainer<PlexTuneDTO>? = try? await HTTPClient.decodeValue(from: data, using: PlexClient.decoder)
        let tune = answer?.mediaContainer
        if let tune, let refusal = tune.refusal {
            LogTap.shared.note("[Plex] tune refused (\(tune.status ?? 0)): \(refusal)")
            throw RouteOpenError.refused(message: refusal.isEmpty ? nil : refusal)
        }
        guard let metadata = tune?.metadata, let key = metadata.key, !key.isEmpty else {
            // The server answered, so a tuner may be held for a session this app cannot name by its
            // path. The stop names the tune id, which is all it was given.
            LogTap.shared.note("[Plex] tune answered without a readable session, keys: \(PlexLiveTV.answerKeys(data))")
            await stopUnreadTune(channel: channel, tuneID: tuneID, token: openToken)
            throw RouteOpenError.noRoute
        }
        let tuner = PlexLiveTunerHandle(ratingKey: metadata.ratingKey ?? channel, key: key, tuneID: tuneID)
        LogSecrets.register(key)

        do {
            return try await transcode(tuner, metadata: metadata, channel: channel, openToken: openToken)
        } catch {
            await stop(tuner, token: openToken)
            throw error
        }
    }

    private func transcode(_ tuner: PlexLiveTunerHandle, metadata: PlexTuneDTO.Metadata, channel: String,
                           openToken: String) async throws -> PlaybackOffer {
        // A switch to another profile while the tune was out makes this open stale.
        guard let token = client.currentToken(sameProfileAs: openToken) else { throw CancellationError() }
        let transcodeSession = UUID().uuidString.lowercased()
        LogSecrets.register(transcodeSession)
        var query = PlexTranscode.liveQuery(sessionPath: tuner.key, transcodeSession: transcodeSession,
                                            tuneID: tuner.tuneID)
        query.append(URLQueryItem(name: "X-Plex-Client-Profile-Extra",
                                  value: PlexTranscode.liveProfileExtra(from: engineCapabilities())))
        query.append(URLQueryItem(name: "X-Plex-Client-Identifier", value: client.deviceID))
        query.append(URLQueryItem(name: "X-Plex-Product", value: PlexClientHeaders.product))

        let decision = try await client.send(PlexTranscode.decisionRequest(query: query), as: PlexDecisionDTO.self,
                                             profileToken: token)
        if let refusal = decision.refusal {
            LogTap.shared.note("[Plex] live decision refused (\(decision.generalDecisionCode ?? decision.transcodeDecisionCode ?? 0)): \(refusal)")
            throw RouteOpenError.refused(message: refusal.isEmpty ? nil : refusal)
        }
        guard let current = client.currentToken(sameProfileAs: token) else { throw CancellationError() }

        let method = PlexTranscode.method(of: decision)
        ledger.open(PlexPlaybackLedger.Session(
            id: tuner.tuneID, itemID: channel, partKey: tuner.key, durationMs: metadata.duration, token: current,
            live: (ratingKey: tuner.ratingKey, key: tuner.key)))
        LogTap.shared.note("[Plex] tuned, transcoder: \(method.label)")

        let encoded = (HTTPClient.percentEncoded(query) ?? []).map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&")
        let recipe = PlaybackRouteRecipe(method: method, payload: [PlexLiveRecipeKey.startQuery.rawValue: encoded])
        let source = OfferedSource(
            version: MediaVersion(id: channel, container: "mpegts",
                                  tracks: PlexLiveTV.tracks(decision: decision, tune: metadata)),
            recipe: recipe,
            transcodeDelivery: .playlist,
            liveTuner: tuner.handle,
            liveRoute: LiveRouteFacts(needsVideoReencode: false, isRealReencode: method == .transcode,
                                      offersAudioReencode: false, diagnosticReasons: [], path: .other))
        return PlaybackOffer(sources: [source], session: PlaybackSessionHandle(rawValue: tuner.tuneID))
    }

    /// Plex cannot say how a channel plays without tuning it, so the answer names nothing and the
    /// player goes on to `openLive`.
    func peekLive(_ request: PlaybackRequest, maxStreamingBitrate: Int) async throws -> PlaybackOffer {
        PlaybackOffer(sources: [], session: nil)
    }

    /// The stopped timeline for the tune, unless the session's own stop report already said it. A
    /// handle a killed launch left behind is stopped under the token the client holds now.
    func closeLive(_ tuner: LiveTunerHandle) async throws {
        guard let parsed = PlexLiveTunerHandle(tuner) else { return }
        if let session = ledger.session(parsed.tuneID) {
            guard !session.stopped else { return }
            ledger.markStopped(parsed.tuneID)
            do {
                _ = try await ledger.sendReport(PlexLiveTV.stopRequest(parsed), session: parsed.tuneID, client: client)
            } catch {
                ledger.markStopFailed(parsed.tuneID)
                throw error
            }
        } else {
            try await client.send(PlexLiveTV.stopRequest(parsed))
        }
    }

    private func stopUnreadTune(channel: String, tuneID: String, token: String) async {
        do {
            try await client.reportSnapshot(token: token).send(PlexLiveTV.stopRequest(channel: channel, tuneID: tuneID))
        } catch {
            LogTap.shared.note("[Plex] stopping an unread tune failed: \(error.localizedDescription)")
        }
    }

    private func stop(_ tuner: PlexLiveTunerHandle, token: String) async {
        do {
            try await client.reportSnapshot(token: token).send(PlexLiveTV.stopRequest(tuner))
        } catch {
            LogTap.shared.note("[Plex] stopping a tune the open gave up on failed: \(error.localizedDescription)")
        }
    }

    /// Plex's clients send no transcoder stop for a tuned session: the stopped timeline ends the tune
    /// and the transcoder reading it with it (`closeLive`).
    func stopTranscode(_ session: PlaybackSessionHandle) async throws {}

    /// Every handle names one tune of this install, never the channel, so no other client can be on
    /// it and the leftover sweep may close each one.
    func streamsOnAir() async throws -> [OnAirStream] { [] }

    var liveOpenTimeout: Duration { .seconds(PlexLiveTV.tuneTimeout) }

    /// The start playlist on the proved address, with the token of the profile that tuned or its
    /// renewal. nil before the address proved itself, for a tune this service did not open, and
    /// after a switch to another profile: the transcoder's session belongs to the tuning profile.
    func liveServerRoutes(for source: OfferedSource) -> LiveServerRoutes {
        let token = source.liveTuner.flatMap(PlexLiveTunerHandle.init)
            .flatMap { ledger.session($0.tuneID)?.token }
            .flatMap { client.currentToken(sameProfileAs: $0) }
        let url = token.flatMap { token in source.recipe[plexLive: .startQuery].flatMap { startURL(query: $0, token: token) } }
        return LiveServerRoutes(transcode: url, tunerFile: nil, staticStream: nil)
    }

    private func startURL(query: String, token: String) -> URL? {
        guard let base = client.verifiedBaseURL,
              var parts = URLComponents(url: base, resolvingAgainstBaseURL: false),
              let encodedToken = HTTPClient.percentEncoded([URLQueryItem(name: "X-Plex-Token", value: token)])?.first
        else { return nil }
        let basePath = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        parts.path = basePath + PlexTranscode.startPath
        parts.percentEncodedQuery = query + "&X-Plex-Token=" + (encodedToken.value ?? "")
        return parts.url
    }

    // MARK: Favorites

    /// Plex keeps channel favorites on plex.tv per account, which this app does not write.
    func setFavorite(userID: String, channelID: String, isFavorite: Bool) async throws {
        throw BackendFeatureUnavailable()
    }

    // MARK: Recordings

    /// The rules, read once for everything that asks while it is fresh: the Recordings screen asks
    /// for timers, rules and recordings at once, and the timers need the rules to name a series.
    /// Dropped after every change made here.
    private var rules: (read: Task<[PlexSubscriptionDTO], Error>, at: ContinuousClock.Instant, token: String?)?
    private let rulesReuse: Duration = .seconds(5)

    /// Throws `BackendFeatureUnavailable` where the server records nothing for this profile.
    private func recordingRules() async throws -> [PlexSubscriptionDTO] {
        if let rules, ContinuousClock.now - rules.at < rulesReuse, isCurrentProfile(rules.token) {
            return try await rules.read.value
        }
        let client = client
        // Mapped inside the shared read, so a caller that joins it gets the same answer as the one
        // that started it.
        let read = Task {
            try await Self.planLimited { try await client.send(PlexLiveTV.rulesRequest, as: PlexSubscriptionsDTO.self).rules }
        }
        rules = (read, .now, client.verifiedAccessToken)
        do {
            return try await read.value
        } catch {
            if rules?.read == read { rules = nil }
            throw error
        }
    }

    /// The DVR routes answer 401 to an owner without Plex Pass (measured) and, the way the Live TV
    /// routes do, 403 to a friend or a managed user. Neither ends a sign-in; both mean this profile
    /// records nothing here, which the screens show as "not offered". A 404 is a server without the
    /// routes.
    private static func planLimited<T>(_ call: () async throws -> T) async throws -> T {
        do {
            return try await call()
        } catch APIError.httpError(let status, _) where status == 401 || status == 403 || status == 404 {
            throw BackendFeatureUnavailable()
        }
    }

    /// Finished recordings are plain library items. A rule records into its target section, and
    /// what it recorded carries its guid there (a series rule's episodes the show's guid). Plex adds
    /// a recording to the library when it is done, so nothing in the library is still recording.
    func getRecordings(userID: String, isInProgress: Bool?) async throws -> [MediaItem] {
        if isInProgress == true { return [] }
        let rules: [PlexSubscriptionDTO]
        do {
            rules = try await recordingRules()
        } catch is BackendFeatureUnavailable {
            return []
        }
        var seen: Set<String> = []
        var found: [MediaItem] = []
        for rule in rules {
            guard let request = PlexLiveTV.recordingsRequest(rule) else { continue }
            let items: [MediaItem]
            do {
                items = try await client.send(request, as: PlexMediaContainerDTO.self).metadata.map { $0.toMediaItem() }
            } catch APIError.httpError(let status, _) {
                // A section removed since the rule was made; the other rules still answer.
                LogTap.shared.note("[Plex] recordings of rule \(rule.key ?? "?") unreadable (\(status)), skipped")
                continue
            }
            for item in items where seen.insert(item.id).inserted { found.append(item) }
        }
        return found.sorted { ($0.added ?? .distantPast) > ($1.added ?? .distantPast) }
    }

    func getTimers() async throws -> [RecordingTimer] {
        let scheduled: PlexScheduledGrabsDTO
        do {
            scheduled = try await Self.planLimited {
                try await self.client.send(PlexLiveTV.scheduledRequest, as: PlexScheduledGrabsDTO.self)
            }
        } catch is BackendFeatureUnavailable {
            return []
        }
        // Which rules record a whole show; without the rules a grab names no series.
        let seriesRules = Set(((try? await recordingRules()) ?? []).filter(\.isSeries).compactMap(\.key))
        let channels = lineup.flatMap { isCurrentProfile($0.token) ? $0.channelByIdentifier : nil } ?? [:]
        return scheduled.operations.compactMap {
            PlexLiveTV.timer($0, seriesRuleIDs: seriesRules) { channels[$0] }
        }
    }

    func getSeriesTimers() async throws -> [SeriesRecordingRule] {
        do {
            return try await recordingRules().compactMap(PlexLiveTV.seriesRule)
        } catch is BackendFeatureUnavailable {
            return []
        }
    }

    func createTimer(programID: String) async throws { try await subscribe(programID, series: false) }

    func createSeriesTimer(programID: String) async throws { try await subscribe(programID, series: true) }

    /// The airing's template, then a rule from its entry for the airing alone or for the whole show.
    /// A movie's template has no show entry, so it offers no series.
    private func subscribe(_ programID: String, series: Bool) async throws {
        guard let program = PlexLiveProgramID(rawValue: programID) else { throw BackendFeatureUnavailable() }
        let template = try await Self.planLimited {
            try await self.client.send(PlexLiveTV.templateRequest(guid: program.guid), as: PlexSubscriptionTemplateDTO.self)
        }
        guard let entry = template.rules.first(where: { $0.isSeries == series }) else { throw BackendFeatureUnavailable() }
        defer { rules = nil }
        do {
            try await Self.planLimited { try await self.client.send(PlexLiveTV.createRequest(from: entry)) }
        } catch APIError.httpError(409, _) {
            // Already scheduled: what was asked for is in place.
        }
    }

    func cancelTimer(timerID: String) async throws {
        defer { rules = nil }
        try await Self.planLimited { try await self.goneIsDone(PlexLiveTV.cancelGrabRequest(id: timerID)) }
    }

    func cancelSeriesTimer(timerID: String) async throws {
        defer { rules = nil }
        try await Self.planLimited { try await self.goneIsDone(PlexLiveTV.deleteRuleRequest(id: timerID)) }
    }

    /// A 404 on a cancel is a grab or rule that is already gone, which is what was asked for.
    private func goneIsDone(_ request: PlexRequest) async throws {
        do {
            try await client.send(request)
        } catch APIError.httpError(404, _) {}
    }
}

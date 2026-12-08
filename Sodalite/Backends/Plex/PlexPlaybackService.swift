import Foundation

/// Plex playback. The offer is one detail read and opens nothing. A direct play is the part's own
/// file on the proved address, with the server token in its query the way the engine needs it; the
/// load's open adds a session identifier the reports carry (`PlexPlaybackReporter`). A file the
/// engine cannot open, or any quality rung, goes through the universal transcoder, which only the
/// load's open asks (`PlexTranscode`).
@MainActor
final class PlexPlaybackService: MediaPlaybackBackend {
    let client: PlexClient
    let ledger = PlexPlaybackLedger()
    let keepAlive: PlexTranscodeKeepAlive
    private let items: PlexItemService
    private let engineCapabilities: @MainActor () -> PlaybackCapabilities
    /// The last detail per item, so the markers and the scrub stills of the session the offer starts
    /// need no read of their own.
    private var details: [String: (detail: PlexMetadataDTO, at: ContinuousClock.Instant)] = [:]
    /// The parts with previews, per item, kept past the detail cache: the player asks for a tile
    /// URL for the whole session, long after the 10 minutes the detail is reused for. Bounded to
    /// the last 32 items.
    private struct Preview {
        let partID: Int
        let partKey: String?
        let interval: Duration
    }
    private var previews: [String: [Preview]] = [:]
    private var previewOrder: [String] = []
    private let detailReuse: Duration
    /// How long the server gets to attach a downloaded subtitle before the second look.
    private let subtitleRecheck: Duration

    init(client: PlexClient, items: PlexItemService,
         engineCapabilities: @escaping @MainActor () -> PlaybackCapabilities = { .aetherEngine() },
         keepAlive: PlexTranscodeKeepAlive? = nil, detailReuse: Duration = .seconds(600),
         subtitleRecheck: Duration = .seconds(2)) {
        self.detailReuse = detailReuse
        self.subtitleRecheck = subtitleRecheck
        self.client = client
        self.items = items
        self.engineCapabilities = engineCapabilities
        self.keepAlive = keepAlive ?? PlexTranscodeKeepAlive()
    }

    var baseURL: URL? { client.baseURL }

    /// The reporter for reports made now. Each report carries its session's own token, so the
    /// profile active when it is sent does not matter.
    func boundReporter() -> PlexPlaybackReporter {
        PlexPlaybackReporter(client: client, ledger: ledger, keepAlive: keepAlive)
    }

    // MARK: Offer and route

    /// The detail read alone (with its streams, chapters and markers). A track is never opened
    /// through `openRoute`, so its offer opens the ledger session its reports name: an identifier
    /// and the token of the profile asking, no request.
    func offer(_ request: PlaybackRequest) async throws -> PlaybackOffer {
        let askingToken = client.accessToken
        let detail = try await detail(request.itemID)
        // What the engine decodes, at the rung the request was asked at.
        var capabilities = engineCapabilities()
        if let asked = request.capabilities?.maxStreamingBitrate {
            capabilities.maxStreamingBitrate = min(capabilities.maxStreamingBitrate, asked)
        }
        var sources = PlexMediaMapping.sources(detail, capabilities: capabilities, requestedAudio: request.audioTrack)
        if let pinned = request.versionID {
            sources = sources.filter { $0.id == pinned }
        }
        guard request.purpose == .music else { return PlaybackOffer(sources: sources, session: nil) }
        return PlaybackOffer(sources: sources, session: try openMusicSession(sources.first, askedWith: askingToken))
    }

    /// nil without a source or a token; the reports then go nowhere, as for any session this backend
    /// did not open. An address that has to prove itself again (a network change during the read)
    /// also opens none, and the stream URL is nil then too, so the load says it could not start.
    /// A switch to another profile during the detail read makes the offer stale.
    private func openMusicSession(_ source: OfferedSource?, askedWith askingToken: String?) throws -> PlaybackSessionHandle? {
        guard let source, let itemID = source.recipe[plex: .itemID], let partKey = source.recipe[plex: .partKey],
              let askingToken else { return nil }
        guard client.verifiedAccessToken != nil else {
            LogTap.shared.note("[Plex] music offer: the address has to prove itself again, no session opened")
            return nil
        }
        guard let token = client.currentToken(sameProfileAs: askingToken) else { throw CancellationError() }
        let id = UUID().uuidString.lowercased()
        ledger.open(PlexPlaybackLedger.Session(
            id: id, itemID: itemID, partKey: partKey,
            durationMs: source.recipe[plex: .durationMs].flatMap(Int.init), token: token, isMusic: true))
        return PlaybackSessionHandle(rawValue: id)
    }

    /// `<verified base><Part.key>?X-Plex-Token=…&X-Plex-Client-Identifier=…`. nil before the address
    /// proved itself, and for a source that needs the transcoder: asking it starts an encode, so only
    /// the load's open does.
    func route(for source: OfferedSource) -> PlaybackRoute? {
        guard source.recipe.method == .directPlay, let key = source.recipe[plex: .partKey],
              let url = fileURL(path: key) else { return nil }
        return PlaybackRoute(url: url, method: .directPlay)
    }

    /// A direct play is the route the warm built plus a new session identifier, bound to the token
    /// this load runs under. A source the engine cannot open, or a quality rung, opens a transcoder
    /// session instead.
    func openRoute(for source: OfferedSource, options: RouteOpenOptions) async throws -> PlaybackRoute {
        guard let itemID = source.recipe[plex: .itemID], let partKey = source.recipe[plex: .partKey],
              let method = source.recipe.method else {
            throw RouteOpenError.noRoute
        }
        let cap = PlexTranscode.bitrateCapKbps(options.quality)
        guard method == .directPlay, cap == nil else {
            return try await openTranscode(itemID: itemID, partKey: partKey, source: source, options: options, cap: cap)
        }
        var route = self.route(for: source)
        if route == nil {
            try await awaitRouteProof()
            route = self.route(for: source)
        }
        guard let route, let token = client.verifiedAccessToken else { throw RouteOpenError.noRoute }
        let id = UUID().uuidString.lowercased()
        ledger.open(PlexPlaybackLedger.Session(
            id: id, itemID: itemID, partKey: partKey,
            durationMs: source.recipe[plex: .durationMs].flatMap(Int.init), token: token))
        return PlaybackRoute(url: route.url, method: .directPlay, session: PlaybackSessionHandle(rawValue: id))
    }

    /// The stream choice, the decision, then `start.m3u8` with the same parameters for the engine to
    /// play. One new session id per open: the transcoder, the reports, the pings and the stop all name
    /// it. A decision the server refuses ends the load with its words; nothing asks again.
    private func openTranscode(itemID: String, partKey: String, source: OfferedSource, options: RouteOpenOptions,
                               cap: Int?) async throws -> PlaybackRoute {
        // The profile this open plays for, read before the gate and sent only after it. A switch
        // while it waits makes the open stale, and the stream choice goes out under neither token.
        let openToken = client.accessToken
        // The decision waits at the gate like every request; an address that never proved itself
        // gets nothing, and the load has no route.
        let base: URL
        do {
            base = try await client.admittedBaseURL()
        } catch APIError.serverUnreachable {
            throw RouteOpenError.noRoute
        }
        guard let openToken else { throw RouteOpenError.noRoute }
        // A renewal of the same profile (a 401 refetch while this waited) carries on under the new
        // token; any other token is another profile, and the open is stale.
        guard var token = client.currentToken(sameProfileAs: openToken) else { throw CancellationError() }

        var choice = PlexTranscode.StreamChoice(source: source, options: options)
        if let partID = source.recipe[plex: .partID], choice.audioStreamID != nil || choice.subtitleStreamID != nil {
            do {
                token = try await persistStreamChoice(partID: partID, audioStreamID: choice.audioStreamID,
                                                      subtitleStreamID: choice.subtitleStreamID, profileToken: token)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // The transcoder would burn whatever the part had stored, which may be another
                // language the viewer cannot turn off.
                LogTap.shared.note("[Plex] stream choice not stored: \(error.localizedDescription)")
                if choice.subtitles == .burn { choice.subtitles = .none }
            }
            guard let renewed = client.currentToken(sameProfileAs: token) else { throw CancellationError() }
            token = renewed
        }

        let session = UUID().uuidString.lowercased()
        // The id rides in the playlist's query and its segment paths, which the engine logs.
        LogSecrets.register(session)
        var query = PlexTranscode.query(
            itemID: itemID,
            mediaIndex: source.recipe[plex: .mediaIndex].flatMap(Int.init) ?? 0,
            partIndex: source.recipe[plex: .partIndex].flatMap(Int.init) ?? 0,
            options: options, session: session, directStream: true, subtitles: choice.subtitles)
        query.append(URLQueryItem(name: "X-Plex-Client-Profile-Extra",
                                  value: PlexTranscode.profileExtra(from: engineCapabilities(), bitrateCapKbps: cap)))
        query.append(URLQueryItem(name: "X-Plex-Client-Identifier", value: client.deviceID))
        query.append(URLQueryItem(name: "X-Plex-Product", value: PlexClientHeaders.product))

        let decision: PlexDecisionDTO
        do {
            decision = try await client.send(PlexTranscode.decisionRequest(query: query), as: PlexDecisionDTO.self,
                                             profileToken: token)
        } catch APIError.httpError(let status, let data) {
            if let notice = notice(forRefusal: status, of: PlaybackRoute(url: base, method: .transcode)) {
                throw RouteOpenError.refused(message: notice)
            }
            throw APIError.httpError(statusCode: status, data: data)
        }
        if let refusal = decision.refusal {
            LogTap.shared.note("[Plex] transcode decision refused (\(decision.generalDecisionCode ?? decision.transcodeDecisionCode ?? 0)): \(refusal)")
            throw RouteOpenError.refused(message: refusal)
        }
        // The decision's own 401 may have renewed the token in place, so the session runs under the
        // one the client holds now, as the playlist URL does. A switch to another profile while the
        // decision was out leaves this open stale: its reports must not land in that profile.
        guard let current = client.currentToken(sameProfileAs: token) else { throw CancellationError() }
        guard let url = fileURL(path: PlexTranscode.startPath, query: query) else { throw RouteOpenError.noRoute }
        ledger.open(PlexPlaybackLedger.Session(
            id: session, itemID: itemID, partKey: partKey,
            durationMs: source.recipe[plex: .durationMs].flatMap(Int.init), token: current, isTranscode: true))
        let method = PlexTranscode.method(of: decision)
        LogTap.shared.note("[Plex] transcoder: \(method.label), offset \(Int(options.startPosition?.inSeconds ?? 0))s"
                           + (cap.map { ", cap \($0) kbit/s" } ?? "")
                           + ", audio \(choice.audioStreamID.map(String.init) ?? "stored"), subtitles \(choice.subtitles.rawValue)")
        // The playlist holds no subtitle track the app could address (a burn is in the picture), so
        // the app loads external files itself, as under a transcode.
        return PlaybackRoute(url: url, method: method, session: PlaybackSessionHandle(rawValue: session),
                             subtitlesAsSidecars: true, servesHLSPlaylist: true)
    }

    /// `PUT /library/parts/{partID}?audioStreamID=&subtitleStreamID=&allParts=1`, the viewer's tracks
    /// for this part. The transcoder reads them from here, never from its own request. The choice is
    /// per Plex user (measured: a friend's write leaves the owner's selection alone), 0 means none, and
    /// a nil id leaves that kind as stored. `token` pins the write to one profile; without it the
    /// write goes out under the live token.
    func persistStreamChoice(partID: String, audioStreamID: Int?, subtitleStreamID: Int?,
                             token: String? = nil) async throws {
        guard let request = PlexTranscode.streamChoiceRequest(partID: partID, audioStreamID: audioStreamID,
                                                              subtitleStreamID: subtitleStreamID) else { return }
        if let token {
            try await client.reportSnapshot(token: token).send(request)
        } else {
            try await client.send(request)
        }
    }

    /// The same write pinned to one profile. The pinned client asks for no refetch, so a 401 because
    /// that profile's token was renewed meanwhile goes out once more with the renewal. Answers the
    /// token the write went out under.
    private func persistStreamChoice(partID: String, audioStreamID: Int?, subtitleStreamID: Int?,
                                     profileToken token: String) async throws -> String {
        do {
            try await persistStreamChoice(partID: partID, audioStreamID: audioStreamID,
                                          subtitleStreamID: subtitleStreamID, token: token)
            return token
        } catch APIError.unauthorized {
            guard let renewed = client.currentToken(sameProfileAs: token), renewed != token else {
                throw APIError.unauthorized(message: nil)
            }
            try await persistStreamChoice(partID: partID, audioStreamID: audioStreamID,
                                          subtitleStreamID: subtitleStreamID, token: renewed)
            return renewed
        }
    }

    /// Plex answers a remote stream with 403 when neither the server's owner nor the viewer has Plex
    /// Pass (since 2026-09). On the server's own network a 403 is something else and stays an
    /// ordinary error. A transcode would be refused the same way, so nothing retries.
    func notice(forRefusal status: Int, of route: PlaybackRoute) -> String? {
        guard status == 403, !client.isLocal(route.url) else { return nil }
        LogTap.shared.note("[Plex] remote stream refused (403): Plex Pass or a Remote Watch Pass is needed")
        return PlayerNotice.plexPassNeededAwayFromHome
    }

    /// An embedded subtitle has no file of its own on Plex; under a transcode it is burned in (R21).
    var burnsInSubtitleWithoutSidecar: Bool { true }

    /// nil: Plex's `start.m3u8` starts an encode the moment it is fetched (measured on PMS 1.43.6),
    /// so the codec probe must not get one.
    func transcodeURL(for source: OfferedSource) -> URL? { nil }
    func transcodeURL(relativePath: String) -> URL? { nil }
    func awaitRouteProof() async throws { _ = try await client.admittedBaseURL() }

    /// A path on the proved address with the token and this install's id in the query, which is how
    /// a URL the engine or AVKit fetches carries its credentials.
    ///
    /// With `query`: those parameters exactly, encoded the way `HTTPClient` encodes a request (the
    /// transcoder's profile holds `( ) * '`), plus the token.
    private func fileURL(path: String, query: [URLQueryItem]? = nil) -> URL? {
        guard let base = client.verifiedBaseURL, let token = client.verifiedAccessToken,
              var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let pieces = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let bare = pieces[0].removingPercentEncoding ?? pieces[0]
        let basePath = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        parts.path = basePath + (bare.hasPrefix("/") ? bare : "/" + bare)
        if let query {
            parts.percentEncodedQueryItems = HTTPClient.percentEncoded(query + [URLQueryItem(name: "X-Plex-Token", value: token)])
            return parts.url
        }
        var items = pieces.count > 1 ? (URLComponents(string: "?" + pieces[1])?.queryItems ?? []) : []
        items.append(URLQueryItem(name: "X-Plex-Token", value: token))
        items.append(URLQueryItem(name: "X-Plex-Client-Identifier", value: client.deviceID))
        parts.queryItems = items
        return parts.url
    }

    // MARK: Reports

    func reportStart(_ event: PlaybackEvent) async throws { try await boundReporter().reportStart(event) }
    func reportProgress(_ event: PlaybackEvent) async throws { try await boundReporter().reportProgress(event) }
    func reportStop(_ event: PlaybackEvent) async throws { try await boundReporter().reportStop(event) }
    func stopTranscode(_ session: PlaybackSessionHandle) async throws { try await boundReporter().stopTranscode(session) }

    // MARK: The session's files

    /// The part of one version, for the scrub stills and a track, from the detail the offer read.
    func streamURL(itemID: String, versionID: String, container: String?, isStatic: Bool) -> URL? {
        guard let media = recentDetail(itemID)?.media.first(where: { $0.id == versionID }),
              let key = media.parts.first?.key else { return nil }
        return fileURL(path: key)
    }

    /// The track's part as it is, from the detail the offer read, like Jellyfin's static audio
    /// stream. Music never asks the transcoder.
    func audioStreamURL(itemID: String, versionID: String, container: String?) -> URL? {
        streamURL(itemID: itemID, versionID: versionID, container: container, isStatic: true)
    }

    /// An external subtitle as a file (`/library/streams/<id>.<ext>`, the server converts to the
    /// extension). Embedded ones play through the engine with the file; under a transcode PMS 1.43.6
    /// serves no file for them (`/library/streams/<id>` answers 501), so they are burned in.
    func subtitleURL(itemID: String, versionID: String, track: MediaTrack, format: String) -> URL? {
        guard track.isExternal == true, let id = PlexExternalSubtitleIndex.streamID(forIndex: track.index) else { return nil }
        let ext = format.isEmpty ? (track.codec ?? "srt") : format
        return fileURL(path: "/library/streams/\(id).\(ext)")
    }

    /// The preview at `tileIndex * interval` of the part the newest session plays, else the first
    /// version that has previews. The interval is the rendition's own (`PlexMediaMapping.previewStep`),
    /// kept with the part. nil without `indexes="sd"`, and before the address proved itself.
    func trickplayTileURL(itemID: String, width: Int, tileIndex: Int) -> URL? {
        guard tileIndex >= 0, let known = previews[itemID], !known.isEmpty else { return nil }
        let playing = ledger.newest(itemID: itemID)?.partKey
        let preview = known.first { $0.partKey == playing } ?? known[0]
        let step = PlexMediaMapping.milliseconds(preview.interval)
        return fileURL(path: "/library/parts/\(preview.partID)/indexes/sd/\(tileIndex * step)", query: [])
    }

    private func rememberPreviews(_ detail: PlexMetadataDTO) {
        let found = detail.media.compactMap { media -> Preview? in
            guard let part = media.parts.first, part.indexes?.lowercased() == "sd", let id = part.id,
                  let duration = part.duration ?? media.duration, duration > 0 else { return nil }
            return Preview(partID: id, partKey: part.key, interval: PlexMediaMapping.previewStep(durationMs: duration))
        }
        previewOrder.removeAll { $0 == detail.ratingKey }
        guard !found.isEmpty else { previews[detail.ratingKey] = nil; return }
        previews[detail.ratingKey] = found
        previewOrder.append(detail.ratingKey)
        while previewOrder.count > 32 { previews[previewOrder.removeFirst()] = nil }
    }

    /// The new stream only exists on a fresh session's plan, and the HLS master of a running
    /// transcode never lists it, so the player always reopens after a download (R19).
    var subtitleDownloadNeedsNewSession: Bool { true }

    func searchRemoteSubtitles(itemID: String, versionID: String, language: String) async throws -> [RemoteSubtitleCandidate] {
        let answer = try await client.send(PlexSubtitleSearch.searchRequest(itemID: itemID, language: language),
                                           as: PlexSubtitleSearchDTO.self)
        return PlexSubtitleSearch.candidates(answer)
    }

    /// The server fetches the file itself, so the PUT answers before the stream exists. The re-read
    /// always goes to the server (`detail` never answers from the cache), and one more follows after
    /// a short wait when the stream is not listed yet.
    func downloadRemoteSubtitle(itemID: String, versionID: String, candidate: RemoteSubtitleCandidate) async throws -> MediaTrack? {
        guard let request = PlexSubtitleSearch.downloadRequest(itemID: itemID, payload: candidate.downloadPayload) else {
            throw BackendFeatureUnavailable()
        }
        // The streams before the download, read now when the cached detail aged out: only a stream
        // not in it is the new one. A guess by language could take an older one while the server
        // is still attaching the file.
        let before = if let kept = recentDetail(itemID) { kept } else { try await detail(itemID) }
        let known = PlexSubtitleSearch.subtitleStreamIDs(in: before)
        try await client.send(request)
        for attempt in 0..<2 {
            if attempt > 0 { try await Task.sleep(for: subtitleRecheck) }
            let fresh = try await detail(itemID)
            if let track = PlexSubtitleSearch.newTrack(in: fresh, versionID: versionID, knownStreamIDs: known) {
                return track
            }
        }
        return nil
    }

    func deleteSubtitle(itemID: String, index: Int) async throws { throw BackendFeatureUnavailable() }

    // MARK: Markers

    /// From the detail the offer read when it is that recent, else one detail read. Without Plex
    /// Pass on the server there are none, and the answer is empty.
    func getEpisodeSegments(itemID: String) async throws -> SkipSegments {
        let detail = if let kept = recentDetail(itemID) { kept } else { try await self.detail(itemID) }
        return PlexMediaMapping.segments(detail.markers)
    }

    // MARK: Episodes

    func getSeasons(seriesID: String, userID: String) async throws -> [MediaItem] {
        try await items.getSeasons(seriesID: seriesID, userID: userID).items
    }

    func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> [MediaItem] {
        try await items.getEpisodes(seriesID: seriesID, seasonID: seasonID, userID: userID).items
    }

    // MARK: Detail

    private func detail(_ itemID: String) async throws -> PlexMetadataDTO {
        guard let detail = try await client.send(PlexQueryEncoding.detailRequest(id: itemID), as: PlexMediaContainerDTO.self)
            .metadata.first else { throw APIError.httpError(statusCode: 404, data: nil) }
        details = details.filter { ContinuousClock.now - $0.value.at < detailReuse }
        details[itemID] = (detail, .now)
        rememberPreviews(detail)
        return detail
    }

    private func recentDetail(_ itemID: String) -> PlexMetadataDTO? {
        guard let kept = details[itemID], ContinuousClock.now - kept.at < detailReuse else { return nil }
        return kept.detail
    }
}

import Foundation

/// Silo's playback routes. Every one is profile scoped and declares no query beyond what is named.
nonisolated enum SiloPlaybackEncoding {
    static func watchRequest(itemID: String) -> SiloRequest {
        SiloRequest("watch/\(itemID)", scope: .profile)
    }

    static func capabilitiesRequest() -> SiloRequest {
        SiloRequest("playback/capabilities", scope: .profile)
    }

    /// The body cap is 256 KiB; the start is a few KiB. 45 s is the wait Silo's own player gives one
    /// start, long enough for a transcode node to hand out its first manifest.
    static func startRequest(_ body: SiloStartBody, profile: SiloProfileBinding) -> SiloRequest {
        bound(SiloRequest(.post, "playback/start", body: body, scope: .profile, timeout: 45), profile)
    }

    static func progressRequest(sessionID: String, _ body: SiloProgressBody, profile: SiloProfileBinding) -> SiloRequest {
        bound(SiloRequest(.post, "playback/\(sessionID)/progress", body: body, scope: .profile), profile)
    }

    /// 90 s like Jellyfin's stop: the position write has to survive a slow origin.
    static func stopRequest(sessionID: String, _ body: SiloStopBody, profile: SiloProfileBinding) -> SiloRequest {
        bound(SiloRequest(.delete, "playback/\(sessionID)", body: body, scope: .profile, timeout: 90), profile)
    }

    static func trickplayRequest(itemID: String, fileID: String) -> SiloRequest {
        SiloRequest("watch/\(itemID)/trickplay", query: [URLQueryItem(name: "file_id", value: fileID)], scope: .profile)
    }

    static func markersRequest(itemID: String) -> SiloRequest {
        SiloRequest("markers/items/\(itemID)", scope: .profile)
    }

    private static func bound(_ request: SiloRequest, _ profile: SiloProfileBinding) -> SiloRequest {
        var request = request
        request.profile = profile
        return request
    }
}

/// The recipe of a Silo source: which file of which item. The stream itself exists only once a
/// session opens.
nonisolated enum SiloRecipeKey: String {
    case itemID, fileID
}

extension PlaybackRouteRecipe {
    nonisolated static func silo(itemID: String, fileID: String) -> PlaybackRouteRecipe {
        PlaybackRouteRecipe(method: .directPlay, payload: [SiloRecipeKey.itemID.rawValue: itemID,
                                                           SiloRecipeKey.fileID.rawValue: fileID])
    }

    nonisolated subscript(silo key: SiloRecipeKey) -> String? { payload[key.rawValue] }
}

/// A Silo start that planned nothing playable (`adaptation_unavailable` and the other terminals).
/// Its text is the server's, which names the reason.
nonisolated struct SiloPlaybackRefused: LocalizedError, Sendable, Equatable {
    let reason: String?
    let message: String?

    var errorDescription: String? { message }
}

/// The watch answers and seek-preview manifests the offer and the detail read, per profile: what a
/// watch answer holds (the resume point, the last played file) is the profile's.
@MainActor
final class SiloWatchStore {
    let client: SiloClient
    private var watches: [String: (watch: SiloWatchDTO, at: ContinuousClock.Instant)] = [:]
    private var manifests: [String: [String: SiloTrickplayDTO]] = [:]
    private var refreshing: Set<String> = []

    /// A watch answer the offer read stands in for the markers and previews of the session it
    /// started, which follows within seconds; past this it is read again.
    static let reuseWindow: Duration = .seconds(600)

    init(client: SiloClient) {
        self.client = client
    }

    private func key(_ itemID: String) -> String { "\(client.profileID ?? ""):\(itemID)" }

    func watch(itemID: String) async throws -> SiloWatchDTO {
        let watch = try await client.send(SiloPlaybackEncoding.watchRequest(itemID: itemID), as: SiloWatchDTO.self)
        watches[key(itemID)] = (watch, .now)
        return watch
    }

    func recentWatch(itemID: String) -> SiloWatchDTO? {
        guard let kept = watches[key(itemID)], ContinuousClock.now - kept.at < Self.reuseWindow else { return nil }
        return kept.watch
    }

    /// The manifests of every version that has previews. A version whose read fails has none.
    func manifests(itemID: String, watch: SiloWatchDTO) async -> [String: SiloTrickplayDTO] {
        let files = (watch.versions?.values ?? []).filter { $0.trickplayAvailable == true }.map(\.fileId.value)
        let client = client
        let found = await withTaskGroup(of: (String, SiloTrickplayDTO?).self) { group in
            for file in files {
                group.addTask {
                    (file, try? await client.send(SiloPlaybackEncoding.trickplayRequest(itemID: itemID, fileID: file),
                                                  as: SiloTrickplayDTO.self))
                }
            }
            var found: [String: SiloTrickplayDTO] = [:]
            for await (file, manifest) in group { found[file] = manifest }
            return found
        }
        manifests[key(itemID)] = found
        return found
    }

    /// The manifest the player cuts tiles from: the file playing now when it has one at this width.
    /// One whose links expired is read again in the background and answers nothing meanwhile; the
    /// tile store asks again on the next scrub.
    func manifest(itemID: String, width: Int, preferredFile: String?) -> SiloTrickplayDTO? {
        let all = manifests[key(itemID)] ?? [:]
        let atWidth = all.filter { $0.value.thumbnailWidth == width }
        guard let (file, manifest) = preferredFile.flatMap({ file in atWidth[file].map { (file, $0) } })
            ?? atWidth.first.map({ ($0.key, $0.value) }) else { return nil }
        if let expiry = manifest.expiresAt.flatMap(ISODateParser.parse), expiry <= Date() {
            refresh(itemID: itemID, fileID: file)
            return nil
        }
        return manifest
    }

    private func refresh(itemID: String, fileID: String) {
        let key = key(itemID)
        guard refreshing.insert(key + ":" + fileID).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            defer { self.refreshing.remove(key + ":" + fileID) }
            if let fresh = try? await self.client.send(SiloPlaybackEncoding.trickplayRequest(itemID: itemID, fileID: fileID),
                                                       as: SiloTrickplayDTO.self) {
                self.manifests[key, default: [:]][fileID] = fresh
            }
        }
    }
}

/// Silo playback over protocol v3. The offer is the watch read and opens nothing; the load's
/// `openRoute` starts the session (`POST playback/start`), and the session's plan names the stream,
/// its sidecars and its stream token. Reports go through `SiloPlaybackReporter`.
@MainActor
final class SiloPlaybackService: MediaPlaybackBackend {
    let client: SiloClient
    let watchStore: SiloWatchStore
    let ledger = SiloPlaybackLedger()
    let liveSessions: SiloLiveSessions
    private let engineCapabilities: @MainActor () -> PlaybackCapabilities
    private var installationID: String?

    init(client: SiloClient, watchStore: SiloWatchStore,
         engineCapabilities: @escaping @MainActor () -> PlaybackCapabilities = { .aetherEngine() }) {
        self.client = client
        self.watchStore = watchStore
        self.liveSessions = SiloLiveSessions(client: client)
        self.engineCapabilities = engineCapabilities
    }

    var baseURL: URL? { client.baseURL }

    /// The reporter for reports made now, bound to the profile, address and account token that are
    /// active now.
    func boundReporter() -> SiloPlaybackReporter {
        SiloPlaybackReporter(client: client.reportSnapshot(), ledger: ledger, liveSessions: liveSessions,
                             profileID: client.profileID)
    }

    // MARK: Offer and route

    /// The watch read alone. No session opens here: the launcher's prefetch and the next-episode
    /// warm ask for offers, and a Silo session is a stream slot and maybe a transcode.
    func offer(_ request: PlaybackRequest) async throws -> PlaybackOffer {
        let watch = try await watchStore.watch(itemID: request.itemID)
        var versions = SiloMediaMapping.versions(watch)
        if let pinned = request.versionID {
            versions = versions.filter { $0.id == pinned }
        }
        // The stored subtitles (downloaded, uploaded) are rows of their own that the watch answer does
        // not list, so the menu gets them from the file's stored list.
        for position in versions.indices {
            let stored = await storedSubtitleTracks(fileID: versions[position].id)
            if !stored.isEmpty { versions[position] = versions[position].replacingTracks((versions[position].tracks ?? []) + stored) }
        }
        let sources = versions.map { version in
            OfferedSource(version: version, recipe: .silo(itemID: request.itemID, fileID: version.id),
                          requestedAudioTrack: request.versionID == nil ? nil : request.audioTrack)
        }
        return PlaybackOffer(sources: sources, session: nil)
    }

    /// Silo builds no stream before a session exists, so there is nothing to warm.
    func route(for source: OfferedSource) -> PlaybackRoute? { nil }

    func openRoute(for source: OfferedSource, options: RouteOpenOptions) async throws -> PlaybackRoute {
        guard let itemID = source.recipe[silo: .itemID], let fileID = source.recipe[silo: .fileID],
              let profile = client.profileBinding else { throw RouteOpenError.noRoute }
        let subtitleTrackID = options.subtitleTrack.flatMap { index in
            ledger.newest(fileID: fileID)?.subtitles.first { $0.streamIndex == index }?.trackId
        }
        let decision: SiloDecisionDTO
        var installation = try await currentInstallation(refresh: false)
        do {
            decision = try await start(fileID: fileID, profile: profile, installation: installation,
                                       options: options, subtitleTrackID: subtitleTrackID)
        } catch let problem as SiloProblem where problem.status == 409 && problem.code == "installation_changed" {
            // The server was reinstalled or restored under the kept answer. A new attempt, since the
            // old id is bound to the refused body.
            installation = try await currentInstallation(refresh: true)
            decision = try await start(fileID: fileID, profile: profile, installation: installation,
                                       options: options, subtitleTrackID: subtitleTrackID)
        }

        guard decision.outcome == "playable", let plan = decision.playbackPlan,
              let sessionID = decision.sessionId ?? plan.sessionId, let stream = plan.stream else {
            let terminal = decision.terminal
            LogTap.shared.note("[Silo] start refused: \(terminal?.reason ?? decision.outcome ?? "no plan")")
            throw SiloPlaybackRefused(reason: terminal?.reason, message: terminal?.message)
        }
        let session = SiloPlaybackLedger.Session(
            id: sessionID, itemID: itemID, fileID: fileID, installationID: installation, profile: profile,
            stopID: UUID().uuidString.lowercased(), streamToken: Self.streamToken(in: stream.url),
            delivery: plan.delivery, streamPath: stream.url, subtitles: plan.subtitle?.inventory?.values ?? [])
        ledger.open(session)
        let handle = PlaybackSessionHandle(rawValue: sessionID)

        guard let url = resolveStream(stream.url) else {
            // The address lost its proof between the start and now, or the link is no http address.
            // The session is no use to anyone.
            LogTap.shared.note("[Silo] plan \(plan.delivery ?? "?") has no usable stream address")
            try? await boundReporter().stopTranscode(handle)
            throw RouteOpenError.noRoute
        }
        let method = SiloMediaMapping.playMethod(delivery: plan.delivery)
        let timeline = SiloMediaMapping.timeline(plan)
        var line = "[Silo] plan \(plan.delivery ?? "?") (\(plan.decisionReason ?? "?"))"
        if let timeline {
            line += ", stream from \(timeline.origin.inSeconds)s" + (timeline.isGrowing ? ", growing" : "")
        }
        LogTap.shared.note(line)
        return PlaybackRoute(url: url, method: method, session: handle, timeline: timeline,
                             subtitlesAsSidecars: SiloMediaMapping.servesSubtitlesAsSidecars(delivery: plan.delivery))
    }

    private func start(fileID: String, profile: SiloProfileBinding, installation: String,
                       options: RouteOpenOptions, subtitleTrackID: String?) async throws -> SiloDecisionDTO {
        let body = SiloStartBody(installationID: installation, fileID: fileID, profileID: profile.id,
                                 attemptID: UUID().uuidString.lowercased(), options: options,
                                 subtitleTrackID: subtitleTrackID, capabilities: engineCapabilities())
        return try await client.send(SiloPlaybackEncoding.startRequest(body, profile: profile), as: SiloDecisionDTO.self)
    }

    /// `installation_id` from `playback/capabilities`, read once per client. The shared URL cache
    /// revalidates the answer by its ETag.
    func currentInstallation(refresh: Bool) async throws -> String {
        if !refresh, let installationID { return installationID }
        let answer = try await client.send(SiloPlaybackEncoding.capabilitiesRequest(), as: SiloPlaybackCapabilitiesDTO.self)
        guard let id = answer.installationId, answer.allowed != false else {
            throw SiloPlaybackRefused(reason: answer.state, message: nil)
        }
        installationID = id
        return id
    }

    private func resolveStream(_ link: String) -> URL? {
        Self.streamURL(link, base: client.verifiedBaseURL)
    }

    /// Media the server points at. Silo writes a relative link for what it serves itself and an
    /// absolute one for a proxy node (`MODE=proxy`), which has an address of its own. The token in
    /// that link opens this one playback (its sidecars on the server too) and no account, and the
    /// verified server named the address, so the link is followed as written (Sodalite#298). That
    /// includes a node an admin registered over plain http next to an https server.
    static func streamURL(_ link: String, base: URL?) -> URL? {
        guard let url = URL(string: link), let base else { return nil }
        guard let scheme = url.scheme?.lowercased() else { return SiloArtworkResolver.anchor(url, on: base) }
        guard scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        if scheme == "http", base.scheme?.lowercased() == "https" {
            LogTap.shared.note("[Silo] the server is https, its media address is plain http")
        }
        return url
    }

    /// Any other link of the plan, anchored on the verified address. Silo keeps these relative even
    /// next to a proxy, and `sidecarURL` adds the stream token to them, so an absolute one goes only
    /// where the verified address is (same scheme, host and port).
    private func resolve(_ link: String) -> URL? {
        guard let url = URL(string: link), let base = client.verifiedBaseURL else { return nil }
        guard url.scheme != nil else { return SiloArtworkResolver.anchor(url, on: base) }
        return Self.sameOrigin(url, base) ? url : nil
    }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        func port(_ url: URL) -> Int? { url.port ?? (url.scheme == "https" ? 443 : url.scheme == "http" ? 80 : nil) }
        return a.scheme?.lowercased() == b.scheme?.lowercased() && a.host?.lowercased() == b.host?.lowercased()
            && port(a) == port(b)
    }

    /// The stream token of a plan's link. A direct stream carries it as `?st=`; HLS
    /// (`/st/<token>/master.m3u8`) and proxy links (`/stream/direct/<token>`) carry it in the path.
    static func streamToken(in link: String) -> String? {
        guard let parts = URLComponents(string: link) else { return nil }
        if let token = parts.queryItems?.first(where: { $0.name == "st" })?.value { return token }
        return parts.path.split(separator: "/").map(String.init).first {
            $0.hasPrefix("eyJ") && $0.split(separator: ".", omittingEmptySubsequences: false).count == 3
        }
    }

    func transcodeURL(for source: OfferedSource) -> URL? { nil }
    func transcodeURL(relativePath: String) -> URL? { nil }
    func awaitRouteProof() async throws { _ = try await client.admittedBaseURL() }

    // MARK: Reports

    func reportStart(_ event: PlaybackEvent) async throws {}
    func reportProgress(_ event: PlaybackEvent) async throws { try await boundReporter().reportProgress(event) }
    func reportStop(_ event: PlaybackEvent) async throws { try await boundReporter().reportStop(event) }
    func stopTranscode(_ session: PlaybackSessionHandle) async throws { try await boundReporter().stopTranscode(session) }

    // MARK: The session's files

    /// The original file of a direct-play session, which the scrub stills read over a second
    /// connection with the same stream token. nil for a packaged stream, which has no such file.
    func streamURL(itemID: String, versionID: String, container: String?, isStatic: Bool) -> URL? {
        guard let session = ledger.newest(fileID: versionID), session.delivery == "original_http" else { return nil }
        return resolveStream(session.streamPath)
    }

    func audioStreamURL(itemID: String, versionID: String, container: String?) -> URL? { nil }

    /// The sidecar from the newest session's plan. Silo publishes it without `st`, and answers 401
    /// to it that way (measured); the plan's stream token authorizes it.
    func subtitleURL(itemID: String, versionID: String, track: MediaTrack, format: String) -> URL? {
        guard let session = ledger.newest(fileID: versionID) else { return nil }
        let sidecars = session.subtitles.filter { $0.url != nil && $0.delivery != "burn_in_only" }
        // A stored subtitle names its row by id, so two of one language and codec stay apart.
        if let storedID = SiloStoredSubtitleIndex.storedID(forIndex: track.index) {
            return sidecars.first { $0.storedSubtitleId?.value == storedID }.flatMap { sidecarURL($0, session: session) }
        }
        let row = sidecars.first { $0.streamIndex == track.index }
            ?? (track.isExternal == true
                ? sidecars.first { $0.streamIndex == nil && $0.language == track.language && $0.codec == track.codec }
                : nil)
        return row.flatMap { sidecarURL($0, session: session) }
    }

    private func sidecarURL(_ row: SiloSubtitleInventoryDTO, session: SiloPlaybackLedger.Session) -> URL? {
        guard let link = row.url, let url = resolve(link),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var query = parts.queryItems ?? []
        if let token = session.streamToken, !query.contains(where: { $0.name == "st" }) {
            query.append(URLQueryItem(name: "st", value: token))
        }
        parts.queryItems = query
        return parts.url
    }

    func trickplayTileURL(itemID: String, width: Int, tileIndex: Int) -> URL? {
        let file = ledger.newest(itemID: itemID)?.fileID
        guard let manifest = watchStore.manifest(itemID: itemID, width: width, preferredFile: file),
              let sheet = manifest.sheets?.values.first(where: { $0.index == tileIndex }),
              let ref = SiloArtworkResolver.ref(sheet.url) else { return nil }
        return SiloArtworkResolver.resolve(ref, base: client.verifiedBaseURL)
    }

    // MARK: Markers

    /// The markers of the file the newest session plays, from the watch answer the offer read when
    /// it is that recent, otherwise from the marker route (one small read).
    func getEpisodeSegments(itemID: String) async throws -> SkipSegments {
        if let watch = watchStore.recentWatch(itemID: itemID) {
            let file = ledger.newest(itemID: itemID)?.fileID
            let versions = watch.versions?.values ?? []
            if let version = versions.first(where: { $0.fileId.value == file }) ?? versions.first {
                return SiloMediaMapping.segments(version.markerSegments?.values ?? [])
            }
        }
        let markers = try await client.send(SiloPlaybackEncoding.markersRequest(itemID: itemID), as: SiloFileMarkersDTO.self)
        return SiloMediaMapping.segments(markers.markerSegments?.values ?? [])
    }

    // MARK: Episodes

    func getSeasons(seriesID: String, userID: String) async throws -> [MediaItem] {
        try await client.send(SiloQueryEncoding.seasonsRequest(seriesID: seriesID), as: SiloSeasonCollectionDTO.self)
            .items.map { $0.toMediaItem(seriesID: seriesID, seriesName: nil) }
    }

    func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> [MediaItem] {
        try await client.send(SiloQueryEncoding.episodesRequest(seasonID: seasonID), as: SiloEpisodeCollectionDTO.self)
            .items.map { $0.toMediaItem(seriesID: seriesID, seasonID: seasonID) }
    }
}

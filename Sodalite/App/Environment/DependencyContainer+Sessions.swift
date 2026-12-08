import Foundation

extension DependencyContainer {
    /// Recomputes who takes part in a combined Home. Cheap when nothing changed: the registry keeps
    /// its sessions and its revision (Sodalite#85).
    func refreshSessionRegistry() {
        let server = activeServer
        let userID = activeUserID
        let scope = server.flatMap { server in userID.map { ProfileKey(serverID: server.id, userID: $0).storageScope } }
        let candidates = ParticipantPlanner.plan(
            servers: listKnownServers(),
            activeServerID: server?.id,
            enabled: scope.map { combinedServers.isEnabled(scope: $0) } ?? false,
            excluded: scope.map { combinedServers.excludedServerIDs(scope: $0) } ?? [],
            lastActivated: serverActivation.all(),
            credential: { secondaryCredential(serverID: $0) }
        )
        sessionRegistry.apply(
            active: server.flatMap { server in userID.map { (server, $0) } },
            secondaries: candidates,
            baseURL: { preferredURL(for: $0) }
        )
        // A secondary built just now holds its token until a pass has probed it (audit NET-201).
        if sessionRegistry.participants.contains(where: { !$0.isActive && $0.connection.routeGate?.isSettled == false }) {
            scheduleRouteResolve()
        }
        // Also when nothing changed: a logout cleared the slot, and the registry only reports change.
        SharedSessionMirror.writeParticipants(sessionRegistry.shelfParticipants)
        downloadManager?.serversChanged()
        Task { [sessionRegistry] in
            for session in sessionRegistry.participants { await session.loadUserIfNeeded() }
        }
    }

    /// Points each secondary at whichever of its addresses answers, as `resolveJellyfinRoute` does
    /// for the active one, all at once: each one waits on its own slowest slot only.
    func resolveSecondaryRoutes(generation: UInt64) async {
        let secondaries = sessionRegistry.participants.filter { !$0.isActive && $0.server != nil }
        await withTaskGroup(of: Void.self) { group in
            for session in secondaries {
                group.addTask { await self.resolveSecondaryRoute(session, generation: generation) }
            }
        }
        guard isCurrentRoutePass(generation) else { return }
        // A secondary whose address just proved itself can join the Top Shelf (Sodalite#218).
        SharedSessionMirror.writeParticipants(sessionRegistry.shelfParticipants)
        downloadManager?.serversChanged()
    }

    private func resolveSecondaryRoute(_ session: ServerSession, generation: UInt64) async {
        guard let server = session.server else { return }
        let gate = session.connection.routeGate
        let epoch = gate?.epoch ?? 0
        guard let resolved = await resolveRoute(
            for: server,
            probe: verifyingProbe(serverID: server.id, backend: server.backend, gate: gate, epoch: epoch)
        ) else {
            gate?.settle(epoch: epoch)
            return
        }
        guard isCurrentRoutePass(generation) else { return }
        serverRouteStore.setLastRoute(resolved.route, serverID: server.id)
        if resolved.isReachable, server.backend == .plex { notePlexWinner(resolved, serverID: server.id) }
        sessionRegistry.updateRoute(resolved.url, for: session)
        await proveIfStillUnproved(resolved.url, serverID: server.id, backend: server.backend, gate: gate, epoch: epoch)
        guard isCurrentRoutePass(generation) else { return }
        gate?.settle(epoch: epoch)
        await session.loadUserIfNeeded()
    }
}

extension DependencyContainer {
    /// Home's sources, active first. The active one uses the caller's user id, which is what
    /// `AppState.activeUser` holds, so a single-server Home keeps its exact identity.
    func homeSources(activeUserID: String) -> [HomeSource] {
        sessionRegistry.participants.map { session in
            HomeSource(
                serverID: session.server?.id ?? activeUserID,
                serverName: session.server?.name ?? "",
                userID: session.isActive ? activeUserID : session.userID,
                libraryService: session.isActive ? activeLibrary : session.backend.library,
                isActive: session.isActive,
                offersPlaylists: session.capabilities.playlists,
                offersFavorites: session.capabilities.favorites
            )
        }
    }

    /// Whether any server of this Home keeps favorites (Plex does not). Signed out, nothing is
    /// known yet, so favorites count as offered.
    func offersFavorites(activeUserID: String?) -> Bool {
        guard let activeUserID else { return true }
        return FavoritesAvailability.offers(homeSources(activeUserID: activeUserID))
    }

    /// Whether "Sign out on all devices" can work on this server: its backend has a route that ends
    /// a profile's session there.
    func offersSignOutEverywhere(serverID: String) -> Bool {
        sessionRegistry.session(forServerID: serverID).capabilities.sessionRevocation
    }
}

extension DependencyContainer {
    enum CombinedServerStatus: Equatable {
        case active
        case contributes(userName: String)
        case excluded(userName: String)
        /// The server's session is a Silo PIN profile, which never joins a combined Home.
        case pinLocked(userName: String)
        case noSession
    }

    private var combineScope: String? {
        guard let server = activeServer, let userID = activeUserID else { return nil }
        return ProfileKey(serverID: server.id, userID: userID).storageScope
    }

    func isCombiningServers() -> Bool {
        combineScope.map { combinedServers.isEnabled(scope: $0) } ?? false
    }

    /// The one way the switch changes: Home reloads and the profile's home record uploads off the
    /// same notification Customize posts.
    func setCombiningServers(_ enabled: Bool) {
        guard let scope = combineScope else { return }
        combinedServers.setEnabled(enabled, scope: scope)
        refreshSessionRegistry()
        NotificationCenter.default.post(name: .homeConfigDidChange, object: nil)
    }

    func setServer(_ serverID: String, combined: Bool) {
        guard let scope = combineScope else { return }
        var excluded = combinedServers.excludedServerIDs(scope: scope)
        if combined { excluded.remove(serverID) } else { excluded.insert(serverID) }
        combinedServers.setExcluded(excluded, scope: scope)
        refreshSessionRegistry()
        NotificationCenter.default.post(name: .homeConfigDidChange, object: nil)
    }

    func rememberedLiveTVServerID() -> String? {
        combineScope.flatMap { combinedServers.liveTVServerID(scope: $0) }
    }

    func rememberLiveTVServer(_ serverID: String) {
        guard let scope = combineScope else { return }
        combinedServers.setLiveTVServerID(serverID, scope: scope)
    }

    func rememberedMusicServerID() -> String? {
        combineScope.flatMap { combinedServers.musicServerID(scope: $0) }
    }

    func rememberMusicServer(_ serverID: String) {
        guard let scope = combineScope else { return }
        combinedServers.setMusicServerID(serverID, scope: scope)
    }

    func combinedServerStatus(_ server: JellyfinServer) -> CombinedServerStatus {
        if server.id == activeServer?.id { return .active }
        guard let credential = secondaryCredential(serverID: server.id) else {
            // The profile a switch would enter: the slot's. A Plex Home user's card is often held
            // without a slot, so there the pinned or only card counts too.
            let remembered = listRememberedUsers(serverID: server.id)
            let slotUserID = try? keychainService.loadString(for: KeychainKeys.userID(serverID: server.id))
            let slotPick = slotUserID.flatMap { id in remembered.first { $0.id == id } }
            let pick = server.backend == .plex
                ? slotPick
                    ?? authPreferences.defaultUserID(serverID: server.id).flatMap { id in remembered.first { $0.id == id } }
                    ?? (remembered.count == 1 ? remembered.first : nil)
                : slotPick
            if let pick, pick.asksServerPIN { return .pinLocked(userName: pick.name) }
            return .noSession
        }
        let name = listRememberedUsers(serverID: server.id).first { $0.id == credential.userID }?.name ?? ""
        let excluded = combineScope.map { combinedServers.excludedServerIDs(scope: $0).contains(server.id) } ?? false
        return excluded ? .excluded(userName: name) : .contributes(userName: name)
    }
}

extension DependencyContainer {
    /// Search's sources, active first, read when a search tab opens and refreshed on a revision.
    func searchSources(activeUserID: String) -> [SearchSource] {
        sessionRegistry.participants.map { session in
            SearchSource(
                serverID: session.server?.id ?? "",
                userID: session.isActive ? activeUserID : session.userID,
                itemService: session.isActive ? activeItems : session.backend.items,
                isActive: session.isActive
            )
        }
    }

    /// Live TV's sources, active first. A server without Live TV is no source, as a probe that
    /// finds no channel would decide anyway.
    func liveTVSources(activeUserID: String) -> [LiveTVSource] {
        sessionRegistry.participants.compactMap { session in
            guard let liveTV = session.backend.liveTV else { return nil }
            return LiveTVSource(
                serverID: session.server?.id ?? "",
                serverName: session.server?.name ?? "",
                userID: session.isActive ? activeUserID : session.userID,
                liveTvService: liveTV,
                playbackService: session.backend.playback,
                itemService: session.backend.items,
                isActive: session.isActive,
                backend: session.backend
            )
        }
    }

    /// Gates the Live TV tab: the participants exposing any Live TV channel. Empty on any error.
    func liveTVServerIDs(activeUserID: String, previouslyCapable: Set<String> = []) async -> [String] {
        await LiveTVProbe.capableServerIDs(
            liveTVSources(activeUserID: activeUserID), secondaryDeadline: .seconds(4),
            previouslyCapable: previouslyCapable)
    }
}

extension DependencyContainer {
    /// Music's sources, active first (Sodalite#85). A server without music is no source.
    func musicSources(activeUserID: String) -> [MusicSource] {
        sessionRegistry.participants.compactMap { session in
            guard let music = session.backend.music else { return nil }
            return MusicSource(
                serverID: session.server?.id ?? "",
                serverName: session.server?.name ?? "",
                userID: session.isActive ? activeUserID : session.userID,
                musicService: music,
                isActive: session.isActive
            )
        }
    }

    /// Gates the Music tab: the participants with a music library. Empty on any error.
    func musicServerIDs(activeUserID: String, previouslyCapable: Set<String> = []) async -> [String] {
        await MusicProbe.capableServerIDs(
            musicSources(activeUserID: activeUserID), secondaryDeadline: .seconds(4),
            previouslyCapable: previouslyCapable)
    }

    /// The service and user an album's or a track's own server answers with; the active profile's
    /// for an item without a server stamp. A server without music gets no user, so nothing is asked.
    func musicRoute(for item: MediaItem) -> (service: MusicBackend?, userID: String?) {
        let session = sessionRegistry.session(for: item)
        guard let music = session.backend.music else { return (nil, nil) }
        return (music, session.isActive ? activeUserID : session.userID)
    }

    /// What the server an item came from can do (Sodalite#51).
    func capabilities(for item: MediaItem) -> BackendCapabilities {
        sessionRegistry.session(forServerID: item.serverID).capabilities
    }

    // MARK: - Session-bound reports (audit LTM-201, LTM-R201)

    /// A playback service on a client of its own that carries the active session's address and
    /// token as they are right now. The live client reads both when a request is SENT, so a report
    /// that goes out after a profile or server switch would land in the new account. nil while the
    /// address has not proved itself: such a session gets no token on a snapshot either.
    func snapshotPlaybackService() -> MediaPlaybackBackend? {
        guard let live = (liveBackend as? JellyfinBackend)?.client,
              let base = live.verifiedBaseURL, let token = live.verifiedAccessToken else { return nil }
        let client = JellyfinClient(httpClient: httpClient)
        client.onAccessTokenSet = { LogSecrets.register($0) }
        client.baseURL = base
        client.serverKind = live.serverKind
        client.accessToken = token
        return JellyfinPlaybackService(client: client)
    }

    /// The playback service a report goes through: the snapshot while the address has proved itself.
    /// Before that, a client that carries the token and profile of NOW but takes the address from
    /// the live client after the gate admits it, and drops the report if another profile took over
    /// while it waited. Never the live client, which reads its token when the request is sent
    /// (audit final review FR-NET-1).
    func boundPlaybackService() -> any PlaybackReporting {
        // Silo's own: one account token serves every profile, so its reporter binds to the profile
        // that is active now and sends each report with its session's profile headers.
        if let silo = liveBackend as? SiloBackend { return silo.playbackService.boundReporter() }
        // Plex's own: each report carries the token of the profile its session started under.
        if let plex = liveBackend as? PlexBackend { return plex.playbackService.boundReporter() }
        if let snapshot = snapshotPlaybackService() { return snapshot }
        // Both builds are Jellyfin's own. Another backend brings its own bound reporter; until it
        // does, its reports are dropped rather than sent through the live session.
        guard let live = (liveBackend as? JellyfinBackend)?.client else { return UnboundReporter() }
        let profile = activeProfileRef()
        let client = JellyfinClient(httpClient: httpClient)
        client.baseURL = live.baseURL
        client.serverKind = live.serverKind
        client.accessToken = live.accessToken
        client.routeGate = live.routeGate
        client.baseURLSource = { [weak live] in live?.baseURL }
        client.sessionIsStillCurrent = { [weak self] in self?.isActiveProfile(profile) ?? false }
        return JellyfinPlaybackService(client: client)
    }

    /// The resolver for the session a long-lived piece of work starts under. Every call builds a
    /// service for the session that is active at THAT moment (like video's stop), because the report
    /// goes out in a Task that runs after a synchronous profile switch already swapped the token on
    /// the live client. While the profile is still the starting one that is the right session; after
    /// it changed, the service taken at the start answers. Keyed on the profile, not the token: a
    /// re-login of the same profile rotates the token and must keep reporting.
    func boundPlaybackReporter() -> () -> (any PlaybackReporting)? {
        let profile = activeProfileRef()
        let start = boundPlaybackService()
        return { [weak self] in
            guard let self else { return start }
            return self.isActiveProfile(profile) ? self.boundPlaybackService() : start
        }
    }

    /// `service` itself for a secondary session (its own client never switches), a bound service for
    /// the live one. For a report about to be sent from a task that outlives the screen, such as a
    /// player's stop.
    func sessionBoundReportService(for service: MediaPlaybackBackend) -> any PlaybackReporting {
        guard (service as AnyObject) === (jellyfinPlaybackService as AnyObject) else { return service }
        return boundPlaybackService()
    }

    /// The session backend that owns `playback`, so the player's images come from the address and
    /// token its stream does. nil for a service no session owns, such as a test double.
    func backend(serving playback: MediaPlaybackBackend) -> (any MediaBackend)? {
        sessionRegistry.participants.first { ($0.backend.playback as AnyObject) === (playback as AnyObject) }?.backend
    }
}

/// Drops every report. Stands in where no reporter bound to the session exists.
private struct UnboundReporter: PlaybackReporting {
    func reportStart(_ event: PlaybackEvent) async throws { throw CancellationError() }
    func reportProgress(_ event: PlaybackEvent) async throws { throw CancellationError() }
    func reportStop(_ event: PlaybackEvent) async throws { throw CancellationError() }
    func stopTranscode(_ session: PlaybackSessionHandle) async throws { throw CancellationError() }
}

extension DependencyContainer {
    /// Tells the show's own server about a drop or its undo (`SeriesDropSync`). Resolved now, so a
    /// profile switch afterwards cannot redirect it. A server that left the combined Home gets
    /// nothing: its session is gone, and the active account must not stand in for it (audit LTM-201).
    func sendSeriesDrop(_ entry: DroppedSeries, dropped: Bool) {
        let library = sessionRegistry.resolve(serverID: entry.serverID)?.backend.library
        Task { await SeriesDropSync.send(entry, dropped: dropped, to: library) }
    }

    /// A show was played: off the dropped list, and undropped on its server when it was on it.
    func seriesWatchedAgain(seriesID: String, serverID: String, scope: String) {
        SeriesDropSync.watchedAgain(seriesID: seriesID, serverID: serverID, scope: scope) {
            sessionRegistry.resolve(serverID: $0)?.backend.library
        }
    }
}

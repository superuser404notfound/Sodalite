import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Dual-URL route resolution. Synchronous session paths set an optimistic
/// baseURL via preferredURL(lastKnown:) for first-frame correctness; this
/// extension then probes and corrects asynchronously. A LAN address gets no
/// credentials until its probe has named this server (`RouteGate`, audit
/// NET-201). A route change only affects new requests; active playback keeps
/// its absolute stream URL.
extension DependencyContainer {
    /// The one owner of a route re-measure (audit SHELL-R202). Every trigger, a launch, a switch, a
    /// path change, a failed request, the recheck watch and Try Again, lands here, and a newer pass
    /// cancels the one still running, so two passes never race each other's address and verdict
    /// writes. Returns the pass so a caller that needs the answer can await it.
    @discardableResult
    func scheduleRouteResolve() -> Task<Void, Never> {
        routeResolveTask?.cancel()
        let pass = Task { [weak self] in
            guard let self else { return }
            self.routePassesRunning += 1
            defer { self.routePassesRunning -= 1 }
            await self.resolveActiveRoutes()
        }
        routeResolveTask = pass
        return pass
    }

    /// The live client now belongs to another session (or to none), or its server's addresses were
    /// edited. A pass that started before must not write its address, verdict or Top Shelf mirror
    /// into what the client is now (audit SHELL-201), so the generation moves before the new pass.
    func liveRouteDidChange() {
        routeGeneration &+= 1
        forgetVerifiedRoutes(includingSecondaries: false, movesSeerrOffLAN: true)
        scheduleRouteResolve()
    }

    /// The device may be on another network now, where the home LAN addresses belong to somebody
    /// else, so nothing proved before counts (audit NET-201).
    func networkPathDidChange() {
        forgetVerifiedRoutes(includingSecondaries: true, movesSeerrOffLAN: true)
        scheduleRouteResolve()
        // A file the server prepares is asked after at once, not after the offline backoff.
        downloadManager?.networkPathChanged()
    }

    /// The monitor's debounced callback, a second after the synchronous reset above already took the
    /// proofs back. Only the pass runs again, so what that pass proved in between stays proved and a
    /// two-slot Seerr is not moved to its public slot a second time (audit final review FR-NET-4).
    func networkPathDidSettle() {
        scheduleRouteResolve()
    }

    /// Back from the background, where no path update could arrive. The proofs go, but a two-slot
    /// Seerr stays where it is: its requests wait for the pass (`installSeerrRouteHold`), and moving
    /// it sent every foreground's first Seerr request to a public address that may not answer from
    /// inside the house (audit review R-ROUTE-23).
    func appDidReturnFromBackground() {
        forgetVerifiedRoutes(includingSecondaries: true, movesSeerrOffLAN: false)
        scheduleRouteResolve()
    }

    /// The moments the network may have changed under the app, answered synchronously: the path
    /// monitor's own update (its callback is debounced a second), and on iOS the return from the
    /// background, which comes before the monitor has caught up. Without it the foreground work sent
    /// the token, and the Seerr cookie, on the old network's proof (audit review R-ROUTE-3).
    func observeRouteProofInvalidations() {
        let center = NotificationCenter.default
        // queue nil: delivered on the posting thread, before the next foreground step runs.
        center.addObserver(forName: .networkPathWillChange, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.networkPathDidChange() }
        }
        #if os(iOS)
        center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.appDidReturnFromBackground() }
        }
        #endif
        #if os(macOS)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.networkPathDidChange() }
        }
        #endif
    }

    private func forgetVerifiedRoutes(includingSecondaries: Bool, movesSeerrOffLAN: Bool) {
        liveConnection.routeGate?.reset()
        if includingSecondaries {
            for session in sessionRegistry.participants where !session.isActive {
                session.connection.routeGate?.reset()
            }
            // A login screen left open across the change must not keep the old network's proof
            // (audit review R-ROUTE-24).
            signInClients.removeAll { $0.connection == nil }
            for entry in signInClients {
                guard let connection = entry.connection else { continue }
                connection.routeGate?.reset()
                startSignInResolve(entry)
            }
        }
        mirroredSessionURL = nil
        isOnVerifiedHomeNetwork = false
        // Seerr's LAN slot rides on that proof, so its cookie goes to the public slot until it is back.
        if movesSeerrOffLAN, let seerr = appState?.activeSeerrServer, seerrClient.baseURL != nil {
            seerrClient.baseURL = preferredSeerrURL(for: seerr)
        }
    }

    /// Seerr cannot be asked who it is, so its LAN address gets a hold instead of a gate: a request
    /// waits for the Jellyfin pass to say where the device is, then goes only where Seerr may be
    /// trusted (audit review R-ROUTE-23).
    func installSeerrRouteHold() {
        seerrClient.routeHold = { [weak self] current in
            if let self, self.verifiesServerIdentity {
                await self.liveConnection.routeGate?.waitUntilSettled()
                try Task.checkCancellation()
                guard let url = current() else { throw APIError.invalidURL }
                guard self.seerrMayTrust(url, seerrID: self.seerrClient.serverID) else {
                    throw APIError.serverUnreachable
                }
                return url
            }
            guard let url = current() else { throw APIError.invalidURL }
            return url
        }
    }

    func resolveActiveRoutes() async {
        let generation = routeGeneration
        // Secondaries have their own addresses and gates, so they need not queue behind the
        // active server's slower slot.
        async let secondaries: Void = resolveSecondaryRoutes(generation: generation)
        await resolveJellyfinRoute(generation: generation)
        await resolveSeerrRoute(generation: generation)
        await secondaries
    }

    /// The identity probe, reporting each answer to `gate` as it lands, so a request held for one
    /// address goes the moment that address proves itself rather than after the slower slot.
    func verifyingProbe(
        serverID: String, backend: BackendKind, gate: RouteGate?, epoch: UInt64
    ) -> @Sendable (URL) async -> Bool {
        { [serverAnswer, weak gate] url in
            let answer = await serverAnswer(url, backend, serverID)
            // Cancelled because the other slot won: that says nothing about this one.
            if !Task.isCancelled { await gate?.record(url, identity: answer.identity, epoch: epoch) }
            return answer.isReady
        }
    }

    /// Still the pass the current session asked for: not replaced by a newer pass, and no session
    /// change since it started.
    func isCurrentRoutePass(_ generation: UInt64) -> Bool {
        !Task.isCancelled && generation == routeGeneration
    }

    /// A backend of its own for signing in to `server`: no token unless one is passed (sign out on
    /// all devices revokes with the profile's), and an address the live session never sees.
    ///
    /// The sign-in flow used to borrow the live client and repoint it, while it still held
    /// the active session's token. Adding a second server therefore sent that token to it with every
    /// background request (and with Quick Connect's authenticate call, every time), a cancelled add
    /// left the session talking to the wrong server, and a restore landing mid-login moved the
    /// client back so the password typed for one server was posted to the other (audit SESSION-1).
    /// Only `pointLive` writes the live connection.
    ///
    /// It carries a gate of its own that the route probe started here settles, so nothing it sends
    /// (a typed password, a token to revoke, a PIN-recovery login) reaches a LAN address before
    /// that address proved it is this server (audit review R-ROUTE-4).
    ///
    /// The container holds the connection only weakly, so it lives exactly as long as the screen
    /// keeps the backend.
    func makeSignInBackend(for server: JellyfinServer, token: String? = nil) -> any MediaBackend {
        let backend = BackendFactory.make(
            server: server,
            baseURL: preferredURL(for: server),
            httpClient: httpClient,
            routeGate: RouteGate(isEnforced: verifiesServerIdentity),
            token: token
        )
        signInClients.removeAll { $0.connection == nil }
        let entry = SignInClientEntry(connection: backend.connection, server: server)
        signInClients.append(entry)
        startSignInResolve(entry)
        return backend
    }

    /// One probe per sign-in connection at a time; the screens await it instead of starting another.
    private func startSignInResolve(_ entry: SignInClientEntry) {
        let server = entry.server
        entry.pendingRouteResolve = Task { [weak self, weak entry] in
            guard let self, let connection = entry?.connection else { return server.url }
            return await self.probeSignInRoute(for: server, connection: connection)
        }
    }

    /// Points a sign-in client at whichever of a server's addresses answers, for a server that is
    /// not the active one yet.
    ///
    /// Signing in happens before there IS an active server, so `resolveJellyfinRoute` bails out and
    /// the whole sign-in flow ran on `preferredURL(for:)` alone: the last route that worked, or the
    /// internal slot when there is no last route. Somebody whose last session was at home therefore
    /// spent the entire sign-in talking to a LAN address that cannot be reached from a phone on
    /// cellular, and the only symptom is that signing in works at home and nowhere else.
    ///
    /// Returns after the probe so callers can await it before their first request. The optimistic
    /// URL is set first regardless, so a screen that draws before this lands is not left pointing
    /// at nothing, and an unreachable server still gets an address to fail against and report.
    @discardableResult
    func resolveSignInRoute(for server: JellyfinServer, backend: any MediaBackend) async -> URL {
        let connection = backend.connection
        signInClients.removeAll { $0.connection == nil }
        let entry = signInClients.first { $0.connection === connection } ?? {
            // A backend built elsewhere still gets its probe, never a silent `preferredURL`.
            let entry = SignInClientEntry(connection: connection, server: server)
            signInClients.append(entry)
            return entry
        }()
        // A retry after the probe settled on an address that never proved itself asks again;
        // otherwise every caller shares the probe already running (audit review R-ROUTE-24).
        let settledUnproved = connection.routeGate.map { gate in
            gate.isSettled && !(connection.baseURL.map(gate.allows) ?? false)
        } ?? true
        if settledUnproved || entry.pendingRouteResolve == nil {
            startSignInResolve(entry)
        }
        guard let pending = entry.pendingRouteResolve else { return preferredURL(for: server) }
        return await pending.value
    }

    private func probeSignInRoute(for server: JellyfinServer, connection: any BackendConnection) async -> URL {
        let gate = connection.routeGate
        let epoch = gate?.epoch ?? 0
        let optimistic = preferredURL(for: server)
        // Not once the gate settled: a late probe must not rewind a proved address.
        if !(gate?.isSettled ?? false) { connection.baseURL = optimistic }
        guard let resolved = await resolveRoute(
            for: server,
            probe: verifyingProbe(serverID: server.id, backend: server.backend, gate: gate, epoch: epoch)
        ) else {
            gate?.settle(epoch: epoch)
            return optimistic
        }
        serverRouteStore.setLastRoute(resolved.route, serverID: server.id)
        connection.baseURL = resolved.url
        await proveIfStillUnproved(resolved.url, serverID: server.id, backend: server.backend, gate: gate, epoch: epoch)
        gate?.settle(epoch: epoch)
        return resolved.url
    }

    /// The route probe's two second cap is for picking between slots. The address that won, if it
    /// did not prove itself inside that cap, gets the patient identity check before the epoch
    /// settles, so a slow LAN server is not shut out of its own session (audit review R-ROUTE-1).
    ///
    /// Also after the first settle, so a server that was down at that moment and now answers
    /// slowly gets its LAN back (audit review R-ROUTE-22). Never where the device evidently is not
    /// on the server's network: there the eight seconds only held every request before the same
    /// refusal (audit review R-ROUTE-21).
    func proveIfStillUnproved(
        _ url: URL, serverID: String, backend: BackendKind, gate: RouteGate?, epoch: UInt64
    ) async {
        guard let gate, gate.isEnforced, gate.epoch == epoch,
              RouteGate.needsProof(url), !gate.hasVerified(url),
              mayBeOnNetwork(of: url, knownSubnets: ServerHomeNetworks.known(serverID: serverID))
        else { return }
        let identity = await serverIdentity(url, backend, serverID)
        gate.record(url, identity: identity, epoch: epoch)
    }

    /// Whether the device may stand on the network a LAN `url` lives on: not on cellular or with no
    /// network, and not on a Wi-Fi the server never answered from. No reading is not evidence.
    func mayBeOnNetwork(of url: URL, knownSubnets: Set<String>) -> Bool {
        guard let reading = currentPathReading() else { return true }
        guard reading.isSatisfied, reading.isAttachedToALocalNetwork else { return false }
        return !ServerHomeNetworks.isForeign(
            current: reading.subnets, known: knownSubnets, serverHost: url.host() ?? "")
    }

    private func resolveJellyfinRoute(generation: UInt64) async {
        let gate = liveConnection.routeGate
        let epoch = gate?.epoch ?? 0
        guard var server = activeServer else {
            activeJellyfinRoute = nil
            isOnVerifiedHomeNetwork = false
            isOnPlexRelay = false
            // Nothing to be reachable or not: a signed-out session must not keep the last server's
            // verdict standing behind the login screen.
            appState?.serverReachability = .unknown
            gate?.settle(epoch: epoch)
            return
        }
        let probe = verifyingProbe(serverID: server.id, backend: server.backend, gate: gate, epoch: epoch)
        var resolution = await resolveRoute(for: server, probe: probe)
        // The second chance below, taken first for Plex, so a slow link does not ask plex.tv on
        // every pass.
        if server.backend == .plex, let first = resolution, !first.isReachable {
            let answered = await probe(first.url)
            guard isCurrentRoutePass(generation) else { return }
            if answered { resolution = .init(url: first.url, route: first.route, isReachable: true) }
        }
        // Plex: none of the stored connections answered, so plex.tv may know newer ones (a new
        // public address, a relay). Asked once per pass.
        if server.backend == .plex, resolution?.isReachable != true {
            let fresh = await refreshedPlexConnections(for: server)
            guard isCurrentRoutePass(generation) else { return }
            if let fresh, let updated = storeRefreshedPlexConnections(fresh, serverID: server.id) {
                server = updated
                resolution = await resolveRoute(for: server, probe: probe)
            }
        }
        guard let resolved = resolution else {
            isOnPlexRelay = false
            gate?.settle(epoch: epoch)
            return
        }
        guard isCurrentRoutePass(generation) else { return }

        // One failed probe is a suspicion; two are a verdict. The probe's two second cap is tight
        // on a slow cellular link, and being wrong is no longer free: a failure now paints a screen
        // where it used to fall back silently, so a working remote server on a bad link would flash
        // an error before its first row landed. Paid only on the failure path, and only once.
        var isReachable = resolved.isReachable
        if !isReachable {
            isReachable = await probe(resolved.url)
            guard isCurrentRoutePass(generation) else { return }
        }
        publishReachability(url: resolved.url, isReachable: isReachable, server: server)
        isOnVerifiedHomeNetwork = resolved.route == .internal && isReachable
        isOnPlexRelay = isReachable && server.backend == .plex
            && PlexRoutePlanner.isRelay(resolved.url, in: server.plexConnections ?? [])
        if isReachable, server.backend == .plex { notePlexWinner(resolved, serverID: server.id) }

        serverRouteStore.setLastRoute(resolved.route, serverID: server.id)
        activeJellyfinRoute = resolved.route
        let moved = liveConnection.baseURL != resolved.url
        liveConnection.baseURL = resolved.url
        await proveIfStillUnproved(resolved.url, serverID: server.id, backend: server.backend, gate: gate, epoch: epoch)
        guard isCurrentRoutePass(generation) else { return }
        // After the move, so a held request reads the address it is released to.
        gate?.settle(epoch: epoch)
        // A queued download waits for this proof, and nothing else starts it again (R-ROUTE-6).
        downloadManager?.serversChanged()
        // The compat-layer check asks only a proved address, so this is its moment too (spec 5.8).
        if server.backend == .jellyfin { Task { [weak self] in await self?.checkSiloCompatServers() } }

        // The Top Shelf extension sends the token wherever the mirror says, so the mirror is
        // written here, for an address credentials may go to, and not by the session writes.
        if liveConnection.verifiedBaseURL == resolved.url, mirroredSessionURL != resolved.url {
            rewriteSessionMirror(server: server, resolvedURL: resolved.url)
            mirroredSessionURL = resolved.url
        }
        guard moved else { return }
        NotificationCenter.default.post(name: .serverRouteDidChange, object: nil)
    }

    /// The Seerr whose route a pass measures: the connected one, else the stored one the client was
    /// last pointed at, so a Seerr that stopped answering at one address is found at its other one.
    /// A sign-in under way in Settings points the client at a server of its own, which is left alone.
    private var routedSeerrServer: SeerrServer? {
        if let connected = appState?.activeSeerrServer { return connected }
        let stored = storedSeerrServer(
            forJellyfinUserID: appState?.activeUser?.id, jellyfinServerID: appState?.activeServer?.id
        )
        return stored?.id == seerrClient.serverID ? stored : nil
    }

    private func resolveSeerrRoute(generation: UInt64) async {
        guard seerrClient.sessionCookie != nil, let server = routedSeerrServer else {
            activeSeerrRoute = nil
            return
        }
        let slots = ServerRouteResolver.seerrSlots(
            internalURL: server.internalURL,
            externalURL: server.externalURL,
            onVerifiedHomeNetwork: isOnVerifiedHomeNetwork
        )
        guard let resolved = await ServerRouteResolver.resolve(
            internalURL: slots.internalURL,
            externalURL: slots.externalURL,
            lastKnown: serverRouteStore.lastRoute(serverID: seerrRouteKey(server.id)),
            probe: seerrProbe
        ) else { return }
        guard isCurrentRoutePass(generation), routedSeerrServer?.id == server.id else { return }
        // Away from home the public address is the only candidate. Stored although it did not answer, it
        // would replace the LAN route the next launch at home starts on.
        let isConnected = appState?.activeSeerrServer != nil
        guard isConnected || resolved.isReachable else { return }
        // The Catalog says "unreachable" from a check at an address that did not answer; this one did.
        defer {
            if !isConnected, !isRetryingSeerr, appState?.seerrLink == .unreachable {
                Task { [weak self] in await self?.checkStoredSeerrSession() }
            }
        }

        serverRouteStore.setLastRoute(resolved.route, serverID: seerrRouteKey(server.id))
        activeSeerrRoute = resolved.route
        guard seerrClient.baseURL != resolved.url else { return }

        seerrClient.baseURL = resolved.url
        NotificationCenter.default.post(name: .serverRouteDidChange, object: nil)
    }

    /// Publishes what the probe just measured, so the rest of the app shares one verdict instead of
    /// each screen proving the same thing again against a thirty second timeout (Sodalite#122).
    ///
    /// The classification happens here, once, for the same reason: this is where both facts the
    /// verdict needs are in hand at the same moment, the address that was probed and whether the
    /// server carries a second slot to fall back on.
    ///
    /// A verdict that improves back to reachable also asks the features to reload. Home gave up
    /// while the server was unreachable and holds nothing that would bring it back on its own; this
    /// is the same signal the return from a Local Network denial raises, for the same reason.
    private func publishReachability(url: URL, isReachable: Bool, server: JellyfinServer) {
        guard let appState else { return }
        let reading = NetworkPathSnapshot.shared.current
        let isLANAddress = LocalNetworkAccess.isGoverned(url)
        if isReachable, isLANAddress, let subnets = reading?.subnets {
            ServerHomeNetworks.record(subnets, serverID: server.id)
        }
        let verdict = ServerReachability.classify(
            probedURL: url,
            answered: isReachable,
            hasAlternateSlot: server.hasAlternateRoute,
            pathIsSatisfied: reading?.isSatisfied,
            isAttachedToALocalNetwork: reading?.isAttachedToALocalNetwork,
            isOnAForeignLocalNetwork: !isReachable && isLANAddress && ServerHomeNetworks.isForeign(
                current: reading?.subnets ?? [],
                known: ServerHomeNetworks.known(serverID: server.id),
                serverHost: url.host() ?? ""
            )
        )
        let previous = appState.serverReachability
        guard verdict != previous else { return }
        appState.serverReachability = verdict
        LogTap.shared.note("[network] \(LogName.server(server.id)) is \(verdict) at \(url.host() ?? "?")")
        if verdict == .reachable, previous.isFailure {
            appState.requestContentReload += 1
        }
        // Sodalite#81: first contact after launch, and every return after an outage, hands the
        // progress made offline back to the server.
        if verdict == .reachable { runDownloadSync() }
        // A bad answer starts the watch, a good one lets it fall out on its own next check. Started
        // here rather than at the failure site because this is the one place the verdict changes.
        if verdict.isFailure { startReachabilityWatch() }
    }

    /// A request just went unserved, which is the only evidence about the SERVER that exists in
    /// that moment (Sodalite#126).
    ///
    /// Every other trigger is an event about the DEVICE: a path change, a foreground, a server
    /// switch, a login. On a phone the reported case, walking out of the house, is a path change, so
    /// the gap stayed hidden. On an Apple TV nothing about the device's network moves when the
    /// server dies, so the app measured once at launch and believed it for the rest of the session,
    /// which is every outage an Apple TV can have.
    ///
    /// Bounded three ways, because a failing session produces failures by the dozen: only while the
    /// verdict still says the server is fine, since past that the watch below owns the question;
    /// only one re-measure in flight; and not twice inside the cooldown, so a server that answers
    /// the probe while its API keeps failing cannot turn every request into another probe.
    func noteServerDidNotServe(baseURL: URL) {
        // Only the active server's address: a Combine secondary rides the same HTTP client, and
        // its failures re-measured this route every cooldown (audit NET-208).
        guard baseURL == liveConnection.baseURL else { return }
        guard let appState, activeServer != nil, !appState.serverReachability.isFailure else { return }
        guard transportRecheckTask == nil else { return }
        if let last = lastTransportRecheck, ContinuousClock.now - last < ReachabilityRecheck.cooldown {
            return
        }
        lastTransportRecheck = .now
        LogTap.shared.note("[network] a request went unserved, re-measuring")
        let pass = scheduleRouteResolve()
        transportRecheckTask = Task { [weak self] in
            await pass.value
            self?.transportRecheckTask = nil
        }
    }

    /// A person just pressed Try Again (Sodalite#126).
    ///
    /// Re-measures AND raises the recovery signal unconditionally, instead of leaving the signal to
    /// the verdict transition in `publishReachability`. That transition only fires where the app had
    /// correctly recorded the failure first, and a session that LAUNCHED into an outage may never
    /// have recorded one: what a launch learns once it never learns again, so the optional tabs, the
    /// profile picture and the Seerr session stayed exactly as the outage left them while Home
    /// reloaded and made the screen look repaired. Measured on iPhone and on Apple TV alike, which
    /// is what said the cause was not the trigger set but the signal itself.
    ///
    /// A retry is by definition someone saying the last failure is obsolete, which is precisely what
    /// the signal means, so it does not need the verdict's permission to say it. Raising it while
    /// the server is still down costs one failed refresh round and no state: an identity refresh
    /// that cannot reach the server now keeps what it had.
    func retryAfterFailure() async {
        await resolveRoutesToTheEnd()
        appState?.requestContentReload += 1
    }

    /// A launch, a Seerr connect or a path change may replace this pass; a retry has to wait for the
    /// one that actually decides, or it lands on the old verdict (audit review R-ROUTE-9).
    func resolveRoutesToTheEnd() async {
        var pass = scheduleRouteResolve()
        while true {
            await pass.value
            guard let current = routeResolveTask, current != pass else { break }
            pass = current
        }
    }

    /// Keeps asking while the answer is bad, and stops as soon as it is not.
    ///
    /// The mirror of the trigger above, and needed for the same reason: nothing on the device
    /// changes when the server comes BACK either. Without it a session would sit on a stale failure
    /// until someone pressed a button, which on a screen nobody is looking at is forever.
    ///
    /// The probe it drives is an unauthenticated GET capped at two seconds, so the steady state
    /// costs two requests a minute against a host that is already down, and it stops on the first
    /// answer rather than on a timer.
    func startReachabilityWatch() {
        guard reachabilityWatchTask == nil else { return }
        LogTap.shared.note("[network] recheck watch armed")
        reachabilityWatchTask = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                guard let self, let appState = self.appState,
                      appState.serverReachability.isFailure, self.activeServer != nil
                else { break }
                let delay = ReachabilityRecheck.delay(forAttempt: attempt)
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    break
                }
                attempt += 1
                // Only while the schedule is still backing off, plus one line when it settles. The
                // diagnostic buffer holds 300 lines, so a watch ticking every thirty seconds through
                // an outage that lasts the evening would flush out the very log that explains it,
                // and a long outage is exactly when someone reads it. After this the watch is silent
                // until it stops, and the absence of that line is what says it is still asking.
                if delay < ReachabilityRecheck.ceiling {
                    LogTap.shared.note("[network] recheck attempt \(attempt) after \(delay)")
                } else if attempt == ReachabilityRecheck.attemptsBeforeCeiling {
                    LogTap.shared.note("[network] recheck settling to one attempt every \(delay), quietly")
                }
                // A pass already running (a launch still in its identity check) is the answer this
                // tick wants; replacing it restarted the whole wait (audit review R-ROUTE-21).
                if self.routePassesRunning > 0, let running = self.routeResolveTask {
                    await running.value
                } else {
                    await self.scheduleRouteResolve().value
                }
            }
            LogTap.shared.note("[network] recheck watch stopped")
            self?.reachabilityWatchTask = nil
        }
    }

    /// One route resolve for `server`: Plex's ranked connection list, the two slots for every other
    /// backend (unchanged).
    func resolveRoute(
        for server: JellyfinServer, probe: @escaping @Sendable (URL) async -> Bool
    ) async -> ServerRouteResolver.Resolved? {
        let lastRoute = serverRouteStore.lastRoute(serverID: server.id)
        guard server.backend == .plex else {
            return await ServerRouteResolver.resolve(
                internalURL: server.internalURL, externalURL: server.externalURL, lastKnown: lastRoute, probe: probe)
        }
        return await ServerRouteResolver.resolve(
            candidates: server.routeCandidates,
            lastKnown: lastRoute.flatMap(server.url(for:)),
            probe: probe,
            route: { server.plexRoute(for: $0) })
    }

    /// A Plex record's slots follow the last local and remote connection that won, so everything
    /// that reads `internalURL` / `externalURL` (the launch's first guess, the server row) names an
    /// address that worked. Device-local: another device's network says nothing about this one, so
    /// this does not mark the record for iCloud.
    func notePlexWinner(_ resolved: ServerRouteResolver.Resolved, serverID: String) {
        // The stored record, not the pass's copy: an iCloud apply may have landed meanwhile.
        guard let server = listKnownServers().first(where: { $0.id == serverID }), server.backend == .plex
        else { return }
        let updated = resolved.route == .internal
            ? server.withPlexRoute(local: resolved.url, remote: nil)
            : server.withPlexRoute(local: nil, remote: resolved.url)
        guard updated != server else { return }
        storePlexRecord(updated)
    }

    /// Writes a Plex record in place, and into AppState when it is the active one, so a later
    /// `addServer` from AppState's copy does not write the old one back (Sodalite#45).
    @discardableResult
    func storePlexRecord(_ server: JellyfinServer) -> JellyfinServer {
        try? updateKnownServer(server)
        appState?.updateActiveServer(server)
        return server
    }

    /// Jellyfin and Seerr ids live in the same store; prefix avoids collisions.
    func seerrRouteKey(_ id: String) -> String { "seerr.\(id)" }

    func preferredURL(for server: JellyfinServer) -> URL {
        server.preferredURL(lastKnown: serverRouteStore.lastRoute(serverID: server.id))
    }

    /// Never the LAN slot of a two-slot Seerr before Jellyfin's internal address has proved this is
    /// the home network: Seerr cannot be asked who it is, and the session cookie goes with the first
    /// request (audit NET-201).
    func preferredSeerrURL(for server: SeerrServer) -> URL {
        // Both slots: the route pass probes the other one before it ever becomes the base URL.
        LogHostAliases.register(server.internalURL)
        LogHostAliases.register(server.externalURL)
        let slots = ServerRouteResolver.seerrSlots(
            internalURL: server.internalURL,
            externalURL: server.externalURL,
            onVerifiedHomeNetwork: isOnVerifiedHomeNetwork
        )
        let allowed = SeerrServer(id: server.id, internalURL: slots.internalURL, externalURL: slots.externalURL)
        return allowed.preferredURL(lastKnown: serverRouteStore.lastRoute(serverID: seerrRouteKey(server.id)))
    }

    /// Whether a 401/403 from `url` speaks for the Seerr server (audit NET-202). A LAN address does
    /// only on the proved home network; anywhere else it may be anybody's.
    func seerrRefusalCounts(at url: URL?, seerrID: String?) -> Bool {
        seerrMayTrust(url, seerrID: seerrID)
    }

    /// Whether Seerr at `url` may get the cookie and be believed. Seerr cannot be asked who it is,
    /// so a LAN address is trusted on the proved home network, or where Jellyfin has no LAN slot to
    /// prove it with: there is nothing to wait for, and a genuine 401 must still end a dead session
    /// (audit review R-ROUTE-8).
    func seerrMayTrust(_ url: URL?, seerrID: String?) -> Bool {
        guard verifiesServerIdentity else { return true }
        guard let url else { return false }
        guard RouteGate.needsProof(url), !isOnVerifiedHomeNetwork else { return true }
        // Jellyfin's LAN slot is how home is proved; while it has one and it did not, this is not home.
        guard activeServer?.internalURL == nil else { return false }
        // Nothing to prove home with: only a network this Seerr answered from before, or, with no
        // history, one whose subnet holds its address (audit review R-ROUTE-25).
        guard let reading = currentPathReading(), reading.isAttachedToALocalNetwork,
              !reading.subnets.isEmpty
        else { return false }
        let known = seerrID.map { ServerHomeNetworks.known(serverID: seerrRouteKey($0)) } ?? []
        return !ServerHomeNetworks.isForeign(current: reading.subnets, known: known, serverHost: url.host() ?? "")
    }

    /// Whether a 401 from `url` speaks for `server` (audit NET-202): the address still the one the
    /// session uses, and it answers its backend's identity route with this server's id right now.
    /// Asked only on a refusal, so it costs nothing on the normal path, and it also catches a proxy
    /// in front that answers 401 for everything.
    func refusalCounts(at url: URL?, server: JellyfinServer) async -> Bool {
        guard verifiesServerIdentity else { return true }
        guard let url, url == liveConnection.baseURL else { return false }
        return await serverIdentity(url, server.backend, server.id) == .matches
    }

    /// Readiness and identity as one yes/no, the shape the route resolver and older tests use.
    /// Setting it stubs both halves: a yes is this server and ready, a no is silence.
    var serverProbe: @Sendable (URL, BackendKind, String) async -> Bool {
        get {
            let answer = serverAnswer
            return { await answer($0, $1, $2).isReady }
        }
        set {
            serverAnswer = { await newValue($0, $1, $2) ? .ready : .silent }
            serverIdentity = { await newValue($0, $1, $2) ? .matches : .noAnswer }
        }
    }

    /// Off for a container over a test double (see `RouteGate.isEnforced`). Tests switch it on.
    var verifiesServerIdentity: Bool {
        get { liveConnection.routeGate?.isEnforced ?? false }
        set {
            liveConnection.routeGate?.isEnforced = newValue
            sessionRegistry.verifiesServerIdentity = newValue
        }
    }

    /// TopShelf reads absolute image URLs from the mirror; keep it on the live route.
    func rewriteSessionMirror(server: JellyfinServer, resolvedURL: URL) {
        guard let payload = sessionMirrorPayload(server: server, resolvedURL: resolvedURL) else { return }
        if let sessionMirrorWrite { sessionMirrorWrite(payload) } else { SharedSessionMirror.write(payload) }
    }

    /// What the slot holds for this server's session. Each server gets its own access token only:
    /// on Plex that is the server token, never the plex.tv token of the account or a Home user.
    func sessionMirrorPayload(server: JellyfinServer, resolvedURL: URL) -> Data? {
        guard
            let token = try? keychainService.loadString(for: KeychainKeys.accessToken(serverID: server.id)),
            let userID = try? keychainService.loadString(for: KeychainKeys.userID(serverID: server.id))
        else { return nil }
        // Silo: the profile's PIN proof and the install id the session was signed in with. The
        // refresh token stays in the app; the extension shows its cache once the token runs out.
        // Plex: the install id too, so the server lists the shelf as this device.
        let isSilo = server.backend == .silo
        return SharedSessionMirror.encodedPayload(
            serverURL: resolvedURL,
            userID: userID,
            accessToken: token,
            isEmby: server.kind == .emby,
            backend: server.backend,
            profileToken: isSilo ? accountCredentials(for: server, userID: userID)?.profileToken : nil,
            deviceID: isSilo || server.backend == .plex ? JellyfinClient.getOrCreateDeviceID() : nil
        )
    }
}

/// A sign-in connection the container may have to reset, held weakly: the screen owns its backend.
@MainActor
final class SignInClientEntry {
    weak var connection: (any BackendConnection)?
    let server: JellyfinServer
    /// The route probe while it runs, so the screens share one (audit review R-ROUTE-24).
    var pendingRouteResolve: Task<URL, Never>?

    init(connection: any BackendConnection, server: JellyfinServer) {
        self.connection = connection
        self.server = server
    }
}

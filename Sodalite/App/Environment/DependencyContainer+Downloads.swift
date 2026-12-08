import Foundation

extension DependencyContainer {
    /// Sodalite#81. The background session is created here, on every launch, so a relaunch for
    /// background events finds its session before the first event is delivered.
    func makeDownloadManager() -> DownloadManager {
        let relay = DownloadEventRelay()
        let delegate = DownloadSessionDelegate(paths: downloadStore.paths, relay: relay)
        // By the server's backend, asked at every use: the active server can change kind. Silo and
        // Plex register and prepare downloads themselves, Jellyfin hands out the file or a transcode.
        let jellyfin = JellyfinDownloadBackend(container: self)
        let silo = SiloDownloadBackend(container: self)
        let plex = PlexDownloadBackend(container: self)
        let manager = DownloadManager(store: downloadStore,
                                      activeBackend: { [weak self] () -> any DownloadBackend in
                                          switch Self.downloadBackendKind(of: self?.liveBackend) {
                                          case .silo: return silo
                                          case .plex: return plex
                                          case .direct: return jellyfin
                                          }
                                      },
                                      transport: BackgroundDownloadTransport(delegate: delegate),
                                      secondaryBackend: { [weak self] serverID in
                                          guard let self, let session = sessionRegistry.secondary(serverID: serverID) else { return nil }
                                          switch Self.downloadBackendKind(of: session.backend) {
                                          case .silo: return SiloDownloadBackend(container: self, serverID: serverID)
                                          case .plex: return PlexDownloadBackend(container: self, serverID: serverID)
                                          case .direct: return JellyfinDownloadBackend(container: self, serverID: serverID)
                                          }
                                      },
                                      serverCopyCleanup: { [weak self] serverID, userID in
                                          self?.serverCopyCleanup(serverID: serverID, userID: userID) ?? .notNeeded
                                      })
        relay.attach { [weak manager] event in
            Task { @MainActor in await manager?.handle(event: event) }
        }
        return manager
    }

    enum DownloadBackendKind: Equatable {
        /// Jellyfin and Emby: the file or a transcode, fetched directly.
        case direct
        case silo
        case plex
    }

    /// Which download backend serves a server of this backend.
    static func downloadBackendKind(of backend: (any MediaBackend)?) -> DownloadBackendKind {
        if backend is SiloBackend { return .silo }
        if backend is PlexBackend { return .plex }
        return .direct
    }

    /// A finished Plex download leaves a queue item on its server, deleted as the profile that
    /// downloaded it with that profile's server token. Its server must be the live one or a combined
    /// Home secondary; otherwise, or without a token for that profile here, it waits for a later check.
    /// Every other server keeps no such copy.
    func serverCopyCleanup(serverID: String, userID: String) -> ServerCopyCleanup {
        guard listKnownServers().first(where: { $0.id == serverID })?.backend == .plex else { return .notNeeded }
        let live = (liveBackend as? PlexBackend).flatMap { $0.serverID == serverID ? $0 : nil }
        guard let plex = live ?? sessionRegistry.secondary(serverID: serverID)?.backend as? PlexBackend,
              let token = plex.client.rememberedToken?(userID) else { return .later }
        return .now { ref in await PlexDownloadBackend.removeQueueItem(id: ref.id, plex: plex, token: token) }
    }

    /// Starts the system's progress activity for the downloads now running, where the system has
    /// one. iOS draws it in the Dynamic Island and on the Lock Screen; nothing else has the concept,
    /// and the transfers themselves are a background URLSession either way.
    ///
    /// Apple's rule for that task type is that it may only start from something the viewer just
    /// did, which is why this is called from the download, resume and retry buttons and nowhere
    /// else.
    func beginDownloadActivity() {
        #if os(iOS)
        downloadActivity?.begin()
        #endif
    }

    /// Points the store at the active profile and re-attaches to whatever the session still runs.
    func activateDownloads() {
        refreshCompatDownloadRedirects()
        // A run for the profile that just left stops by itself, but it holds the slot until it
        // notices, and the new profile's own sync would be skipped meanwhile.
        if downloadSyncTask != nil, downloadStore.activeProfile != appState?.profileKey {
            downloadSyncTask?.cancel()
            downloadSyncTask = nil
        }
        downloadStore.activate(appState?.profileKey)
        if let downloadManager { Task { await downloadManager.reattach() } }
        // Silo says per profile whether downloads are offered; the detail pages read the answer.
        if let silo = liveBackend as? SiloBackend { Task { await silo.downloadAccess.refresh() } }
        if let plex = liveBackend as? PlexBackend { Task { await plex.downloadAccess.refresh() } }
        // The reachability verdict of a cold launch lands during session restore, before the store
        // knows its profile, so the sync it triggered found nothing. This is the one that counts.
        if appState?.serverReachability == .reachable { runDownloadSync() }
    }

    /// Hands offline progress back to the server. Safe to call often: a run already going is joined
    /// by nothing, and every item it touches is written on the main actor.
    func runDownloadSync() {
        // Finished Silo downloads meet the registry once a day: revoked or replaced on the server.
        if let downloadManager { Task { await downloadManager.recheckServerDownloads() } }
        guard downloadSyncTask == nil, let profile = downloadStore.activeProfile, !downloadStore.items.isEmpty,
              let service = Self.progressService(of: liveBackend, userID: profile.userID) else { return }
        // The store's profile, not the container's active user: during a switch they can disagree,
        // and the manifests being reconciled are the store's. A download from another server of a
        // combined Home reconciles with that server, as its user, while it takes part (Sodalite#202).
        let sync = DownloadProgressSync(store: downloadStore) { [weak self] originServerID in
            guard let originServerID else { return (service, profile.userID) }
            guard let session = self?.sessionRegistry.secondary(serverID: originServerID),
                  let secondary = Self.progressService(of: session.backend, userID: session.userID) else { return nil }
            return (secondary, session.userID)
        }
        let runID = UUID()
        downloadSyncRunID = runID
        downloadSyncTask = Task { [weak self] in
            await sync.run()
            // A newer run may own the slot by now.
            if self?.downloadSyncRunID == runID { self?.downloadSyncTask = nil }
        }
    }

    /// Where a server's offline progress goes. Silo's is bound to the download's profile, and only
    /// while the client is on it, since a PIN profile's token is the client's. Plex's goes out under
    /// the server token that profile holds here, whichever profile the client is on.
    static func progressService(of backend: any MediaBackend, userID: String) -> (any UserItemDataServing)? {
        if let silo = backend as? SiloBackend {
            guard silo.client.profileID == userID else { return nil }
            return SiloOfflineProgress(client: silo.client, profile: SiloProfileBinding(id: userID, token: silo.client.profileToken))
        }
        if let plex = backend as? PlexBackend {
            guard let token = plex.client.rememberedToken?(userID) else { return nil }
            return PlexOfflineProgress(client: plex.client, profileToken: token)
        }
        return backend.items as? UserItemDataServing
    }

    /// Whether a title of this server may offer a download (Silo with downloads off does not, a Plex
    /// share without downloads offers it and refuses).
    func downloadAvailability(serverID: String?) -> DownloadAvailability {
        if let serverID, serverID != activeServer?.id, let session = sessionRegistry.secondary(serverID: serverID) {
            return session.backend.downloadAvailability
        }
        return liveBackend.downloadAvailability
    }
}

import Foundation
import Observation

enum DownloadEnqueueError: LocalizedError, Equatable {
    case noSpace
    case noServer
    case noSource
    /// The account may not download, said before any file was asked for (Silo's capability or 403).
    case notAllowed

    var errorDescription: String? {
        switch self {
        case .noSpace:
            String(localized: "downloads.error.noSpace", defaultValue: "Not enough free space for this download.")
        case .notAllowed:
            String(localized: "downloads.error.notAllowed", defaultValue: "This server does not allow downloads for this user.")
        case .noServer, .noSource:
            String(localized: "downloads.error.server", defaultValue: "The server could not provide this download.")
        }
    }
}

enum DownloadEvent: Sendable {
    case progress(DownloadTaskTag, written: Int64, expected: Int64)
    case finished(DownloadTaskTag, status: Int, movedTo: URL?)
    case failed(DownloadTaskTag, resumeData: Data?, cancelled: Bool, diskFull: Bool = false)
    /// iOS cancelled the task itself (the app was force-quit, background refresh turned off, the
    /// system short on resources): an interruption, not the viewer's cancel.
    case interrupted(DownloadTaskTag, resumeData: Data?)
}

extension DownloadBackend {
    var hasServer: Bool { baseURL != nil }
    func awaitRouteProof() async {}
}

/// Foreground API the manager needs; production is `JellyfinDownloadBackend`.
@MainActor
protocol DownloadBackend: AnyObject {
    /// nil until credentials may go there (see `JellyfinClient.verifiedBaseURL`).
    var baseURL: URL? { get }
    /// A server is configured at all, proved or not yet.
    var hasServer: Bool { get }
    var authorization: String { get }
    var userID: String { get }
    var preferredAudioLanguage: String? { get }
    var versionOrder: VersionOrder { get }
    var allowsCellular: Bool { get }
    /// False for a user whose policy forbids video transcoding: every rung downloads the original (Sodalite#202).
    var canTranscodeVideo: Bool { get }
    /// The backend asks as its own user, for a download, whatever the request says.
    func offer(_ request: PlaybackRequest) async throws -> PlaybackOffer
    /// The source's transcode on the verified address as it stands now, nil while there is none.
    func transcodeURL(for source: OfferedSource) -> URL?
    func itemDetail(itemID: String) async throws -> MediaItem
    func seasonEpisodes(seriesID: String, seasonID: String) async throws -> [MediaItem]
    func subtitleURL(itemID: String, versionID: String, track: MediaTrack) -> URL?
    func artworkURLs(for item: MediaItem) -> [DownloadArtwork: URL]
    func fetch(_ request: URLRequest) async throws -> Data
    /// Waits at the route gate the way a request does, so `baseURL` is set again after a reset.
    func awaitRouteProof() async
    func availableCapacity() -> Int64?
    func stopTranscode(_ session: PlaybackSessionHandle) async
    /// Seconds of media in a finished file, nil when it cannot be read.
    func mediaDuration(of url: URL) async -> Double?
}

/// The background session; production is `DownloadSessionDelegate`'s session.
@MainActor
protocol DownloadTransport: AnyObject {
    @discardableResult
    func start(request: URLRequest, resumeData: Data?, tag: DownloadTaskTag, allowsCellular: Bool) -> Int
    func cancel(tag: DownloadTaskTag, producingResumeData: Bool) async -> Data?
    func liveTags() async -> Set<DownloadTaskTag>
    func cancelAll(where matches: @escaping @Sendable (DownloadTaskTag) -> Bool) async
}

/// Queue and lifecycle of the downloads (Sodalite#81). The store is the truth; this class only moves
/// manifests between states and keeps the background session busy within the scheduler's limits.
@MainActor @Observable
final class DownloadManager {
    private let store: DownloadStore
    @ObservationIgnored private let transport: any DownloadTransport
    /// The backend of another server in a combined Home, by server id (Sodalite#202); nil for the
    /// active server and for a server that takes no part right now.
    @ObservationIgnored private let secondaryBackend: (String) -> (any DownloadBackend)?
    /// itemID to a 0...1 fraction while a task runs; not persisted.
    private(set) var liveProgress: [String: Double] = [:]

    /// How often a file the server still prepares is asked after, and for how long at most.
    struct PreparationPolicy: Sendable {
        let interval: Duration
        let cap: Duration
        /// The longest wait between two reads after the registry stopped answering.
        let ceiling: Duration

        init(interval: Duration, cap: Duration, ceiling: Duration = .seconds(5 * 60)) {
            self.interval = interval
            self.cap = cap
            self.ceiling = ceiling
        }

        static let standard = PreparationPolicy(interval: .seconds(5), cap: .seconds(30 * 60))

        /// The interval while the server answers; doubled per read that failed in a row, up to the ceiling.
        func delay(afterFailures failures: Int) -> Duration {
            guard failures > 0 else { return interval }
            var delay = interval
            for _ in 0..<min(failures, 30) {
                delay *= 2
                if delay >= ceiling { return ceiling }
            }
            return delay
        }
    }

    @ObservationIgnored private let activeBackend: () -> any DownloadBackend
    /// How a finished download's copy on its server goes, by the server and profile it was fetched
    /// for (`serverID`, `userID`), never by whichever is active when the file lands.
    @ObservationIgnored private let serverCopyCleanup: (_ serverID: String, _ userID: String) -> ServerCopyCleanup
    /// Cleanups on their way, so a check during one does not send it twice.
    @ObservationIgnored private var cleaningUp: Set<String> = []
    @ObservationIgnored private let preparationPolicy: PreparationPolicy
    @ObservationIgnored private let now: () -> Date
    /// Items whose registration request is out, so a second tap does not register them again.
    @ObservationIgnored private var registering: Set<String> = []
    /// One poll per preparing item, by item id.
    @ObservationIgnored private var preparations: [String: Task<Void, Never>] = [:]
    /// Polls waiting out a backoff after failed reads; a network path change wakes them.
    @ObservationIgnored private(set) var backedOffPolls: Set<String> = []
    /// Items whose new revision is on its way, so a second recheck does not start it again.
    @ObservationIgnored private var replacing: Set<String> = []
    /// A new revision lands under this name first and replaces the old file only with its package.
    static let replacementExtension = "revision.part"
    /// A managed file request is built after one authenticated call; the start waits here meanwhile.
    @ObservationIgnored private var starts: [String: Task<Void, Never>] = [:]
    /// Package reads that failed for an item whose file is ready, so a broken one stops at a bound.
    @ObservationIgnored private var packageFailures: [String: Int] = [:]
    /// Managed files that met a 401 and were restarted once with a refreshed token.
    @ObservationIgnored private var unauthorizedRestarts: Set<String> = []
    /// Managed files the server answered "not ready" for, counted per item.
    @ObservationIgnored private var notReadyRounds: [String: Int] = [:]
    static let packageAttempts = 10
    /// A finished managed download is compared with the server's registry at most this often.
    static let recheckInterval: TimeInterval = 24 * 60 * 60

    /// `activeBackend` is asked at every use: the active server can be Jellyfin now and Silo later.
    init(store: DownloadStore, activeBackend: @escaping () -> any DownloadBackend, transport: any DownloadTransport,
         secondaryBackend: @escaping (String) -> (any DownloadBackend)? = { _ in nil },
         serverCopyCleanup: @escaping (_ serverID: String, _ userID: String) -> ServerCopyCleanup = { _, _ in .notNeeded },
         preparationPolicy: PreparationPolicy = .standard, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.activeBackend = activeBackend
        self.transport = transport
        self.secondaryBackend = secondaryBackend
        self.serverCopyCleanup = serverCopyCleanup
        self.preparationPolicy = preparationPolicy
        self.now = now
    }

    convenience init(store: DownloadStore, backend: any DownloadBackend, transport: any DownloadTransport,
                     secondaryBackend: @escaping (String) -> (any DownloadBackend)? = { _ in nil },
                     serverCopyCleanup: @escaping (_ serverID: String, _ userID: String) -> ServerCopyCleanup = { _, _ in .notNeeded },
                     preparationPolicy: PreparationPolicy = .standard, now: @escaping () -> Date = Date.init) {
        self.init(store: store, activeBackend: { backend }, transport: transport, secondaryBackend: secondaryBackend,
                  serverCopyCleanup: serverCopyCleanup, preparationPolicy: preparationPolicy, now: now)
    }

    private var backend: any DownloadBackend { activeBackend() }

    // MARK: Enqueue

    /// `mediaSourceID` is the version to download; nil takes the one the detail page shows by
    /// default, not whichever the server lists first (Sodalite#200).
    func enqueue(item: MediaItem, quality requested: StreamingQuality, mediaSourceID: String? = nil) async throws {
        guard store.item(item.id) == nil else { return }
        notReadyRounds[item.id] = nil
        // An item of another server in a combined Home is fetched from that server, as its user.
        let origin = try homeBackend(serverID: item.serverID)
        let backend = origin?.backend ?? self.backend
        let quality = backend.canTranscodeVideo ? requested : .original
        guard let profile = store.activeProfile, backend.hasServer else { throw DownloadEnqueueError.noServer }
        if let managed = backend as? any ManagedDownloadBackend {
            try await enqueueManaged(item: item, quality: quality, mediaSourceID: mediaSourceID, origin: origin?.serverID,
                                     backend: managed, profile: profile)
            return
        }

        let versionID = mediaSourceID ?? VersionSelection(order: backend.versionOrder).preferredSourceID(for: item)
        let probe = try await backend.offer(Self.request(for: backend, itemID: item.id, quality: quality, versionID: versionID, audioTrack: nil))
        guard let first = probe.sources.first(where: { $0.id == versionID }) ?? probe.sources.first else { throw DownloadEnqueueError.noSource }
        let audio = DownloadPlanner.audioStreamIndex(preferredLanguage: backend.preferredAudioLanguage, streams: first.tracks ?? [])
        // Ask again pinned to the audio track when a transcode is going to happen: Jellyfin only
        // applies AudioStreamIndex when the request names the source (MediaInfoHelper), and the
        // pinned body already carries MediaSourceId and SubtitleStreamIndex -1 (no burn-in).
        let info = quality.bites(sourceBitrate: first.version.bitrate)
            ? try await backend.offer(Self.request(for: backend, itemID: item.id, quality: quality, versionID: first.id, audioTrack: audio))
            : probe
        guard let source = info.sources.first(where: { $0.id == first.id }) ?? info.sources.first else { throw DownloadEnqueueError.noSource }

        let detail = (try? await backend.itemDetail(itemID: item.id)) ?? item
        var series: MediaItem?
        var season: MediaItem?
        if let seriesID = detail.seriesId { series = try? await backend.itemDetail(itemID: seriesID) }
        if let seasonID = detail.seasonId { season = try? await backend.itemDetail(itemID: seasonID) }
        // A path callback during the awaits above resets the gate, and a LAN address has no
        // `baseURL` until it proves itself again. Waited for here, not read once: read once, Download
        // Season lost the episode whose detail request was out at that moment (Sodalite#280). No
        // await between this and the plan, so `transcodeURL` sees the same proof; without one it
        // quietly planned the original file at full size. The detail requests all go before it.
        guard let baseURL = await Self.provenBaseURL(backend) else { throw DownloadEnqueueError.noServer }
        let plan = DownloadPlanner.plan(itemID: item.id, source: source, transcodeURL: backend.transcodeURL(for: source),
                                        quality: quality, runtime: detail.runtime,
                                        audioStreamIndex: audio, baseURL: baseURL)
        // What is queued or running has not landed yet, but it will: its bytes are spoken for.
        let reserved = Self.reservedBytes(store.items.values.map(\.manifest), liveProgress: liveProgress)
        if DownloadPlanner.refusesForSpace(estimate: plan.expectedBytes,
                                           available: backend.availableCapacity().map { $0 - reserved }) {
            throw DownloadEnqueueError.noSpace
        }

        var manifest = DownloadManifest(itemID: item.id, seriesID: detail.seriesId, seasonID: detail.seasonId, quality: quality,
                                        route: plan.route, mediaSourceID: source.id,
                                        audioStreamIndex: plan.route == .transcode ? audio : nil,
                                        playSessionID: info.session?.rawValue, state: .queued, createdAt: Date())
        manifest.expectedBytes = plan.expectedBytes
        manifest.transcodeURL = plan.route == .transcode ? plan.url.absoluteString : nil
        manifest.versionID = versionID == nil ? nil : source.id
        manifest.originServerID = origin?.serverID
        manifest.originUserID = origin?.backend.userID
        manifest.progress.position = detail.userState?.position ?? .zero
        manifest.progress.played = detail.userState?.played ?? false
        // Whole seconds, as `JellyfinDate` reads the server's stamp, so the next sync compares equal. A
        // zoneless stamp stays nil, as `JellyfinDate` reads it, so the sync adopts the server's state.
        manifest.progress.lastPlayed = detail.userState?.lastPlayedInstant.map(JellyfinDate.wholeSeconds)
        manifest.runtime = detail.runtime
        // Checked again after the awaits above: a second tap, or a season overlapping a single
        // episode, must not create the item twice and start a second task on the same file.
        guard store.item(item.id) == nil, store.activeProfile == profile else { return }
        let created = try store.create(manifest, snapshot: DownloadSnapshot(item: detail, series: series, season: season, source: plan.localSource))

        await fetchSidecars(plan: plan, item: created, profile: profile, backend: backend)
        await fetchArtwork(for: detail, into: created.directory, backend: backend)
        pumpQueue()
    }

    /// The verified address, after waiting at the gate if a reset took it. Twice at most, so a path
    /// that keeps changing cannot hold an enqueue forever.
    static func provenBaseURL(_ backend: any DownloadBackend) async -> URL? {
        for _ in 0..<2 {
            if let url = backend.baseURL { return url }
            await backend.awaitRouteProof()
        }
        return backend.baseURL
    }

    /// Bytes still to come for what is queued, running or paused. What a running download already
    /// wrote is out of the free space `availableCapacity` reports, so it is not counted twice
    /// (ASD-202). `receivedBytes` only moves when a file lands, the live fraction is what shows.
    static func reservedBytes(_ manifests: [DownloadManifest], liveProgress: [String: Double]) -> Int64 {
        manifests
            .filter { [.queued, .downloading, .paused].contains($0.state) }
            .reduce(Int64(0)) { sum, manifest in
                let expected = manifest.expectedBytes ?? 0
                let written = manifest.state == .downloading ? Int64((liveProgress[manifest.itemID] ?? 0) * Double(expected)) : 0
                return sum + max(expected - max(manifest.receivedBytes, written), 0)
            }
    }

    /// One episode the server refuses does not cost the rest of the season; running out of space does,
    /// since every episode after it would be refused the same way. The first error is still reported.
    func enqueueSeason(seriesID: String, seasonID: String, serverID: String? = nil, quality: StreamingQuality) async throws {
        var firstError: Error?
        let backend = try homeBackend(serverID: serverID)?.backend ?? self.backend
        for episode in try await backend.seasonEpisodes(seriesID: seriesID, seasonID: seasonID) {
            do {
                try await enqueue(item: episode, quality: quality)
            } catch DownloadEnqueueError.noSpace {
                throw DownloadEnqueueError.noSpace
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
    }

    // MARK: Control

    func pause(itemID: String) async {
        await pauseOne(itemID)
        pumpQueue()
    }

    /// The viewer stopped the system's progress activity, which iOS reports the same way as its own
    /// expiry: the batch is paused, never deleted, so either way nothing is lost. The queue is
    /// pumped once at the end, or every pause would start the next item of the same batch.
    func pause(itemIDs: [String]) async {
        for id in itemIDs { await pauseOne(id) }
        pumpQueue()
    }

    private func pauseOne(_ itemID: String) async {
        guard let item = store.item(itemID), item.manifest.state == .downloading || item.manifest.state == .queued,
              let tag = tag(for: item) else { return }
        let data = await transport.cancel(tag: tag, producingResumeData: item.manifest.route == .original)
        if let data { try? data.write(to: resumeURL(tag)) }
        try? store.update(itemID: itemID) { $0.transition(to: .paused) }
        liveProgress[itemID] = nil
    }

    func resume(itemID: String) {
        try? store.update(itemID: itemID) { $0.transition(to: .queued) }
        pumpQueue()
    }

    func retry(itemID: String) {
        guard let manifest = store.item(itemID)?.manifest, manifest.state == .failed else { return }
        // A transcode URL the server answered with 4xx is dead: asking for it again fails the same
        // way, so Retry asks PlaybackInfo for a fresh one first (ASD-208).
        guard manifest.route == .transcode, manifest.failure == .notAllowed || manifest.failure == .server else {
            resume(itemID: itemID)
            return
        }
        Task {
            await refreshTranscode(itemID: itemID)
            if store.item(itemID)?.manifest.state == .failed { resume(itemID: itemID) }
        }
    }

    /// A download asks with the player's capabilities at the download's rung; the backend adds the
    /// download profile.
    private static func request(for backend: DownloadBackend, itemID: String, quality: StreamingQuality,
                                versionID: String?, audioTrack: Int?) -> PlaybackRequest {
        PlaybackRequest(itemID: itemID, userID: backend.userID,
                        capabilities: .aetherEngine(maxStreamingBitrate: quality.maxStreamingBitrate),
                        purpose: .download, versionID: versionID, audioTrack: audioTrack)
    }

    /// Rewrites the stored transcode URL and play session from a new PlaybackInfo answer. A failed
    /// ask leaves the old values, so Retry still tries once.
    func refreshTranscode(itemID: String) async {
        guard let item = store.item(itemID), item.manifest.route == .transcode,
              let backend = backend(for: item.manifest), backend.hasServer,
              let profile = store.activeProfile else { return }
        let manifest = item.manifest
        guard let info = try? await backend.offer(Self.request(
                  for: backend, itemID: itemID, quality: manifest.quality,
                  versionID: manifest.mediaSourceID, audioTrack: manifest.audioStreamIndex)),
              let source = info.sources.first(where: { $0.id == manifest.mediaSourceID }) ?? info.sources.first,
              // After the request, and in the same turn as `transcodeURL` (Sodalite#280).
              let baseURL = await Self.provenBaseURL(backend)
        else { return }
        let plan = DownloadPlanner.plan(itemID: itemID, source: source, transcodeURL: backend.transcodeURL(for: source),
                                        quality: manifest.quality, runtime: manifest.runtime,
                                        audioStreamIndex: manifest.audioStreamIndex, baseURL: baseURL)
        guard plan.route == .transcode, store.activeProfile == profile else { return }
        let session = info.session?.rawValue
        try? store.update(itemID: itemID) {
            $0.transcodeURL = plan.url.absoluteString
            $0.playSessionID = session ?? $0.playSessionID
        }
    }

    func cancel(itemID: String) async {
        guard let item = store.item(itemID) else { return }
        preparations.removeValue(forKey: itemID)?.cancel()
        starts.removeValue(forKey: itemID)?.cancel()
        notReadyRounds[itemID] = nil
        if let tag = tag(for: item) { _ = await transport.cancel(tag: tag, producingResumeData: false) }
        if item.manifest.serverDownload != nil, let profile = store.activeProfile {
            replacing.remove(itemID)
            _ = await transport.cancel(tag: replacementTag(itemID, profile: profile), producingResumeData: false)
        }
        // The registry entry goes too, a finished one included: the server keeps it until told. Sent
        // after the local delete and not waited for, so Remove never hangs on a slow server.
        if let ref = item.manifest.serverDownload, let managed = backend(for: item.manifest) as? any ManagedDownloadBackend {
            liveProgress[itemID] = nil
            try? store.delete(itemID: itemID)
            pumpQueue()
            Task { await managed.unregister(id: ref.id) }
            return
        }
        if item.manifest.route == .transcode, item.manifest.state != .complete, let session = item.manifest.playSession {
            await backend(for: item.manifest)?.stopTranscode(session)
        }
        liveProgress[itemID] = nil
        try? store.delete(itemID: itemID)
        pumpQueue()
    }

    /// A server of a combined Home joined, came back or moved: what waited for it can start.
    func serversChanged() {
        pumpQueue()
    }

    /// Stops every task a server, or one profile on it, still runs: a purge of a profile that is not
    /// the active one has nothing in `items` to walk, and its tasks would keep downloading.
    func cancelTasks(serverID: String?, userID: String?) async {
        await transport.cancelAll { tag in
            (serverID == nil || tag.serverID == serverID) && (userID == nil || tag.userID == userID)
        }
    }

    func cancelTasks(of stored: [DownloadStore.StoredItem]) async {
        guard !stored.isEmpty else { return }
        let keys = Set(stored)
        for item in stored { liveProgress[item.itemID] = nil }
        await transport.cancelAll { tag in
            keys.contains(DownloadStore.StoredItem(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID))
        }
    }

    /// Relaunch: a manifest still `downloading` without a live task finished while the app was gone
    /// (its file is there) or is an orphan (back to the queue); one with a live task keeps it, so the
    /// same file is never fetched twice.
    func reattach() async {
        // A file the server was still preparing when the app went away: ask after the same entry.
        if let profile = store.activeProfile {
            for item in store.items.values where item.manifest.state == .preparing { pollPreparation(item.id, profile: profile) }
        }
        let live = await transport.liveTags()
        for item in store.items.values where item.manifest.state == .downloading {
            guard let tag = tag(for: item), !live.contains(tag) else { continue }
            if let file = store.mediaFile(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) {
                await finish(tag, file: file)
            } else {
                try? store.update(itemID: item.id) { $0.transition(to: .queued) }
            }
        }
        pumpQueue()
    }

    /// The Wi-Fi only switch changed: a running task keeps the network access it was created with,
    /// so it is restarted under the new one (an original from where it was).
    func applyNetworkPolicy() async {
        for item in store.items.values where item.manifest.state == .downloading {
            guard let tag = tag(for: item) else { continue }
            let data = await transport.cancel(tag: tag, producingResumeData: item.manifest.route == .original)
            if let data { try? data.write(to: resumeURL(tag)) }
            start(itemID: item.id)
        }
    }

    // MARK: Events

    /// Resolves every event through the tag's own directory, never through `items`: iOS delivers a
    /// finished download after relaunching the app in the background, where no scene exists and no
    /// profile is active, and a tag can belong to a profile that is not the active one.
    func handle(event: DownloadEvent) async {
        switch event {
        case let .progress(tag, written, expected):
            guard isActive(tag), let item = store.item(tag.itemID) else { return }
            let total = expected > 0 ? expected : (item.manifest.expectedBytes ?? 0)
            liveProgress[tag.itemID] = total > 0 ? min(Double(written) / Double(total), 0.99) : nil
        case let .finished(tag, status, movedTo):
            liveProgress[tag.itemID] = nil
            let managedManifest = store.manifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID)
                .flatMap { $0.serverDownload == nil ? nil : $0 }
            if let manifest = managedManifest, manifest.state == .complete {
                // A new revision replacing a finished file: the old one stays until the new one is in.
                replacing.remove(tag.itemID)
                if let movedTo, (200..<300).contains(status), tag.fileExtension == Self.replacementExtension {
                    await finishReplacement(tag, staged: movedTo)
                }
            } else if status == 401, managedManifest != nil, !unauthorizedRestarts.contains(tag.itemID) {
                // The background session sent a token that expired meanwhile. Once: refresh and restart.
                unauthorizedRestarts.insert(tag.itemID)
                removeResumeData(tag)
                try? store.updateManifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) {
                    $0.transition(to: .queued)
                }
                if isActive(tag) { start(itemID: tag.itemID) }
            } else if status == 409, managedManifest != nil {
                if let movedTo { try? FileManager.default.removeItem(at: movedTo) }
                try? FileManager.default.removeItem(at: resumeURL(tag))
                await prepareAgain(tag)
                pumpQueue()
            } else if let manifest = managedManifest,
                      let managed = backend(for: manifest) as? any ManagedDownloadBackend,
                      managed.fileNotReadyStatuses.contains(status) {
                if let movedTo { try? FileManager.default.removeItem(at: movedTo) }
                removeResumeData(tag)
                fileNotReady(tag)
            } else if let failure = DownloadPlanner.failure(forStatus: status) {
                if let movedTo { try? FileManager.default.removeItem(at: movedTo) }
                unauthorizedRestarts.remove(tag.itemID)
                // Resume data carries the old request, header included: after any HTTP answer it is
                // worth nothing and would replay a dead token forever.
                removeResumeData(tag)
                try? store.updateManifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) {
                    $0.failure = failure
                    $0.transition(to: .failed)
                }
            } else if let movedTo {
                await finish(tag, file: movedTo)
            } else {
                // A 2xx whose file could not be moved: no task is left to finish it (ASD-207).
                try? FileManager.default.removeItem(at: resumeURL(tag))
                try? store.updateManifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) {
                    $0.failure = .server
                    $0.transition(to: .failed)
                }
            }
            pumpQueue()
        case let .interrupted(tag, data):
            liveProgress[tag.itemID] = nil
            if tag.fileExtension == Self.replacementExtension { replacing.remove(tag.itemID) }
            guard let manifest = store.manifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID),
                  manifest.state != .complete else { return }
            if manifest.route == .original, let data { try? data.write(to: resumeURL(tag)) }
            // Back into the queue, so it continues on its own (from the resume data where there is
            // one) instead of waiting for a retry the viewer never asked to need.
            try? store.updateManifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) {
                $0.transition(to: .queued)
            }
            pumpQueue()
        case let .failed(tag, data, cancelled, diskFull):
            liveProgress[tag.itemID] = nil
            if tag.fileExtension == Self.replacementExtension { replacing.remove(tag.itemID) }
            guard !cancelled,
                  let manifest = store.manifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID),
                  manifest.state != .complete else { return }
            if manifest.route == .original, let data { try? data.write(to: resumeURL(tag)) }
            try? store.updateManifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) {
                $0.failure = diskFull ? .noSpace : .network
                $0.transition(to: .failed)
            }
            pumpQueue()
        }
    }

    /// A file arrived. A transcode has no length to check against, so a stream that ended early
    /// (ffmpeg died) would look whole; its duration is compared with the runtime instead.
    private func finish(_ tag: DownloadTaskTag, file: URL) async {
        guard let manifest = store.manifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) else { return }
        if manifest.route == .transcode, let runtime = manifest.runtime,
           let duration = await backend.mediaDuration(of: file),
           Self.isTruncated(duration: duration, runtime: runtime) {
            try? FileManager.default.removeItem(at: file)
            try? store.updateManifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) {
                $0.failure = .server
                $0.transition(to: .failed)
            }
            return
        }
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        removeResumeData(tag)
        unauthorizedRestarts.remove(tag.itemID)
        notReadyRounds[tag.itemID] = nil
        try? store.updateManifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) {
            $0.mediaFileName = file.lastPathComponent
            $0.receivedBytes = size ?? 0
            $0.complete()
        }
        // Only after the file is in place, as the contract asks.
        guard let ref = manifest.serverDownload else { return }
        let profile = ProfileKey(serverID: tag.serverID, userID: tag.userID)
        switch owner(of: manifest, in: profile).map({ serverCopyCleanup($0.serverID, $0.userID) }) ?? .notNeeded {
        case .notNeeded:
            if let managed = backend(for: manifest) as? any ManagedDownloadBackend {
                let date = now()
                Task { await managed.report(.finished, ref: ref, at: date) }
            }
        case .later:
            markCleanupPending(tag.itemID, profile: profile)
        case .now(let remove):
            markCleanupPending(tag.itemID, profile: profile)
            Task { await self.cleanUp(tag.itemID, profile: profile, ref: ref, remove: remove) }
        }
    }

    /// The server and profile a download was fetched as: the store's profile, or the combined Home
    /// server and user it came from.
    private func owner(of manifest: DownloadManifest, in profile: ProfileKey) -> ProfileKey? {
        guard let origin = manifest.originServerID else { return profile }
        return manifest.originUserID.map { ProfileKey(serverID: origin, userID: $0) }
    }

    private func markCleanupPending(_ itemID: String, profile: ProfileKey) {
        try? store.updateManifest(serverID: profile.serverID, userID: profile.userID, itemID: itemID) {
            $0.serverDownload?.cleanupPending = true
        }
    }

    private func cleanUp(_ itemID: String, profile: ProfileKey, ref: ServerDownloadRef,
                         remove: @MainActor (ServerDownloadRef) async -> Bool) async {
        let key = "\(profile.serverID)|\(profile.userID)|\(itemID)"
        guard cleaningUp.insert(key).inserted else { return }
        defer { cleaningUp.remove(key) }
        guard await remove(ref) else { return }
        try? store.updateManifest(serverID: profile.serverID, userID: profile.userID, itemID: itemID) {
            $0.serverDownload?.cleanupPending = nil
        }
    }

    /// Server copies a finish could not remove (another server active, no token for that profile, a
    /// dead link) go now where their server and profile can be reached.
    func retryServerCopyCleanups() async {
        guard let profile = store.activeProfile else { return }
        for item in store.items.values {
            guard item.manifest.state == .complete, let ref = item.manifest.serverDownload, ref.cleanupPending == true,
                  let owner = owner(of: item.manifest, in: profile),
                  case .now(let remove) = serverCopyCleanup(owner.serverID, owner.userID) else { continue }
            await cleanUp(item.id, profile: profile, ref: ref, remove: remove)
        }
    }

    /// More than a minute or five percent short of the runtime, whichever is larger.
    static func isTruncated(duration: Double, runtime: Duration) -> Bool {
        let runtime = runtime.inSeconds
        guard runtime > 0 else { return false }
        return duration < runtime - max(60, runtime * 0.05)
    }

    // MARK: Server-managed downloads

    /// Registers once, stores the entry at once, then waits for the server's file in the background.
    /// Nothing here sends the registration a second time: a relaunch finds the entry in the manifest.
    private func enqueueManaged(item: MediaItem, quality: StreamingQuality, mediaSourceID: String?, origin: String?,
                                backend: any ManagedDownloadBackend, profile: ProfileKey) async throws {
        guard !registering.contains(item.id) else { return }
        registering.insert(item.id)
        defer { registering.remove(item.id) }
        switch await backend.downloadAvailability() {
        case .offered: break
        case .notAllowed, .off: throw DownloadEnqueueError.notAllowed
        }
        let detail = (try? await backend.itemDetail(itemID: item.id)) ?? item
        let versionID = mediaSourceID ?? VersionSelection(order: backend.versionOrder).preferredSourceID(for: detail)
        var series: MediaItem?
        var season: MediaItem?
        if let seriesID = detail.seriesId { series = try? await backend.itemDetail(itemID: seriesID) }
        if let seasonID = detail.seasonId { season = try? await backend.itemDetail(itemID: seasonID) }
        guard store.item(item.id) == nil, store.activeProfile == profile else { return }

        let entry = try await backend.register(item: detail, quality: quality, versionID: versionID)
        let reserved = Self.reservedBytes(store.items.values.map(\.manifest), liveProgress: liveProgress)
        if DownloadPlanner.refusesForSpace(estimate: entry.fileSize,
                                           available: backend.availableCapacity().map { $0 - reserved }) {
            await backend.unregister(id: entry.id)
            throw DownloadEnqueueError.noSpace
        }
        let fileID = entry.versionID ?? versionID ?? detail.versions?.first?.id ?? item.id
        let source = detail.version(id: fileID) ?? MediaVersion(id: fileID)
        var manifest = DownloadManifest(itemID: item.id, seriesID: detail.seriesId, seasonID: detail.seasonId, quality: quality,
                                        route: .original, mediaSourceID: fileID, audioStreamIndex: nil,
                                        playSessionID: nil, state: .preparing, createdAt: now())
        manifest.serverDownload = ServerDownloadRef(id: entry.id, revision: entry.revision, preparingSince: now())
        manifest.expectedBytes = entry.fileSize
        manifest.versionID = versionID == nil ? nil : fileID
        manifest.originServerID = origin
        manifest.originUserID = origin == nil ? nil : backend.userID
        manifest.progress.position = detail.userState?.position ?? .zero
        manifest.progress.played = detail.userState?.played ?? false
        manifest.runtime = detail.runtime
        // Written for the profile the entry was registered under, even if another one took over.
        try store.create(manifest, snapshot: DownloadSnapshot(item: detail, series: series, season: season, source: source),
                         profile: profile)
        if entry.status.isServable, await finishPreparation(item.id, profile: profile, entry: entry) {
            pumpQueue()
        } else {
            pollPreparation(item.id, profile: profile)
        }
    }

    /// Asks the registry every `interval` until the file is ready, it failed, or the cap ran out.
    /// `waitsFirst`: the first read waits one interval too, after a file the server called not ready.
    private func pollPreparation(_ itemID: String, profile: ProfileKey, waitsFirst: Bool = false) {
        guard preparations[itemID] == nil else { return }
        let policy = preparationPolicy
        preparations[itemID] = Task { [weak self] in
            if waitsFirst { try? await Task.sleep(for: policy.interval) }
            var failures = 0
            while let self, !Task.isCancelled {
                let result = await self.pollOnce(itemID, profile: profile, policy: policy)
                guard result != .done, !Task.isCancelled else { break }
                failures = result == .readFailed ? failures + 1 : 0
                if failures > 0 { self.backedOffPolls.insert(itemID) }
                try? await Task.sleep(for: policy.delay(afterFailures: failures))
                if !Task.isCancelled { self.backedOffPolls.remove(itemID) }
            }
            // A poll woken by a path change was replaced by a new one, which keeps its slot.
            if !Task.isCancelled { self?.preparations[itemID] = nil }
        }
    }

    /// The network changed: a poll waiting out a backoff asks again now, from the first interval.
    /// A poll in the middle of a read is left alone.
    func networkPathChanged() {
        guard let profile = store.activeProfile else { return }
        for itemID in backedOffPolls {
            preparations.removeValue(forKey: itemID)?.cancel()
            backedOffPolls.remove(itemID)
            pollPreparation(itemID, profile: profile)
        }
    }

    private enum PollResult { case done, again, readFailed }

    /// One look at the entry. False when the poll is done. The entry is read first: a file the
    /// server finished while the app was away downloads, however long ago the preparation began, and
    /// a dead link keeps the item preparing and asking until the server answers.
    private func pollOnce(_ itemID: String, profile: ProfileKey, policy: PreparationPolicy) async -> PollResult {
        // A switch of profile stops the poll; the next activation's reattach starts it again.
        guard store.activeProfile == profile,
              let manifest = store.manifest(serverID: profile.serverID, userID: profile.userID, itemID: itemID),
              manifest.state == .preparing, let ref = manifest.serverDownload,
              let backend = backend(for: manifest) as? any ManagedDownloadBackend else { return .done }
        let entry: ServerDownloadEntry?
        do {
            entry = try await backend.entry(id: ref.id)
        } catch {
            return .readFailed
        }
        guard store.activeProfile == profile else { return .done }
        guard let entry else {
            failManaged(itemID, profile: profile, failure: .server)
            return .done
        }
        switch entry.status {
        case .preparing, .unknown:
            let since = ref.preparingSince ?? now()
            guard now().timeIntervalSince(since) > policy.cap.inSeconds else { return .again }
            failManaged(itemID, profile: profile, failure: .server)
            return .done
        case .ready, .downloading, .completed:
            if await finishPreparation(itemID, profile: profile, entry: entry) {
                packageFailures[itemID] = nil
                pumpQueue()
                return .done
            }
            // The file is ready but its package did not come: ask again, within a bound.
            let failures = (packageFailures[itemID] ?? 0) + 1
            packageFailures[itemID] = failures
            guard failures >= Self.packageAttempts else { return .again }
            packageFailures[itemID] = nil
            failManaged(itemID, profile: profile, failure: .server)
            return .done
        case .failed:
            failManaged(itemID, profile: profile, failure: .server)
            return .done
        case .revoked:
            await handleRevoked(itemID, profile: profile, backend: backend)
            return .done
        }
    }

    /// The file is ready: the package lands (sidecars, artwork, the snapshot's rewrite), then the
    /// transfer queues. False when the package could not be read; the item then stays preparing and
    /// never downloads without it.
    private func finishPreparation(_ itemID: String, profile: ProfileKey, entry: ServerDownloadEntry) async -> Bool {
        guard let manifest = store.manifest(serverID: profile.serverID, userID: profile.userID, itemID: itemID),
              var ref = manifest.serverDownload,
              let backend = backend(for: manifest) as? any ManagedDownloadBackend else { return false }
        ref.revision = entry.revision
        var expected = entry.fileSize ?? manifest.expectedBytes
        if ref.packaged != true {
            guard let package = await applyPackage(itemID, profile: profile, ref: ref, backend: backend) else { return false }
            expected = package.fileSize ?? expected
            ref.packaged = true
        }
        ref.preparingSince = nil
        let finalRef = ref
        try? store.updateManifest(serverID: profile.serverID, userID: profile.userID, itemID: itemID) {
            $0.serverDownload = finalRef
            $0.expectedBytes = expected
            if $0.state == .preparing { $0.transition(to: .queued) }
        }
        return true
    }

    /// Fetches the offline package and rewrites the snapshot from it, sidecars and artwork with it.
    /// nil when the package could not be read; nothing is rewritten then.
    @discardableResult
    private func applyPackage(_ itemID: String, profile: ProfileKey, ref: ServerDownloadRef,
                              backend: any ManagedDownloadBackend) async -> ServerDownloadPackage? {
        let directory = store.paths.itemDirectory(serverID: profile.serverID, userID: profile.userID, itemID: itemID)
        guard let current = snapshot(in: directory),
              let package = try? await backend.package(id: ref.id, base: current.source) else { return nil }
        var subtitleFiles: [Int: String] = [:]
        for sidecar in package.sidecars {
            guard let data = try? await backend.assetData(path: sidecar.path) else { continue }
            let name = "sub-\(sidecar.track.index).\(sidecar.fileExtension)"
            guard (try? data.write(to: directory.appendingPathComponent(name), options: .atomic)) != nil else { continue }
            subtitleFiles[sidecar.track.index] = name
        }
        for (kind, path) in package.artwork {
            guard let data = try? await backend.assetData(path: path) else { continue }
            try? data.write(to: directory.appendingPathComponent(kind.fileName), options: .atomic)
        }
        try? store.replaceSnapshot(serverID: profile.serverID, userID: profile.userID, itemID: itemID,
                                   with: current.replacingSource(package.source))
        try? store.updateManifest(serverID: profile.serverID, userID: profile.userID, itemID: itemID) {
            $0.subtitleFiles = subtitleFiles
        }
        return package
    }

    /// The file route answered 409. With `prepare_again` the server makes the file once more and the
    /// item waits for it like a new download; an entry the server refuses to prepare has failed.
    private func prepareAgain(_ tag: DownloadTaskTag) async {
        guard let manifest = store.manifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID),
              var ref = manifest.serverDownload,
              let backend = backend(for: manifest) as? any ManagedDownloadBackend,
              let entry = try? await backend.prepareAgain(id: ref.id), entry.status == .preparing || entry.status.isServable else {
            let profile = ProfileKey(serverID: tag.serverID, userID: tag.userID)
            failManaged(tag.itemID, profile: profile, failure: .server)
            return
        }
        // An entry that came back unchanged and servable was refused for another reason (409 conflict).
        guard entry.status == .preparing else {
            failManaged(tag.itemID, profile: ProfileKey(serverID: tag.serverID, userID: tag.userID), failure: .server)
            return
        }
        ref.revision = entry.revision
        ref.preparingSince = now()
        let updated = ref
        try? store.updateManifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) {
            $0.serverDownload = updated
            if $0.state != .downloading { $0.transition(to: .queued) }
            $0.transition(to: .preparing)
        }
        pollPreparation(tag.itemID, profile: ProfileKey(serverID: tag.serverID, userID: tag.userID))
    }

    /// The server answered the file with "not ready yet" (Plex's 503). The item waits for its entry
    /// again like a preparation; one whose entry keeps saying ready while the file never comes fails
    /// after `packageAttempts` rounds instead of asking forever.
    private func fileNotReady(_ tag: DownloadTaskTag) {
        let profile = ProfileKey(serverID: tag.serverID, userID: tag.userID)
        let rounds = (notReadyRounds[tag.itemID] ?? 0) + 1
        notReadyRounds[tag.itemID] = rounds
        guard rounds < Self.packageAttempts else {
            notReadyRounds[tag.itemID] = nil
            failManaged(tag.itemID, profile: profile, failure: .server)
            return
        }
        let date = now()
        try? store.updateManifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) {
            $0.serverDownload?.preparingSince = date
            $0.transition(to: .preparing)
        }
        // The entry already said ready, so asking it at once would start the next transfer at once.
        if isActive(tag) { pollPreparation(tag.itemID, profile: profile, waitsFirst: true) }
    }

    /// An administrator revoked the entry (`downloads-api.md` 9.3). With `revoked_removes_local` the
    /// copy goes and a DELETE confirms it; without it a finished copy keeps playing and says so.
    private func handleRevoked(_ itemID: String, profile: ProfileKey, backend: any ManagedDownloadBackend) async {
        guard let manifest = store.manifest(serverID: profile.serverID, userID: profile.userID, itemID: itemID),
              let ref = manifest.serverDownload else { return }
        if backend.revokedRemovesLocal, store.activeProfile == profile {
            preparations.removeValue(forKey: itemID)?.cancel()
            if let item = store.item(itemID), let tag = tag(for: item) {
                _ = await transport.cancel(tag: tag, producingResumeData: false)
            }
            liveProgress[itemID] = nil
            try? store.delete(itemID: itemID)
            await backend.unregister(id: ref.id)
            return
        }
        let date = now()
        try? store.updateManifest(serverID: profile.serverID, userID: profile.userID, itemID: itemID) {
            $0.serverDownload?.revoked = true
            $0.serverDownload?.checkedAt = date
            if $0.state != .complete && $0.state != .missingOnServer {
                $0.failure = .notAllowed
                $0.transition(to: .failed)
            }
        }
    }

    /// Compares the finished managed downloads with the registry, each at most once a day, when the
    /// app is online: a revoked entry is handled as 9.3 says, a new revision downloads the new file
    /// and swaps it in. A dead link changes nothing.
    func recheckServerDownloads() async {
        await retryServerCopyCleanups()
        guard let profile = store.activeProfile, let managed = backend as? any ManagedDownloadBackend else { return }
        let date = now()
        let due = store.items.values.filter { item in
            guard item.manifest.originServerID == nil,
                  item.manifest.state == .complete || item.manifest.state == .missingOnServer,
                  let ref = item.manifest.serverDownload, ref.revoked != true else { return false }
            return ref.pendingRevision != nil
                || date.timeIntervalSince(ref.checkedAt ?? .distantPast) >= Self.recheckInterval
        }
        guard !due.isEmpty else { return }
        _ = await managed.downloadAvailability()
        guard let entries = try? await managed.entries(), store.activeProfile == profile else { return }
        for item in due {
            guard let ref = item.manifest.serverDownload else { continue }
            let entry = entries.first { $0.id == ref.id }
            if entry?.status == .revoked {
                await handleRevoked(item.id, profile: profile, backend: managed)
                continue
            }
            var updated = ref
            updated.checkedAt = date
            if let entry, entry.revision != ref.revision {
                updated.pendingRevision = entry.revision
            }
            let stamped = updated
            try? store.updateManifest(serverID: profile.serverID, userID: profile.userID, itemID: item.id) {
                $0.serverDownload = stamped
            }
            if let entry, entry.revision != ref.revision, entry.status.isServable {
                await startReplacement(item.id, managed: managed)
            }
        }
    }

    /// The new revision's file downloads beside the finished one, under its own name. Once it
    /// arrived whole and its package is in, it replaces the old file; until then the old one plays.
    /// A file already staged by an earlier run only needs its package.
    private func startReplacement(_ itemID: String, managed: any ManagedDownloadBackend) async {
        guard let profile = store.activeProfile, let item = store.item(itemID),
              let ref = item.manifest.serverDownload, !replacing.contains(itemID), starts[itemID] == nil else { return }
        let tag = replacementTag(itemID, profile: profile)
        let staged = stagedURL(tag)
        if FileManager.default.fileExists(atPath: staged.path) {
            await finishReplacement(tag, staged: staged)
            return
        }
        replacing.insert(itemID)
        // A relaunch forgets `replacing`, but the background session still holds the task.
        guard !(await transport.liveTags()).contains(tag) else { return }
        starts[itemID] = Task { [weak self] in
            defer { self?.starts[itemID] = nil }
            guard let self else { return }
            guard let request = await managed.freshFileRequest(id: ref.id),
                  self.store.item(itemID)?.manifest.state == .complete else {
                self.replacing.remove(itemID)
                return
            }
            self.recordOrigin(request, tag: tag)
            self.transport.start(request: request, resumeData: nil, tag: tag, allowsCellular: managed.allowsCellular)
        }
    }

    /// The new revision's file is staged. Its package is read first; only with it does the file move
    /// over the old one (named after the package's container) and the revision move on. Without it
    /// the old file, package and revision stay, and the next recheck asks for the package again.
    private func finishReplacement(_ tag: DownloadTaskTag, staged: URL) async {
        let profile = ProfileKey(serverID: tag.serverID, userID: tag.userID)
        guard let manifest = store.manifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID),
              var ref = manifest.serverDownload, let pending = ref.pendingRevision,
              let managed = backend(for: manifest) as? any ManagedDownloadBackend,
              let package = await applyPackage(tag.itemID, profile: profile, ref: ref, backend: managed) else { return }
        let directory = staged.deletingLastPathComponent()
        let name = "media.\(Self.fileExtension(container: package.source.container, route: .original))"
        let target = directory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: target)
        guard (try? FileManager.default.moveItem(at: staged, to: target)) != nil else { return }
        if let old = manifest.mediaFileName, old != name {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(old))
        }
        ref.revision = pending
        ref.pendingRevision = nil
        let size = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        let finalRef = ref
        try? store.updateManifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) {
            $0.serverDownload = finalRef
            $0.mediaFileName = name
            $0.receivedBytes = size ?? $0.receivedBytes
        }
        let date = now()
        Task { await managed.report(.finished, ref: finalRef, at: date) }
    }

    private func replacementTag(_ itemID: String, profile: ProfileKey) -> DownloadTaskTag {
        DownloadTaskTag(serverID: profile.serverID, userID: profile.userID, itemID: itemID,
                        fileExtension: Self.replacementExtension)
    }

    /// Where the session moves a finished replacement (`media.<tag extension>`).
    private func stagedURL(_ tag: DownloadTaskTag) -> URL {
        store.paths.itemDirectory(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID)
            .appendingPathComponent("media.\(tag.fileExtension)")
    }

    private func failManaged(_ itemID: String, profile: ProfileKey, failure: DownloadFailure) {
        try? store.updateManifest(serverID: profile.serverID, userID: profile.userID, itemID: itemID) {
            $0.failure = failure
            $0.transition(to: .failed)
        }
    }

    private func snapshot(in directory: URL) -> DownloadSnapshot? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(DownloadPaths.snapshotName)) else { return nil }
        return try? JSONDecoder().decode(DownloadSnapshot.self, from: data)
    }

    /// For tests: returns once no preparation poll and no managed start is running.
    func waitForPreparations() async {
        while let running = preparations.values.first ?? starts.values.first { await running.value }
    }

    // MARK: Private

    /// A download from a server that takes no part right now (muted, left the Home, not loaded yet
    /// after a launch) waits in the queue without taking a slot.
    private func pumpQueue() {
        let all = Array(store.items.values.map(\.manifest))
        let ids = DownloadScheduler.toStart(queued: all.filter { $0.state == .queued && backend(for: $0) != nil },
                                            running: all.filter { $0.state == .downloading })
        for id in ids { start(itemID: id) }
    }

    private func start(itemID: String) {
        guard let item = store.item(itemID) else { return }
        guard let backend = backend(for: item.manifest) else {
            // Its server left the Home since the queue picked it: back to waiting, not stuck as running.
            try? store.update(itemID: itemID) { $0.transition(to: .queued) }
            return
        }
        guard let baseURL = backend.baseURL, let tag = tag(for: item) else { return }
        if let ref = item.manifest.serverDownload {
            guard let managed = backend as? any ManagedDownloadBackend else { return }
            startManaged(itemID, ref: ref, tag: tag, managed: managed)
            return
        }
        let url: URL
        switch item.manifest.route {
        case .original:
            url = DownloadPlanner.originalURL(itemID: item.manifest.versionID ?? itemID, baseURL: baseURL)
        case .transcode:
            // Rebuilt from the stored PlaySession: a running encode serves no ranges, so an
            // interrupted transcode always starts over. PlaybackInfo is asked again when Retry
            // follows a 4xx or 5xx answer (see retry).
            guard let relative = item.manifest.transcodeURL, let built = URL(string: relative, relativeTo: baseURL)?.absoluteURL else { return }
            url = built
        }
        // Consumed once: a resumed task keeps the request it was created with, so resume data
        // must never be replayed after it has been tried.
        let data = item.manifest.route == .original ? consumeResumeData(tag, admittedBase: baseURL) : nil
        removeResumeData(tag)
        try? store.update(itemID: itemID) { $0.transition(to: .downloading) }
        let request = DownloadPlanner.authorizedRequest(url: url, authorization: backend.authorization)
        recordOrigin(request, tag: tag)
        transport.start(request: request, resumeData: data, tag: tag, allowsCellular: backend.allowsCellular)
    }

    /// A managed file goes out after one authenticated call, so a token that expired while the app
    /// was away is refreshed first. A download without its package waits for it instead.
    private func startManaged(_ itemID: String, ref: ServerDownloadRef, tag: DownloadTaskTag,
                              managed: any ManagedDownloadBackend) {
        guard ref.packaged == true else {
            let date = now()
            try? store.update(itemID: itemID) {
                $0.serverDownload?.preparingSince = date
                $0.transition(to: .preparing)
            }
            if let profile = store.activeProfile { pollPreparation(itemID, profile: profile) }
            return
        }
        guard starts[itemID] == nil else { return }
        // Holds the slot while the request is built.
        try? store.update(itemID: itemID) { $0.transition(to: .downloading) }
        starts[itemID] = Task { [weak self] in
            defer { self?.starts[itemID] = nil }
            let request = await managed.freshFileRequest(id: ref.id)
            guard let self, self.store.item(itemID)?.manifest.state == .downloading else { return }
            guard let request, let base = managed.baseURL else {
                // No admitted address or no token right now: back to waiting, the next pump retries.
                try? self.store.update(itemID: itemID) { $0.transition(to: .queued) }
                return
            }
            let data = self.consumeResumeData(tag, admittedBase: base)
            self.removeResumeData(tag)
            self.recordOrigin(request, tag: tag)
            self.transport.start(request: request, resumeData: data, tag: tag, allowsCellular: managed.allowsCellular)
            let date = self.now()
            Task { await managed.report(.started, ref: ref, at: date) }
        }
    }

    /// Resume data replays the request it was made from, address and credentials included. It is
    /// used only when that request went to the address the gate admits now; resumed on another
    /// network, the file starts over instead.
    private func consumeResumeData(_ tag: DownloadTaskTag, admittedBase: URL) -> Data? {
        guard let data = try? Data(contentsOf: resumeURL(tag)),
              let origin = (try? String(contentsOf: originURL(tag), encoding: .utf8)).flatMap(URL.init(string:)),
              DownloadPlanner.lies(origin, under: admittedBase) else { return nil }
        return data
    }

    private func removeResumeData(_ tag: DownloadTaskTag) {
        try? FileManager.default.removeItem(at: resumeURL(tag))
    }

    /// Where the task that may leave resume data behind went. No token in it: the URL is stripped.
    private func recordOrigin(_ request: URLRequest, tag: DownloadTaskTag) {
        guard let url = request.url else { return }
        try? Data(DownloadPlanner.strippingToken(url).absoluteString.utf8).write(to: originURL(tag), options: .atomic)
    }

    private func originURL(_ tag: DownloadTaskTag) -> URL {
        store.paths.itemDirectory(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID)
            .appendingPathComponent("resume.origin")
    }

    /// The backend of a download's server, as the user it was fetched as: one that signed in as
    /// someone else since would resume it under their token, so it waits instead.
    private func backend(for manifest: DownloadManifest) -> (any DownloadBackend)? {
        guard let origin = manifest.originServerID else { return backend }
        guard let found = secondaryBackend(origin), manifest.originUserID == nil || found.userID == manifest.originUserID else { return nil }
        return found
    }

    /// Nil for the active server's items; throws for an item of a server that takes no part right
    /// now, which the active server would only answer with someone else's item or none.
    private func homeBackend(serverID: String?) throws -> (serverID: String, backend: any DownloadBackend)? {
        guard let serverID, serverID != store.activeProfile?.serverID else { return nil }
        guard let found = secondaryBackend(serverID) else { throw DownloadEnqueueError.noServer }
        return (serverID, found)
    }

    private func tag(for item: DownloadedItem) -> DownloadTaskTag? {
        guard let profile = store.activeProfile else { return nil }
        return DownloadTaskTag(serverID: profile.serverID, userID: profile.userID, itemID: item.id,
                               fileExtension: Self.fileExtension(container: item.snapshot.source.container,
                                                                 route: item.manifest.route))
    }

    /// The media file's extension: a Jellyfin transcode is an mp4, anything else is named after its
    /// container. A managed download's snapshot already carries the container of the prepared file.
    static func fileExtension(container: String?, route: DownloadRoute) -> String {
        guard route != .transcode else { return "mp4" }
        let ext = container.flatMap { $0.split(separator: ",").first.map(String.init) } ?? "mkv"
        return ext == "matroska" ? "mkv" : ext
    }

    private func resumeURL(_ tag: DownloadTaskTag) -> URL {
        store.paths.itemDirectory(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID)
            .appendingPathComponent("resume.data")
    }

    private func isActive(_ tag: DownloadTaskTag) -> Bool {
        store.activeProfile?.serverID == tag.serverID && store.activeProfile?.userID == tag.userID
    }

    private func fetchSidecars(plan: DownloadPlanner.Plan, item: DownloadedItem, profile: ProfileKey, backend: any DownloadBackend) async {
        var files: [Int: String] = [:]
        for stream in plan.sidecarStreams {
            // The subtitle URL and the header carry the token only while the address is proved, and
            // a reset between two files would skip the rest without a word (Sodalite#280).
            guard await Self.provenBaseURL(backend) != nil,
                  let url = backend.subtitleURL(itemID: item.id, versionID: item.manifest.mediaSourceID, track: stream),
                  let data = try? await backend.fetch(DownloadPlanner.authorizedRequest(url: url, authorization: backend.authorization)) else { continue }
            let name = "sub-\(stream.index).\(url.pathExtension.isEmpty ? "srt" : url.pathExtension)"
            guard (try? data.write(to: item.directory.appendingPathComponent(name), options: .atomic)) != nil else { continue }
            files[stream.index] = name
        }
        // By path: the active profile may be another one after the fetches (audit SHELL-203).
        try? store.updateManifest(serverID: profile.serverID, userID: profile.userID, itemID: item.id) { $0.subtitleFiles = files }
    }

    private func fetchArtwork(for item: MediaItem, into directory: URL, backend: any DownloadBackend) async {
        for (kind, url) in backend.artworkURLs(for: item) {
            guard await Self.provenBaseURL(backend) != nil,
                  let data = try? await backend.fetch(DownloadPlanner.authorizedRequest(url: url, authorization: backend.authorization)) else { continue }
            try? data.write(to: directory.appendingPathComponent(kind.fileName), options: .atomic)
        }
    }
}

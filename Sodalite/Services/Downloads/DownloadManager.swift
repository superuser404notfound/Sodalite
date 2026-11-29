import Foundation
import Observation

enum DownloadEnqueueError: LocalizedError, Equatable {
    case noSpace
    case noServer
    case noSource

    var errorDescription: String? {
        switch self {
        case .noSpace:
            String(localized: "downloads.error.noSpace", defaultValue: "Not enough free space for this download.")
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
    func subtitleURL(itemID: String, mediaSourceID: String, stream: MediaTrack) -> URL?
    func artworkURLs(for item: MediaItem) -> [DownloadArtwork: URL]
    func fetch(_ request: URLRequest) async throws -> Data
    func availableCapacity() -> Int64?
    func stopEncoding(playSessionID: String) async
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
    @ObservationIgnored private let backend: any DownloadBackend
    @ObservationIgnored private let transport: any DownloadTransport
    /// The backend of another server in a combined Home, by server id (Sodalite#202); nil for the
    /// active server and for a server that takes no part right now.
    @ObservationIgnored private let secondaryBackend: (String) -> (any DownloadBackend)?
    /// itemID to a 0...1 fraction while a task runs; not persisted.
    private(set) var liveProgress: [String: Double] = [:]

    init(store: DownloadStore, backend: any DownloadBackend, transport: any DownloadTransport,
         secondaryBackend: @escaping (String) -> (any DownloadBackend)? = { _ in nil }) {
        self.store = store
        self.backend = backend
        self.transport = transport
        self.secondaryBackend = secondaryBackend
    }

    // MARK: Enqueue

    /// `mediaSourceID` is the version to download; nil takes the one the detail page shows by
    /// default, not whichever the server lists first (Sodalite#200).
    func enqueue(item: MediaItem, quality requested: StreamingQuality, mediaSourceID: String? = nil) async throws {
        guard store.item(item.id) == nil else { return }
        // An item of another server in a combined Home is fetched from that server, as its user.
        let origin = try homeBackend(serverID: item.serverID)
        let backend = origin?.backend ?? self.backend
        let quality = backend.canTranscodeVideo ? requested : .original
        guard let profile = store.activeProfile, backend.hasServer else { throw DownloadEnqueueError.noServer }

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
        // Read after the PlaybackInfo round trip, which waited for a LAN address to prove itself;
        // read before it, a download tapped in the first moments after launch had no server yet
        // (audit review R-ROUTE-6).
        guard let baseURL = backend.baseURL else { throw DownloadEnqueueError.noServer }
        let plan = DownloadPlanner.plan(itemID: item.id, source: source, transcodeURL: backend.transcodeURL(for: source),
                                        quality: quality, runtimeTicks: detail.runtime?.jellyfinTicks,
                                        audioStreamIndex: audio, baseURL: baseURL)
        // What is queued or running has not landed yet, but it will: its bytes are spoken for.
        let reserved = Self.reservedBytes(store.items.values.map(\.manifest), liveProgress: liveProgress)
        if DownloadPlanner.refusesForSpace(estimate: plan.expectedBytes,
                                           available: backend.availableCapacity().map { $0 - reserved }) {
            throw DownloadEnqueueError.noSpace
        }

        var series: MediaItem?
        var season: MediaItem?
        if let seriesID = detail.seriesId { series = try? await backend.itemDetail(itemID: seriesID) }
        if let seasonID = detail.seasonId { season = try? await backend.itemDetail(itemID: seasonID) }

        var manifest = DownloadManifest(itemID: item.id, seriesID: detail.seriesId, seasonID: detail.seasonId, quality: quality,
                                        route: plan.route, mediaSourceID: source.id,
                                        audioStreamIndex: plan.route == .transcode ? audio : nil,
                                        playSessionID: info.session?.rawValue, state: .queued, createdAt: Date())
        manifest.expectedBytes = plan.expectedBytes
        manifest.transcodeURL = plan.route == .transcode ? plan.url.absoluteString : nil
        manifest.versionID = versionID == nil ? nil : source.id
        manifest.originServerID = origin?.serverID
        manifest.originUserID = origin?.backend.userID
        manifest.progress.positionTicks = detail.userState?.position.jellyfinTicks ?? 0
        manifest.progress.played = detail.userState?.played ?? false
        // Whole seconds, as `JellyfinDate` reads the server's stamp, so the next sync compares equal. A
        // zoneless stamp stays nil, as `JellyfinDate` reads it, so the sync adopts the server's state.
        manifest.progress.lastPlayed = detail.userState?.lastPlayedInstant.map(JellyfinDate.wholeSeconds)
        manifest.runtimeTicks = detail.runtime?.jellyfinTicks
        // Checked again after the awaits above: a second tap, or a season overlapping a single
        // episode, must not create the item twice and start a second task on the same file.
        guard store.item(item.id) == nil, store.activeProfile == profile else { return }
        let created = try store.create(manifest, snapshot: DownloadSnapshot(item: detail, series: series, season: season, source: plan.localSource))

        await fetchSidecars(plan: plan, item: created, profile: profile, backend: backend)
        await fetchArtwork(for: detail, into: created.directory, backend: backend)
        pumpQueue()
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
              let backend = backend(for: item.manifest), let baseURL = backend.baseURL,
              let profile = store.activeProfile else { return }
        let manifest = item.manifest
        guard let info = try? await backend.offer(Self.request(
                  for: backend, itemID: itemID, quality: manifest.quality,
                  versionID: manifest.mediaSourceID, audioTrack: manifest.audioStreamIndex)),
              let source = info.sources.first(where: { $0.id == manifest.mediaSourceID }) ?? info.sources.first
        else { return }
        let plan = DownloadPlanner.plan(itemID: itemID, source: source, transcodeURL: backend.transcodeURL(for: source),
                                        quality: manifest.quality, runtimeTicks: manifest.runtimeTicks,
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
        if let tag = tag(for: item) { _ = await transport.cancel(tag: tag, producingResumeData: false) }
        if item.manifest.route == .transcode, item.manifest.state != .complete, let session = item.manifest.playSessionID {
            await backend(for: item.manifest)?.stopEncoding(playSessionID: session)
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
            if let failure = DownloadPlanner.failure(forStatus: status) {
                if let movedTo { try? FileManager.default.removeItem(at: movedTo) }
                // Resume data carries the old request, header included: after any HTTP answer it is
                // worth nothing and would replay a dead token forever.
                try? FileManager.default.removeItem(at: resumeURL(tag))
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
            guard let manifest = store.manifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) else { return }
            if manifest.route == .original, let data { try? data.write(to: resumeURL(tag)) }
            // Back into the queue, so it continues on its own (from the resume data where there is
            // one) instead of waiting for a retry the viewer never asked to need.
            try? store.updateManifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) {
                $0.transition(to: .queued)
            }
            pumpQueue()
        case let .failed(tag, data, cancelled, diskFull):
            liveProgress[tag.itemID] = nil
            guard !cancelled,
                  let manifest = store.manifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) else { return }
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
        if manifest.route == .transcode, let runtime = manifest.runtimeTicks,
           let duration = await backend.mediaDuration(of: file),
           Self.isTruncated(duration: duration, runtimeTicks: runtime) {
            try? FileManager.default.removeItem(at: file)
            try? store.updateManifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) {
                $0.failure = .server
                $0.transition(to: .failed)
            }
            return
        }
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        try? FileManager.default.removeItem(at: resumeURL(tag))
        try? store.updateManifest(serverID: tag.serverID, userID: tag.userID, itemID: tag.itemID) {
            $0.mediaFileName = file.lastPathComponent
            $0.receivedBytes = size ?? 0
            $0.complete()
        }
    }

    /// More than a minute or five percent short of the runtime, whichever is larger.
    static func isTruncated(duration: Double, runtimeTicks: Int64) -> Bool {
        let runtime = Double(runtimeTicks) / 10_000_000
        guard runtime > 0 else { return false }
        return duration < runtime - max(60, runtime * 0.05)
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
        let data = item.manifest.route == .original ? (try? Data(contentsOf: resumeURL(tag))) : nil
        try? FileManager.default.removeItem(at: resumeURL(tag))
        try? store.update(itemID: itemID) { $0.transition(to: .downloading) }
        transport.start(request: DownloadPlanner.authorizedRequest(url: url, authorization: backend.authorization),
                        resumeData: data, tag: tag, allowsCellular: backend.allowsCellular)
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
        let ext = item.manifest.route == .transcode ? "mp4" : (item.snapshot.source.container.flatMap { $0.split(separator: ",").first.map(String.init) } ?? "mkv")
        return DownloadTaskTag(serverID: profile.serverID, userID: profile.userID, itemID: item.id,
                               fileExtension: ext == "matroska" ? "mkv" : ext)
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
            guard let url = backend.subtitleURL(itemID: item.id, mediaSourceID: item.manifest.mediaSourceID, stream: stream),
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
            guard let data = try? await backend.fetch(DownloadPlanner.authorizedRequest(url: url, authorization: backend.authorization)) else { continue }
            try? data.write(to: directory.appendingPathComponent(kind.fileName), options: .atomic)
        }
    }
}

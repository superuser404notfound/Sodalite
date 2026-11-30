import Foundation
import Observation

/// What `capabilities/downloads` said, per profile. Read at activation and before every
/// registration; a profile that was not read yet counts as offered, the registration then refuses.
@MainActor @Observable
final class SiloDownloadAccess {
    @ObservationIgnored private let client: SiloClient
    private(set) var byProfile: [String: SiloDownloadCapabilityDTO] = [:]

    init(client: SiloClient) {
        self.client = client
    }

    func availability(profileID: String?) -> DownloadAvailability {
        profileID.flatMap { byProfile[$0] }?.availability ?? .offered
    }

    func presets(profileID: String?) -> [String]? {
        profileID.flatMap { byProfile[$0] }?.qualityPresets
    }

    /// A failed read keeps the last answer.
    func refresh() async {
        guard let profile = client.profileBinding else { return }
        await refresh(profile: profile)
    }

    func refresh(profile: SiloProfileBinding) async {
        guard let answer = try? await client.send(SiloDownloadEncoding.capabilityRequest(profile: profile),
                                                  as: SiloDownloadCapabilityDTO.self) else { return }
        byProfile[profile.id] = answer
    }
}

/// `DownloadBackend` over Silo's managed downloads: the server registers the download, prepares the
/// file (a remux or transcode first, an original at once), and hands out the file, the subtitles and
/// the artwork of that entry. Requests go out as the download's own profile, never as whoever is
/// active when they are sent.
@MainActor
final class SiloDownloadBackend: ManagedDownloadBackend {
    private let resolve: () -> SiloBackend?
    private let resolveUserID: () -> String?
    private let preferences: () -> (audio: String?, order: VersionOrder, cellular: Bool)
    private static let notAllowedStatus = 403

    init(container: DependencyContainer, serverID: String? = nil) {
        resolve = { [weak container] in
            guard let container else { return nil }
            if let serverID { return container.sessionRegistry.secondary(serverID: serverID)?.backend as? SiloBackend }
            return container.liveBackend as? SiloBackend
        }
        resolveUserID = { [weak container] in
            guard let container else { return nil }
            if let serverID { return container.sessionRegistry.secondary(serverID: serverID)?.userID }
            return container.activeUserID
        }
        preferences = { [weak container] in
            (container?.playbackPreferences.preferredAudioLanguage,
             container?.playbackPreferences.versionOrder ?? .quality,
             !(container?.downloadPreferences.wifiOnly ?? true))
        }
    }

    /// For tests: one backend, one profile.
    init(silo: SiloBackend, userID: String) {
        resolve = { silo }
        resolveUserID = { userID }
        preferences = { (nil, .quality, false) }
    }

    struct Unavailable: LocalizedError {
        var errorDescription: String? {
            String(localized: "downloads.error.server", defaultValue: "The server could not provide this download.")
        }
    }

    private var silo: SiloBackend? { resolve() }
    private var client: SiloClient? { silo?.client }

    /// The download's profile, with the PIN token only while the client is on that profile. Nil when
    /// the client is on another one: a request would then carry this profile's id under the other's
    /// session state.
    private var profile: SiloProfileBinding? {
        guard let client, let userID = resolveUserID(), client.profileID == userID else { return nil }
        return SiloProfileBinding(id: userID, token: client.profileToken)
    }

    private func requireProfile() throws -> (SiloClient, SiloProfileBinding) {
        guard let client, let profile else { throw Unavailable() }
        return (client, profile)
    }

    // MARK: DownloadBackend

    var baseURL: URL? { client?.verifiedBaseURL }
    var hasServer: Bool { client?.baseURL != nil }
    /// The file request carries its own headers (`fileRequest`).
    var authorization: String { "" }
    var userID: String { resolveUserID() ?? "" }
    var preferredAudioLanguage: String? { preferences().audio }
    var versionOrder: VersionOrder { preferences().order }
    var allowsCellular: Bool { preferences().cellular }
    /// Only a preset other than the original makes Silo transcode, and the capability lists the ones
    /// this account may ask for.
    var canTranscodeVideo: Bool {
        guard let presets = silo?.downloadAccess.presets(profileID: profile?.id) else { return true }
        return presets.contains { $0 != "original" }
    }

    /// The watch read, for the versions; registration is `register`.
    func offer(_ request: PlaybackRequest) async throws -> PlaybackOffer {
        guard let silo else { throw Unavailable() }
        var request = request
        request.userID = userID
        request.purpose = .download
        return try await silo.playback.offer(request)
    }

    func transcodeURL(for source: OfferedSource) -> URL? { nil }

    func itemDetail(itemID: String) async throws -> MediaItem {
        guard let silo else { throw Unavailable() }
        return try await silo.items.getItemDetail(userID: userID, itemID: itemID)
    }

    func seasonEpisodes(seriesID: String, seasonID: String) async throws -> [MediaItem] {
        guard let silo else { throw Unavailable() }
        return try await silo.playback.getEpisodes(seriesID: seriesID, seasonID: seasonID, userID: userID)
    }

    /// Sidecars come from the entry's own package.
    func subtitleURL(itemID: String, versionID: String, track: MediaTrack) -> URL? { nil }
    func artworkURLs(for item: MediaItem) -> [DownloadArtwork: URL] { [:] }
    func fetch(_ request: URLRequest) async throws -> Data { throw Unavailable() }

    func availableCapacity() -> Int64? {
        #if !os(tvOS)
        let values = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
        #else
        return nil
        #endif
    }

    /// Silo prepares on its side; there is no encode of ours to stop.
    func stopTranscode(_ session: PlaybackSessionHandle) async {}
    func mediaDuration(of url: URL) async -> Double? { nil }

    // MARK: ManagedDownloadBackend

    func downloadAvailability() async -> DownloadAvailability {
        guard let silo, let profile else { return .offered }
        await silo.downloadAccess.refresh(profile: profile)
        return silo.downloadAccess.availability(profileID: profile.id)
    }

    func register(item: MediaItem, quality: StreamingQuality, versionID: String?) async throws -> ServerDownloadEntry {
        let (client, profile) = try requireProfile()
        let allowed = silo?.downloadAccess.presets(profileID: profile.id) ?? SiloDownloadEncoding.presets
        guard let preset = SiloDownloadEncoding.preset(for: quality, allowed: allowed) else {
            throw DownloadEnqueueError.notAllowed
        }
        let body = SiloDownloadCreateBody(item: item, quality: preset, versionID: versionID, capabilities: .aetherEngine())
        do {
            let page = try await client.send(SiloDownloadEncoding.createRequest(body, profile: profile), as: SiloDownloadPageDTO.self)
            guard let created = page.items?.values.first else { throw DownloadEnqueueError.noSource }
            return created.entry
        } catch let problem as SiloProblem where problem.status == Self.notAllowedStatus {
            throw DownloadEnqueueError.notAllowed
        } catch let problem as SiloProblem where problem.status == 409 {
            // The device already holds an entry for the title, from an answer that got lost. The
            // registry is read instead of creating again (`downloads-api.md`, 9.3).
            guard let existing = try await findEntry(contentID: body.contentId, episodeID: body.episodeId) else { throw problem }
            return existing
        }
    }

    func entries() async throws -> [ServerDownloadEntry] {
        try await listEntries().map(\.entry)
    }

    var revokedRemovesLocal: Bool {
        silo?.downloadAccess.byProfile[profile?.id ?? ""]?.revokedRemovesLocal ?? false
    }

    func prepareAgain(id: String) async throws -> ServerDownloadEntry {
        let (client, profile) = try requireProfile()
        return try await client.send(SiloDownloadEncoding.prepareRequest(id: id, profile: profile),
                                     as: SiloDownloadEntryDTO.self).entry
    }

    func package(id: String, base: MediaVersion) async throws -> ServerDownloadPackage {
        let (client, profile) = try requireProfile()
        let manifest = try await client.send(SiloDownloadEncoding.manifestRequest(id: id, profile: profile),
                                             as: SiloOfflineManifestDTO.self)
        return SiloDownloadMapping.package(manifest, base: base)
    }

    func assetData(path: String) async throws -> Data {
        let (client, profile) = try requireProfile()
        return try await client.sendData(SiloDownloadEncoding.assetRequest(path: path, profile: profile))
    }

    func fileRequest(id: String) -> URLRequest? {
        guard let client, let profile else { return nil }
        return client.outsideRequest(path: "downloads/\(id)/file", profile: profile)
    }

    /// The background session never asks this client again, so the capability read goes first: a
    /// stale token meets its 401 there, the client refreshes once, and the file goes out with the new one.
    func freshFileRequest(id: String) async -> URLRequest? {
        guard let silo, let profile else { return nil }
        await silo.downloadAccess.refresh(profile: profile)
        return fileRequest(id: id)
    }

    /// Best effort. A lost report leaves the registry a step behind; the file on the device is what counts.
    func report(_ transfer: ServerDownloadTransfer, ref: ServerDownloadRef, at date: Date) async {
        guard let (client, profile) = try? requireProfile() else { return }
        let body = SiloDownloadStatusBody(status: transfer == .started ? "downloading" : "completed",
                                          updatedAt: date, revision: ref.revision)
        try? await client.send(SiloDownloadEncoding.statusRequest(id: ref.id, body, profile: profile))
    }

    func unregister(id: String) async {
        guard let (client, profile) = try? requireProfile() else { return }
        try? await client.send(SiloDownloadEncoding.deleteRequest(id: id, profile: profile))
    }

    // MARK: Registry

    private func findEntry(contentID: String, episodeID: String?) async throws -> ServerDownloadEntry? {
        try await listEntries().first { $0.contentId == contentID && $0.episodeId == episodeID }?.entry
    }

    /// Every page, capped: a device with thousands of entries is not this app's case.
    private func listEntries() async throws -> [SiloDownloadEntryDTO] {
        let (client, profile) = try requireProfile()
        var all: [SiloDownloadEntryDTO] = []
        var cursor: String?
        for _ in 0..<20 {
            let page = try await client.send(SiloDownloadEncoding.listRequest(cursor: cursor, profile: profile),
                                             as: SiloDownloadPageDTO.self)
            all += page.items?.values ?? []
            guard page.page?.hasMore == true, let next = page.page?.nextCursor else { break }
            cursor = next
        }
        return all
    }
}

/// The offline manifest turned into the local file's description.
nonisolated enum SiloDownloadMapping {
    /// Bitmap subtitles are not fetched, as on Jellyfin.
    private static let textFormats: [String: String] = ["srt": "srt", "subrip": "srt", "ass": "ass", "ssa": "ssa",
                                                        "vtt": "vtt", "webvtt": "vtt"]
    /// Above every index the watch answer uses, so a sidecar never shares one with a file track.
    static let sidecarIndexBase = 10_000

    static func package(_ manifest: SiloOfflineManifestDTO, base: MediaVersion) -> ServerDownloadPackage {
        let original = (manifest.deliveryFormat ?? "original") == "original"
        var sidecars: [ServerDownloadSidecar] = []
        for (position, subtitle) in (manifest.subtitles?.values ?? []).enumerated() {
            // An original carries its embedded tracks itself.
            if original, subtitle.external != true { continue }
            guard let format = subtitle.format?.lowercased(), let ext = textFormats[format],
                  let link = subtitle.fetchUrl, let path = SiloDownloadEncoding.relativePath(link) else { continue }
            let track = MediaTrack(index: sidecarIndexBase + position, kind: .subtitle, codec: ext,
                                   language: subtitle.language, title: subtitle.title, isForced: subtitle.forced,
                                   isExternal: true, isHearingImpaired: subtitle.hearingImpaired)
            sidecars.append(ServerDownloadSidecar(track: track, path: path, fileExtension: ext))
        }
        let fileTracks: [MediaTrack]
        if original {
            // The catalog's external subtitles have no file on the device; the package's sidecars replace them.
            fileTracks = (base.tracks ?? []).filter { !($0.kind == .subtitle && $0.isExternal == true) }
        } else {
            fileTracks = preparedTracks(manifest)
        }
        let source = MediaVersion(
            id: manifest.mediaFileId?.value ?? base.id, name: base.name, path: base.path,
            container: original ? (base.container ?? manifest.container) : manifest.container,
            size: manifest.fileSize ?? base.size,
            bitrate: original ? base.bitrate : manifest.targetBitrateKbps.flatMap { $0 > 0 ? $0 * 1000 : nil },
            tracks: fileTracks + sidecars.map(\.track))
        return ServerDownloadPackage(source: source, sidecars: sidecars, artwork: artwork(manifest),
                                     fileSize: manifest.fileSize)
    }

    /// A remux or transcode: the video and audio the server wrote into the file.
    private static func preparedTracks(_ manifest: SiloOfflineManifestDTO) -> [MediaTrack] {
        let height = manifest.resolution.flatMap { Int($0.lowercased().replacingOccurrences(of: "p", with: "")) }
        var tracks = [MediaTrack(index: 0, kind: .video, codec: manifest.codecVideo, height: height,
                                 dynamicRange: manifest.hdr == true ? nil : .sdr)]
        for (position, audio) in (manifest.audioTracks?.values ?? []).enumerated() {
            tracks.append(MediaTrack(index: 1 + position, kind: .audio, codec: audio.codec, language: audio.language,
                                     title: audio.title, isDefault: audio.default, channels: audio.channels))
        }
        return tracks
    }

    /// For an episode Silo's `poster` is the episode still.
    private static func artwork(_ manifest: SiloOfflineManifestDTO) -> [DownloadArtwork: String] {
        var out: [DownloadArtwork: String] = [:]
        let urls = manifest.artworkUrls
        let isEpisode = manifest.type == "episode"
        if let poster = urls?.poster.flatMap(SiloDownloadEncoding.relativePath) { out[isEpisode ? .thumb : .poster] = poster }
        if let backdrop = urls?.backdrop.flatMap(SiloDownloadEncoding.relativePath) { out[.backdrop] = backdrop }
        if let series = urls?.seriesPoster.flatMap(SiloDownloadEncoding.relativePath) { out[.seriesPoster] = series }
        return out
    }
}

/// The offline progress sync on Silo: `POST sync/progress` in milliseconds to push, the watch read to
/// adopt. Bound to the download's profile, whichever is active when a request goes out.
@MainActor
final class SiloOfflineProgress: UserItemDataServing {
    private let client: SiloClient
    private let profile: SiloProfileBinding

    init(client: SiloClient, profile: SiloProfileBinding) {
        self.client = client
        self.profile = profile
    }

    /// Silo answered the item with a failure; the sync tries it again next time.
    struct Rejected: LocalizedError {
        var errorDescription: String? {
            String(localized: "downloads.error.server", defaultValue: "The server could not provide this download.")
        }
    }

    /// Silo's watch read carries no last-played stamp; Silo merges pushes by `updated_at` itself.
    nonisolated var readsLastPlayed: Bool { false }

    func userData(itemID: String, userID: String) async throws -> UserItemData {
        var request = SiloPlaybackEncoding.watchRequest(itemID: itemID)
        request.profile = profile
        let watch = try await client.send(request, as: SiloWatchDTO.self)
        let position = Duration.seconds(watch.userData?.positionSeconds ?? 0)
        return UserItemData(playbackPositionTicks: position.wholeHundredNanoseconds, playCount: nil, isFavorite: nil,
                            played: watch.userData?.played, unplayedItemCount: nil, playedPercentage: nil,
                            lastPlayedDate: nil)
    }

    func updateUserData(itemID: String, userID: String, position: Duration, played: Bool, lastPlayed: Date) async throws {
        try await updateUserData(itemID: itemID, userID: userID, position: position, played: played,
                                 lastPlayed: lastPlayed, runtime: nil)
    }

    /// A title finished offline goes up at its full runtime, which Silo's watched threshold latches.
    func updateUserData(itemID: String, userID: String, position: Duration, played: Bool, lastPlayed: Date,
                        runtime: Duration?) async throws {
        let duration = runtime.map(Self.milliseconds) ?? 0
        let sent = played && duration > 0 ? duration : Self.milliseconds(position)
        let body = SiloProgressSyncBody(items: [SiloProgressSyncItem(mediaItemId: itemID, positionMs: sent,
                                                                     durationMs: duration, updatedAt: lastPlayed)])
        let result = try await client.send(SiloDownloadEncoding.syncProgressRequest(body, profile: profile),
                                           as: SiloProgressSyncResultDTO.self)
        guard result.items?.values.first?.status == "success" else { throw Rejected() }
        if played, duration == 0 {
            var watched = SiloUserStateEncoding.watchedRequest(itemID: itemID, isPlayed: true)
            watched.profile = profile
            try await client.send(watched)
        }
    }

    private static func milliseconds(_ duration: Duration) -> Int64 {
        let (seconds, attoseconds) = duration.components
        return seconds * 1000 + attoseconds / 1_000_000_000_000_000
    }
}

import Foundation
import Observation

/// Whether the server lets a profile download, from `allowSync` on `GET /`, per profile token. The
/// item's own flag says true for a friend who may not download (measured), so only the root counts.
/// A profile not read yet counts as offered; the queue then answers 403, which reads the same.
@MainActor @Observable
final class PlexDownloadAccess {
    @ObservationIgnored private let client: PlexClient
    private(set) var byToken: [String: Bool] = [:]

    init(client: PlexClient) {
        self.client = client
    }

    func availability(token: String?) -> DownloadAvailability {
        token.flatMap { byToken[$0] } == false ? .notAllowed : .offered
    }

    /// For the profile the client is on now.
    var availability: DownloadAvailability { availability(token: client.accessToken) }

    func refresh() async {
        guard let token = client.accessToken else { return }
        await refresh(profileToken: token)
    }

    /// A failed read keeps the last answer.
    func refresh(profileToken: String) async {
        guard let root = try? await client.send(PlexRequest("/"), as: PlexServerRootDTO.self,
                                                profileToken: profileToken) else { return }
        let allowed = root.allowSync ?? true
        byToken[profileToken] = allowed
        if let current = client.currentToken(sameProfileAs: profileToken) { byToken[current] = allowed }
    }
}

/// The download queue's requests (`/downloadQueue`, measured on PMS 1.43.6).
nonisolated enum PlexDownloadEncoding {
    static func queueRequest() -> PlexRequest { PlexRequest(.post, "/downloadQueue") }

    /// One item of one version, with the client profile that decides it: the server refuses the
    /// decision without one. The profile rides in the query, as for the transcoder (R20), and the
    /// profile name in a header next to the platform the transcoder accepts.
    @MainActor
    static func addRequest(queueID: Int, itemID: String, mediaIndex: Int, quality: StreamingQuality,
                           capabilities: PlaybackCapabilities) -> PlexRequest {
        let cap = PlexTranscode.bitrateCapKbps(quality)
        let flag = cap == nil ? "1" : "0"
        var query = [
            URLQueryItem(name: "keys", value: "/library/metadata/\(itemID)"),
            URLQueryItem(name: "mediaIndex", value: String(mediaIndex)),
            URLQueryItem(name: "partIndex", value: "0"),
            URLQueryItem(name: "protocol", value: "http"),
            URLQueryItem(name: "directPlay", value: flag),
            URLQueryItem(name: "directStream", value: flag),
            URLQueryItem(name: "directStreamAudio", value: flag),
        ]
        if let cap { query.append(URLQueryItem(name: "videoBitrate", value: String(cap))) }
        query.append(URLQueryItem(name: "X-Plex-Client-Profile-Extra",
                                  value: PlexTranscode.downloadProfileExtra(from: capabilities, bitrateCapKbps: cap)))
        return PlexRequest(.post, "/downloadQueue/\(queueID)/add", query: query, headers: [
            "X-Plex-Platform": PlexTranscode.platform,
            "X-Plex-Client-Profile-Name": PlexTranscode.platform,
        ])
    }

    static func itemsRequest(queueID: Int) -> PlexRequest { PlexRequest("/downloadQueue/\(queueID)/items") }
    static func itemRequest(queueID: Int, id: String) -> PlexRequest { PlexRequest("/downloadQueue/\(queueID)/items/\(id)") }
    static func restartRequest(queueID: Int, id: String) -> PlexRequest {
        PlexRequest(.post, "/downloadQueue/\(queueID)/items/\(id)/restart")
    }
    static func deleteRequest(queueID: Int, id: String) -> PlexRequest {
        PlexRequest(.delete, "/downloadQueue/\(queueID)/items/\(id)")
    }
    static func decisionRequest(queueID: Int, id: String) -> PlexRequest {
        PlexRequest("/downloadQueue/\(queueID)/item/\(id)/decision")
    }
    static func mediaPath(queueID: Int, id: String) -> String { "/downloadQueue/\(queueID)/item/\(id)/media" }
}

/// `DownloadBackend` over Plex's download queue: the server decides the item against our profile,
/// copies or transcodes it, and serves the file at `…/item/{id}/media`. Every request goes out under
/// the download's own profile token and ends as cancelled when the client was pointed at another one.
/// Once the file landed the queue item is deleted (`removeQueueItem`), so a transcoded copy does not
/// stay on the server; Plex therefore keeps no registry to compare with later, and a missing item
/// revokes nothing.
@MainActor
final class PlexDownloadBackend: ManagedDownloadBackend {
    private let resolve: () -> PlexBackend?
    private let resolveUserID: () -> String?
    private let resolveProfileToken: (PlexBackend, String) -> String?
    private let preferences: () -> (audio: String?, order: VersionOrder, cellular: Bool)
    /// The queue of a server and profile, `serverID|userID`. The same on every POST (measured), so a
    /// relaunch finds its items in it again.
    private var queues: [String: Int] = [:]

    init(container: DependencyContainer, serverID: String? = nil) {
        resolve = { [weak container] in
            guard let container else { return nil }
            if let serverID { return container.sessionRegistry.secondary(serverID: serverID)?.backend as? PlexBackend }
            return container.liveBackend as? PlexBackend
        }
        resolveUserID = { [weak container] in
            guard let container else { return nil }
            if let serverID { return container.sessionRegistry.secondary(serverID: serverID)?.userID }
            return container.activeUserID
        }
        resolveProfileToken = { plex, userID in plex.client.rememberedToken?(userID) }
        preferences = { [weak container] in
            (container?.playbackPreferences.preferredAudioLanguage,
             container?.playbackPreferences.versionOrder ?? .quality,
             !(container?.downloadPreferences.wifiOnly ?? true))
        }
    }

    /// For tests: one backend, one profile, the token the client holds now.
    init(plex: PlexBackend, userID: String) {
        let token = plex.client.accessToken
        resolve = { plex }
        resolveUserID = { userID }
        resolveProfileToken = { _, _ in token }
        preferences = { (nil, .quality, false) }
    }

    struct Unavailable: LocalizedError {
        var errorDescription: String? {
            String(localized: "downloads.error.server", defaultValue: "The server could not provide this download.")
        }
    }

    private var plex: PlexBackend? { resolve() }
    private var client: PlexClient? { plex?.client }
    private var profileToken: String? {
        guard let plex, let userID = resolveUserID() else { return nil }
        return resolveProfileToken(plex, userID)
    }

    private func requireProfile() throws -> (PlexBackend, String) {
        guard let plex, let token = profileToken else { throw Unavailable() }
        return (plex, token)
    }

    private func queueKey(_ plex: PlexBackend) -> String { "\(plex.serverID)|\(userID)" }

    /// The queue, asked once per server and profile. A 403 is a share without downloads.
    private func queueID(_ plex: PlexBackend, token: String) async throws -> Int {
        if let known = queues[queueKey(plex)] { return known }
        let answer: PlexDownloadQueueDTO
        do {
            answer = try await plex.client.send(PlexDownloadEncoding.queueRequest(), as: PlexDownloadQueueDTO.self,
                                                profileToken: token)
        } catch APIError.httpError(let status, _) where status == 403 {
            throw DownloadEnqueueError.notAllowed
        }
        guard let id = answer.queueID else { throw Unavailable() }
        queues[queueKey(plex)] = id
        return id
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
    /// A rung is a static transcode on the server, which needs no Plex Pass (measured).
    var canTranscodeVideo: Bool { true }

    func offer(_ request: PlaybackRequest) async throws -> PlaybackOffer {
        guard let plex else { throw Unavailable() }
        var request = request
        request.userID = userID
        request.purpose = .download
        return try await plex.playback.offer(request)
    }

    func transcodeURL(for source: OfferedSource) -> URL? { nil }

    func itemDetail(itemID: String) async throws -> MediaItem {
        guard let plex else { throw Unavailable() }
        return try await plex.items.getItemDetail(userID: userID, itemID: itemID)
    }

    func seasonEpisodes(seriesID: String, seasonID: String) async throws -> [MediaItem] {
        guard let plex else { throw Unavailable() }
        return try await plex.playback.getEpisodes(seriesID: seriesID, seasonID: seasonID, userID: userID)
    }

    /// Sidecars and artwork come with the item's package.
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

    /// The server transcodes on its own; there is no encode of ours to stop.
    func stopTranscode(_ session: PlaybackSessionHandle) async {}
    func mediaDuration(of url: URL) async -> Double? { nil }

    // MARK: ManagedDownloadBackend

    func downloadAvailability() async -> DownloadAvailability {
        guard let plex, let token = profileToken else { return .offered }
        await plex.downloadAccess.refresh(profileToken: token)
        return plex.downloadAccess.availability(token: token)
    }

    func register(item: MediaItem, quality: StreamingQuality, versionID: String?) async throws -> ServerDownloadEntry {
        let (plex, token) = try requireProfile()
        let media = try await plex.client.send(PlexQueryEncoding.detailRequest(id: item.id), as: PlexMediaContainerDTO.self,
                                               profileToken: token).metadata.first?.media ?? []
        guard let mediaIndex = PlexDownloadMapping.mediaIndex(of: versionID, in: media) else {
            throw DownloadEnqueueError.noSource
        }
        let queue = try await queueID(plex, token: token)
        let request = PlexDownloadEncoding.addRequest(queueID: queue, itemID: item.id, mediaIndex: mediaIndex,
                                                      quality: quality, capabilities: .aetherEngine())
        let added: PlexAddedQueueItemsDTO
        do {
            added = try await plex.client.send(request, as: PlexAddedQueueItemsDTO.self, profileToken: token)
        } catch APIError.httpError(let status, _) where status == 403 {
            throw DownloadEnqueueError.notAllowed
        }
        guard let id = added.itemIDs.first else { throw DownloadEnqueueError.noSource }
        // The original's size is known up front; a transcode's only once the server wrote it.
        let sizes = media[mediaIndex].parts.compactMap(\.size)
        let estimate = quality == .original && !sizes.isEmpty ? sizes.reduce(0, +) : nil
        return ServerDownloadEntry(id: String(id), revision: 1, status: .preparing, fileSize: estimate,
                                   versionID: versionID)
    }

    func entries() async throws -> [ServerDownloadEntry] {
        let (plex, token) = try requireProfile()
        let queue = try await queueID(plex, token: token)
        let answer = try await plex.client.send(PlexDownloadEncoding.itemsRequest(queueID: queue),
                                                as: PlexDownloadQueueItemsDTO.self, profileToken: token)
        return answer.items.compactMap(Self.entry)
    }

    /// One item, not the whole queue. A 404 is an item the server no longer has.
    func entry(id: String) async throws -> ServerDownloadEntry? {
        let (plex, token) = try requireProfile()
        let queue = try await queueID(plex, token: token)
        do {
            let answer = try await plex.client.send(PlexDownloadEncoding.itemRequest(queueID: queue, id: id),
                                                    as: PlexDownloadQueueItemsDTO.self, profileToken: token)
            guard let item = answer.items.first(where: { $0.id.map(String.init) == id }) else { return nil }
            if item.downloadStatus == .failed {
                let reason = ([item.status, item.error].compactMap { $0 } + item.decisionTexts).joined(separator: "; ")
                LogTap.shared.note("[Plex] download queue item \(id) refused: \(reason)")
            }
            return Self.entry(item)
        } catch APIError.httpError(let status, _) where status == 404 {
            return nil
        }
    }

    private static func entry(_ item: PlexDownloadQueueItemDTO) -> ServerDownloadEntry? {
        guard let id = item.id else { return nil }
        return ServerDownloadEntry(id: String(id), revision: 1, status: item.downloadStatus, fileSize: nil, versionID: nil)
    }

    var revokedRemovesLocal: Bool { false }

    /// `media` answers 503 while the file is not ready (measured, with no `Retry-After`).
    var fileNotReadyStatuses: Set<Int> { [503] }

    func prepareAgain(id: String) async throws -> ServerDownloadEntry {
        let (plex, token) = try requireProfile()
        let queue = try await queueID(plex, token: token)
        _ = try await plex.client.sendData(PlexDownloadEncoding.restartRequest(queueID: queue, id: id), profileToken: token)
        return ServerDownloadEntry(id: id, revision: 1, status: .preparing, fileSize: nil, versionID: nil)
    }

    func package(id: String, base: MediaVersion) async throws -> ServerDownloadPackage {
        let (plex, token) = try requireProfile()
        let queue = try await queueID(plex, token: token)
        let decision = try await plex.client.send(PlexDownloadEncoding.decisionRequest(queueID: queue, id: id),
                                                  as: PlexDownloadDecisionDTO.self, profileToken: token)
        return PlexDownloadMapping.package(decision, base: base)
    }

    func assetData(path: String) async throws -> Data {
        let (plex, token) = try requireProfile()
        return try await plex.client.sendData(PlexRequest(path), profileToken: token)
    }

    /// The token goes in a header, never in the URL, so the recorded resume origin holds none.
    func fileRequest(id: String) -> URLRequest? {
        guard let plex, let token = profileToken, let queue = queues[queueKey(plex)],
              let base = plex.client.verifiedBaseURL,
              let current = plex.client.currentToken(sameProfileAs: token),
              var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let basePath = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        parts.path = basePath + PlexDownloadEncoding.mediaPath(queueID: queue, id: id)
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url)
        for (name, value) in PlexClientHeaders.headers(deviceID: plex.client.deviceID) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue(current, forHTTPHeaderField: "X-Plex-Token")
        return request
    }

    /// The queue read goes first: it learns the queue after a relaunch, and a token refused meanwhile
    /// meets its 401 there and is fetched again before the background session sends it.
    func freshFileRequest(id: String) async -> URLRequest? {
        guard let (plex, token) = try? requireProfile() else { return nil }
        queues[queueKey(plex)] = nil
        _ = try? await queueID(plex, token: token)
        return fileRequest(id: id)
    }

    /// Nothing to report. The queue item a finished file leaves goes through
    /// `removeQueueItem(id:plex:token:)`, which the manager calls as the download's own profile.
    func report(_ transfer: ServerDownloadTransfer, ref: ServerDownloadRef, at date: Date) async {}

    /// Deletes a finished download's queue item, and with it a transcoded copy on the server, as the
    /// profile that downloaded it (`token`), whichever profile the client is on now. Item ids are
    /// global, but an item answers only in its own queue (another queue's route says 400, measured),
    /// so the queue is asked under that same token. True once the server no longer holds the item:
    /// deleted now, gone already (404), or a profile that has no queue at all (403).
    static func removeQueueItem(id: String, plex: PlexBackend, token: String) async -> Bool {
        let client = plex.client.reportSnapshot(token: token)
        do {
            let queue = try await client.send(PlexDownloadEncoding.queueRequest(), as: PlexDownloadQueueDTO.self)
            guard let queueID = queue.queueID else { return false }
            _ = try await client.sendData(PlexDownloadEncoding.deleteRequest(queueID: queueID, id: id))
            return true
        } catch APIError.httpError(let status, _) where status == 404 || status == 403 {
            return true
        } catch {
            LogTap.shared.note("[Plex] download queue item \(id) not deleted yet: \(error.localizedDescription)")
            return false
        }
    }

    func unregister(id: String) async {
        guard let (plex, token) = try? requireProfile(), let queue = try? await queueID(plex, token: token) else { return }
        do {
            _ = try await plex.client.sendData(PlexDownloadEncoding.deleteRequest(queueID: queue, id: id), profileToken: token)
        } catch {
            LogTap.shared.note("[Plex] download queue item \(id) not deleted: \(error.localizedDescription)")
        }
    }
}

/// The decided item turned into the local file's description.
nonisolated enum PlexDownloadMapping {
    /// Bitmap subtitles are not fetched, as on Jellyfin.
    private static let textFormats: [String: String] = ["srt": "srt", "subrip": "srt", "ass": "ass", "ssa": "ssa",
                                                        "vtt": "vtt", "webvtt": "vtt"]

    /// Where a version sits in the detail's `Media[]`, the index the queue names it by. Counted over
    /// the raw list, as the streaming offer does, since a media that maps to no version still takes
    /// a place there. nil picks the first one that maps; an id the detail does not list is nil.
    static func mediaIndex(of versionID: String?, in media: [PlexMediaDTO]) -> Int? {
        guard let versionID else { return media.firstIndex { PlexMapping.version($0) != nil } }
        return media.firstIndex { PlexMapping.nonEmpty($0.id) == versionID }
    }

    static func package(_ decision: PlexDownloadDecisionDTO, base: MediaVersion) -> ServerDownloadPackage {
        let media = decision.media
        let part = media?.parts.first
        let original = decision.partDecision != "transcode"
        let streams = part?.streams ?? []

        // An external subtitle is a file of its own on the server (`/library/streams/{id}.{ext}`),
        // whatever happened to the video.
        var sidecars: [ServerDownloadSidecar] = []
        for stream in streams where stream.streamType == 3 && stream.key != nil {
            guard let id = stream.id, let codec = stream.codec?.lowercased(), let ext = textFormats[codec],
                  let track = PlexMapping.track(stream) else { continue }
            sidecars.append(ServerDownloadSidecar(track: track, path: "/library/streams/\(id).\(ext)", fileExtension: ext))
        }

        let fileTracks: [MediaTrack]
        if original {
            let decided = media.flatMap(PlexMapping.version)?.tracks ?? base.tracks ?? []
            fileTracks = decided.filter { !($0.kind == .subtitle && $0.isExternal == true) }
        } else {
            fileTracks = transcodedTracks(streams, decisions: decision.streamDecisions)
        }
        let size = part?.size ?? (original ? base.size : nil)
        let source = MediaVersion(
            id: base.id, name: base.name, path: base.path,
            container: original ? (base.container ?? media?.container) : (PlexMapping.nonEmpty(media?.container) ?? "mp4"),
            size: size,
            bitrate: original ? base.bitrate : media?.bitrate.flatMap { $0 > 0 ? $0 * 1000 : nil },
            tracks: fileTracks + sidecars.map(\.track))
        return ServerDownloadPackage(source: source, sidecars: sidecars, artwork: artwork(decision.metadata),
                                     fileSize: size)
    }

    /// The video and audio the server writes into the MP4, numbered in the file's order. Streams it
    /// leaves out (`ignore`) and every embedded subtitle are not in it.
    private static func transcodedTracks(_ streams: [PlexStreamDTO], decisions: [Int: String]) -> [MediaTrack] {
        var tracks: [MediaTrack] = []
        for stream in streams where stream.streamType == 1 || stream.streamType == 2 {
            if let id = stream.id, decisions[id] == "ignore" { continue }
            let kind: TrackKind = stream.streamType == 1 ? .video : .audio
            tracks.append(MediaTrack(
                index: tracks.count, kind: kind, codec: PlexMapping.nonEmpty(stream.codec),
                language: PlexMapping.nonEmpty(stream.languageCode),
                displayTitle: PlexMapping.nonEmpty(stream.extendedDisplayTitle) ?? PlexMapping.nonEmpty(stream.displayTitle),
                title: PlexMapping.nonEmpty(stream.title), isDefault: kind == .audio ? true : nil, isForced: nil,
                isExternal: nil, height: stream.height, width: stream.width, channels: stream.channels,
                dynamicRange: kind == .video ? .sdr : nil))
        }
        return tracks
    }

    /// An episode's `thumb` is its still; the show's poster is `grandparentThumb`.
    private static func artwork(_ metadata: PlexMetadataDTO?) -> [DownloadArtwork: String] {
        guard let metadata else { return [:] }
        var out: [DownloadArtwork: String] = [:]
        func path(_ raw: String?) -> String? {
            guard let raw = PlexMapping.nonEmpty(raw), raw.hasPrefix("/") else { return nil }
            return raw.split(separator: "?", maxSplits: 1).first.map(String.init)
        }
        if metadata.type == "episode" {
            out[.thumb] = path(metadata.thumb)
            out[.seriesPoster] = path(metadata.grandparentThumb)
            out[.backdrop] = path(metadata.grandparentArt) ?? path(metadata.art)
        } else {
            out[.poster] = path(metadata.thumb)
            out[.backdrop] = path(metadata.art)
        }
        return out
    }
}

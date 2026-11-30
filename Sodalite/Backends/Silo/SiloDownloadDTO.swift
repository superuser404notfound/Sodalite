import Foundation

// Silo's managed downloads (`downloads-api.md`) and the offline progress flush. Every route here is
// managed mode: it needs `X-Profile-Id` and `X-Silo-Device-Id`, which the client sends on every request.

nonisolated enum SiloDownloadEncoding {
    /// Silo's public presets, best first.
    static let presets = ["original", "20mbps", "10mbps", "5mbps", "2mbps", "1mbps"]

    private static let bitrates: [String: Int] = [
        "20mbps": 20_000_000, "10mbps": 10_000_000, "5mbps": 5_000_000, "2mbps": 2_000_000, "1mbps": 1_000_000,
    ]

    /// The preset nearest the rung, among those the account may ask for (`quality_presets`). A tie goes
    /// to the smaller file. nil when the account may ask for none. MainActor for `StreamingQuality`.
    @MainActor
    static func preset(for quality: StreamingQuality, allowed: [String]) -> String? {
        let offered = presets.filter(allowed.contains)
        guard !offered.isEmpty else { return nil }
        guard let cap = quality.maxStreamingBitrate else { return offered.first { $0 == "original" } ?? offered.first }
        let capped = offered.compactMap { name in bitrates[name].map { (name, $0) } }
        guard !capped.isEmpty else { return offered.first }
        return capped.min { lhs, rhs in
            let l = abs(lhs.1 - cap), r = abs(rhs.1 - cap)
            return l == r ? lhs.1 < rhs.1 : l < r
        }?.0
    }

    static func capabilityRequest(profile: SiloProfileBinding) -> SiloRequest {
        bound(SiloRequest("capabilities/downloads", scope: .profile), profile)
    }

    static func createRequest(_ body: SiloDownloadCreateBody, profile: SiloProfileBinding) -> SiloRequest {
        bound(SiloRequest(.post, "downloads", body: body, scope: .profile), profile)
    }

    static func listRequest(cursor: String?, profile: SiloProfileBinding) -> SiloRequest {
        var query = [URLQueryItem(name: "limit", value: "100")]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return bound(SiloRequest("downloads", query: query, scope: .profile), profile)
    }

    static func statusRequest(id: String, _ body: SiloDownloadStatusBody, profile: SiloProfileBinding) -> SiloRequest {
        bound(SiloRequest(.patch, "downloads/\(id)", body: body, scope: .profile), profile)
    }

    static func deleteRequest(id: String, profile: SiloProfileBinding) -> SiloRequest {
        bound(SiloRequest(.delete, "downloads/\(id)", scope: .profile), profile)
    }

    static func manifestRequest(id: String, profile: SiloProfileBinding) -> SiloRequest {
        bound(SiloRequest("downloads/\(id)/manifest", scope: .profile), profile)
    }

    static func prepareRequest(id: String, profile: SiloProfileBinding) -> SiloRequest {
        bound(SiloRequest(.post, "downloads/\(id)/prepare", scope: .profile), profile)
    }

    /// A subtitle or artwork path from the offline manifest, relative to `/api/v2`.
    static func assetRequest(path: String, profile: SiloProfileBinding) -> SiloRequest {
        bound(SiloRequest(path, scope: .profile), profile)
    }

    static func syncProgressRequest(_ body: SiloProgressSyncBody, profile: SiloProfileBinding) -> SiloRequest {
        bound(SiloRequest(.post, "sync/progress", body: body, scope: .profile), profile)
    }

    /// The manifest's links are absolute paths (`/api/v2/downloads/...`); requests take them relative.
    static func relativePath(_ link: String) -> String? {
        let path = URL(string: link)?.path ?? link
        let prefix = "/api/v2/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    /// Milliseconds: Silo keeps an event only when it is newer than the last, and a whole-second stamp
    /// made a `completed` sent in the same second as its `downloading` look like a repeat (measured).
    static func timestamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    private static func bound(_ request: SiloRequest, _ profile: SiloProfileBinding) -> SiloRequest {
        var request = request
        request.profile = profile
        return request
    }
}

// MARK: Bodies

/// `DownloadCreateBody` for one movie or episode. `expected_revision` 0: the device has no entry
/// for the title yet.
nonisolated struct SiloDownloadCreateBody: Encodable, Sendable {
    let contentId: String
    let episodeId: String?
    let mediaFileId: String?
    let quality: String
    let caps: SiloDownloadCaps
    let expectedRevision = 0

    /// An episode is named under its series, as the contract asks.
    @MainActor
    init(item: MediaItem, quality: String, versionID: String?, capabilities: PlaybackCapabilities) {
        if item.kind == .episode, let series = item.seriesId {
            contentId = series
            episodeId = item.id
        } else {
            contentId = item.id
            episodeId = nil
        }
        mediaFileId = versionID
        self.quality = quality
        caps = SiloDownloadCaps(capabilities)
    }
}

/// `ClientCapabilities`, the flat lists only (`declared`). The engine maps HDR down itself, so it
/// claims HDR on any panel, as the playback start does.
nonisolated struct SiloDownloadCaps: Encodable, Sendable {
    let codecsVideo: [String]
    let codecsAudio: [String]
    let containers: [String]
    let maxResolution = "2160p"
    let hdr = true

    init(_ capabilities: PlaybackCapabilities) {
        codecsVideo = capabilities.videoCodecs
        codecsAudio = capabilities.audioCodecs
        containers = capabilities.videoContainers
    }
}

/// `DownloadStatusBody`.
nonisolated struct SiloDownloadStatusBody: Encodable, Sendable {
    let status: String
    let updatedAt: String
    let revision: Int

    init(status: String, updatedAt: Date, revision: Int) {
        self.status = status
        self.updatedAt = SiloDownloadEncoding.timestamp(updatedAt)
        self.revision = revision
    }
}

/// `ProgressSyncInputBody`. Milliseconds, unlike every other Silo position.
nonisolated struct SiloProgressSyncBody: Encodable, Sendable {
    let items: [SiloProgressSyncItem]
}

nonisolated struct SiloProgressSyncItem: Encodable, Sendable {
    let mediaItemId: String
    let positionMs: Int64
    let durationMs: Int64
    let updatedAt: String

    init(mediaItemId: String, positionMs: Int64, durationMs: Int64, updatedAt: Date) {
        self.mediaItemId = mediaItemId
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.updatedAt = SiloDownloadEncoding.timestamp(updatedAt)
    }
}

// MARK: Answers

/// `DownloadCapability`. Every field optional: only what the app reads.
nonisolated struct SiloDownloadCapabilityDTO: Decodable, Sendable {
    let state: String?
    let enabled: Bool?
    let allowed: Bool?
    let downloadAllowed: Bool?
    let qualityPresets: [String]?
    let prepareAgain: Bool?
    let revokedRemovesLocal: Bool?

    /// `allowed` already folds in `download_allowed` and the demo mode refusal.
    var availability: DownloadAvailability {
        guard enabled == true else { return .off }
        guard allowed ?? downloadAllowed ?? false, !(qualityPresets ?? []).isEmpty else { return .notAllowed }
        return .offered
    }
}

/// `DownloadEntry`.
nonisolated struct SiloDownloadEntryDTO: Decodable, Sendable {
    let id: SiloFlexibleID
    let contentId: String?
    let episodeId: String?
    let mediaFileId: SiloFlexibleID?
    let fileSize: Int64?
    let status: String?
    let revision: Int?
    let deliveryFormat: String?

    var entry: ServerDownloadEntry {
        ServerDownloadEntry(id: id.value, revision: revision ?? 1, status: Self.status(status),
                            fileSize: fileSize, versionID: mediaFileId?.value)
    }

    static func status(_ raw: String?) -> ServerDownloadStatus {
        switch raw {
        case "preparing": .preparing
        case "ready", "queued": .ready
        case "downloading": .downloading
        case "completed": .completed
        case "failed", "cancelled": .failed
        case "revoked": .revoked
        default: .unknown
        }
    }
}

/// The create answer and the list share this shape.
nonisolated struct SiloDownloadPageDTO: Decodable, Sendable {
    let items: SiloList<SiloDownloadEntryDTO>?
    let page: SiloDownloadPageInfoDTO?
}

nonisolated struct SiloDownloadPageInfoDTO: Decodable, Sendable {
    let hasMore: Bool?
    let nextCursor: String?
}

/// `DownloadManifest`, the offline manifest. Only what the local file's description needs.
nonisolated struct SiloOfflineManifestDTO: Decodable, Sendable {
    let mediaFileId: SiloFlexibleID?
    let deliveryFormat: String?
    let fileSize: Int64?
    let container: String?
    let codecVideo: String?
    let resolution: String?
    let hdr: Bool?
    let targetBitrateKbps: Int?
    let audioTracks: SiloList<SiloOfflineAudioTrackDTO>?
    let subtitles: SiloList<SiloOfflineSubtitleDTO>?
    let artworkUrls: SiloOfflineArtworkDTO?
    let type: String?
}

nonisolated struct SiloOfflineAudioTrackDTO: Decodable, Sendable {
    let index: Int
    let language: String?
    let codec: String?
    let channels: Int?
    let title: String?
    let `default`: Bool?
}

nonisolated struct SiloOfflineSubtitleDTO: Decodable, Sendable {
    let language: String?
    let format: String?
    let forced: Bool?
    let hearingImpaired: Bool?
    let external: Bool?
    let fetchUrl: String?
    let title: String?
}

nonisolated struct SiloOfflineArtworkDTO: Decodable, Sendable {
    let poster: String?
    let backdrop: String?
    let seriesPoster: String?
}

/// `ProgressSyncBatchResult`.
nonisolated struct SiloProgressSyncResultDTO: Decodable, Sendable {
    let items: SiloList<SiloProgressSyncItemResultDTO>?
}

nonisolated struct SiloProgressSyncItemResultDTO: Decodable, Sendable {
    let index: Int?
    let status: String?
}

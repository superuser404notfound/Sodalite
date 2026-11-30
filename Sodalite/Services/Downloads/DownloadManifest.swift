import Foundation

/// Where one download stands (Sodalite#81). `missingOnServer` is a complete download whose item the
/// server no longer has: the file stays and keeps playing, the tab says so. `preparing` is a file the
/// server is still making (a Silo remux or transcode); only a server-managed download is ever in it.
enum DownloadState: String, Codable, Sendable {
    case queued, downloading, paused, failed, complete, missingOnServer, preparing

    /// A state a later build adds reads as `failed`, so the download stays listed and Retry works.
    /// 1.1.1 and older read the cases strictly and leave a manifest they cannot read out of the list,
    /// so a `preparing` one is skipped there, as any unreadable manifest is.
    init(from decoder: Decoder) throws {
        self = DownloadState(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .failed
    }
}

/// Original = the file itself through `Items/{id}/Download`; transcode = Jellyfin's progressive fMP4.
enum DownloadRoute: String, Codable, Sendable {
    case original, transcode
}

enum DownloadFailure: String, Codable, Sendable {
    /// 403 or 400 on `Items/{id}/Download`: the user policy forbids downloading, or the item cannot be.
    case notAllowed
    /// 401: the token the task was created with no longer works.
    case unauthorized
    case noSpace
    case network
    case server
}

/// The position a local session last reached, and when it was last reconciled with the server.
struct DownloadLocalProgress: Codable, Sendable, Equatable {
    /// Stored in 100 ns units under this key since 1.0; read and written through `position`.
    var positionTicks: Int64 = 0
    var played: Bool = false
    var lastPlayed: Date?
    var lastSyncedAt: Date?

    var position: Duration {
        get { Duration(hundredNanoseconds: positionTicks) }
        set { positionTicks = newValue.wholeHundredNanoseconds }
    }
}

struct DownloadManifest: Codable, Sendable, Equatable {
    let itemID: String
    let seriesID: String?
    let seasonID: String?
    let quality: StreamingQuality
    let route: DownloadRoute
    let mediaSourceID: String
    let audioStreamIndex: Int?
    /// The PlaySessionId a transcode was started under, so a cancel can kill its encode.
    var playSessionID: String?
    /// A transcode's token-free URL, kept so a restart after a relaunch needs no new PlaybackInfo.
    var transcodeURL: String?
    /// A picked version's own item id, which an original downloads from in place of `itemID`
    /// (Sodalite#200). Nil for a single-version item and for every manifest written before.
    var versionID: String?
    /// The server an item from another server of a combined Home came from, and the user it was
    /// fetched as (Sodalite#202). Nil for the profile's own server and for every manifest written before.
    var originServerID: String?
    var originUserID: String?
    /// Set when the download moved off Silo's compat layer (spec 5.8) and its row has not yet said
    /// that progress no longer syncs. Absent from every other manifest.
    var compatMoveNotice: Bool?
    /// The registry entry of a download the server manages (Silo). Nil, and so absent from the file,
    /// for every Jellyfin download.
    var serverDownload: ServerDownloadRef?
    var mediaFileName: String?
    /// Stream index to sidecar file name inside the item directory.
    var subtitleFiles: [Int: String] = [:]
    var expectedBytes: Int64?
    /// The item's runtime, so a transcode that ended early can be told from a whole one. Stored in
    /// 100 ns units under this key; read and written through `runtime`.
    var runtimeTicks: Int64?
    var receivedBytes: Int64 = 0
    private(set) var state: DownloadState
    var failure: DownloadFailure?
    var progress = DownloadLocalProgress()
    let createdAt: Date

    init(itemID: String, seriesID: String?, seasonID: String?, quality: StreamingQuality,
         route: DownloadRoute, mediaSourceID: String, audioStreamIndex: Int?, playSessionID: String?,
         state: DownloadState, createdAt: Date) {
        self.itemID = itemID
        self.seriesID = seriesID
        self.seasonID = seasonID
        self.quality = quality
        self.route = route
        self.mediaSourceID = mediaSourceID
        self.audioStreamIndex = audioStreamIndex
        self.playSessionID = playSessionID
        self.state = state
        self.createdAt = createdAt
    }

    /// Moves the state along an allowed edge and reports whether it did. A complete download never
    /// goes back into the queue: re-downloading is delete plus a new download.
    /// A finished file is finished, whatever the queue thought meanwhile: a pause or a requeue that
    /// raced the last bytes must not throw the file away.
    mutating func complete() {
        if state == .paused || state == .failed || state == .preparing { transition(to: .queued) }
        if state == .queued { transition(to: .downloading) }
        transition(to: .complete)
        failure = nil
    }

    @discardableResult
    mutating func transition(to next: DownloadState) -> Bool {
        let allowed: Set<DownloadState> = switch state {
        case .queued: [.downloading, .paused, .failed, .preparing]
        // Back to preparing when the server cleaned up a prepared file the transfer still needs.
        case .downloading: [.paused, .failed, .complete, .queued, .preparing]
        case .preparing: [.queued, .failed]
        case .paused: [.queued]
        case .failed: [.queued]
        case .complete: [.missingOnServer]
        case .missingOnServer: [.complete]
        }
        guard allowed.contains(next) else { return false }
        state = next
        if next == .queued { failure = nil }
        return true
    }
}

/// What the player and the offline pages need to know about an item without a server.
///
/// `snapshot.json`: what an item looked like when it was downloaded, the only metadata a download
/// has offline. Written once when the download is created and never rewritten, so a file from an
/// older build stays as that build wrote it.
///
/// A server-managed download (Silo) is the one exception: its file is known only once the server
/// prepared it, so its snapshot is rewritten exactly once then, from the server's package, in the
/// same version 3 format.
///
/// Version 1 (no `version` key, every build up to 1.1.1) holds the Jellyfin item JSON as the server
/// sent it. Version 2 holds `MediaItem` with its playback fields still in Jellyfin's shape. Both are
/// read by `JellyfinLegacySnapshot`. Version 3 holds `MediaItem` and `MediaVersion` in their own
/// `Codable` shapes, which makes those shapes a format on disk. `DownloadSnapshotMigrationTests`
/// pins their fields.
struct DownloadSnapshot: Codable, Sendable {
    /// The same snapshot describing another local file.
    func replacingSource(_ source: MediaVersion) -> DownloadSnapshot {
        DownloadSnapshot(item: item, series: series, season: season, source: source)
    }

    static let currentVersion = 3

    /// The format the file was read in; a snapshot built in memory is the current one.
    let version: Int
    let item: MediaItem
    let series: MediaItem?
    let season: MediaItem?
    /// The version as the LOCAL file carries it. For a transcode that is only the tracks that survived it.
    let source: MediaVersion

    private enum CodingKeys: String, CodingKey {
        case version, item, series, season, source
    }

    init(item: MediaItem, series: MediaItem?, season: MediaItem?, source: MediaVersion) {
        self.init(version: Self.currentVersion, item: item, series: series, season: season, source: source)
    }

    private init(version: Int, item: MediaItem, series: MediaItem?, season: MediaItem?, source: MediaVersion) {
        self.version = version
        self.item = item
        self.series = series
        self.season = season
        self.source = source
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        if version < 3 {
            let legacy = try JellyfinLegacySnapshot(from: decoder, version: version)
            self.init(version: version, item: legacy.item, series: legacy.series, season: legacy.season,
                      source: legacy.source)
        } else {
            self.init(
                version: version,
                item: try container.decode(MediaItem.self, forKey: .item),
                series: try container.decodeIfPresent(MediaItem.self, forKey: .series),
                season: try container.decodeIfPresent(MediaItem.self, forKey: .season),
                source: try container.decode(MediaVersion.self, forKey: .source)
            )
        }
    }

    /// Always the current format: the items are held as `MediaItem` whatever the file was.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentVersion, forKey: .version)
        try container.encode(item, forKey: .item)
        try container.encodeIfPresent(series, forKey: .series)
        try container.encodeIfPresent(season, forKey: .season)
        try container.encode(source, forKey: .source)
    }
}

enum DownloadArtwork: String, CaseIterable, Sendable {
    case poster, backdrop, thumb, seriesPoster

    var fileName: String {
        switch self {
        case .poster: "poster.jpg"
        case .backdrop: "backdrop.jpg"
        case .thumb: "thumb.jpg"
        case .seriesPoster: "series-poster.jpg"
        }
    }
}

struct DownloadedItem: Identifiable, Sendable {
    var manifest: DownloadManifest
    var snapshot: DownloadSnapshot
    let directory: URL

    var id: String { manifest.itemID }

    var mediaURL: URL? {
        manifest.mediaFileName.map { directory.appendingPathComponent($0) }
    }

    func subtitleURL(forStream index: Int) -> URL? {
        manifest.subtitleFiles[index].map { directory.appendingPathComponent($0) }
    }

    func artworkURL(_ kind: DownloadArtwork) -> URL? {
        let url = directory.appendingPathComponent(kind.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

extension DownloadManifest {
    var runtime: Duration? {
        get { runtimeTicks.map(Duration.init(hundredNanoseconds:)) }
        set { runtimeTicks = newValue?.wholeHundredNanoseconds }
    }

    /// The stored `playSessionID` as the handle a transcode kill takes.
    var playSession: PlaybackSessionHandle? { playSessionID.map(PlaybackSessionHandle.init(rawValue:)) }
}

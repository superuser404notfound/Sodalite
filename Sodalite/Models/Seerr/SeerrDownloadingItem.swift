import Foundation

/// One Radarr/Sonarr queue entry as Seerr reports it on `media.downloadStatus` (`DownloadingItem` in
/// `server/lib/downloadtracker.ts`). Seerr fills it on every Media load from its own copy of the queue,
/// refreshed by the `download-sync` job (every minute by default), so it rides along on `/request`
/// with no extra call. Every field is optional: an older or newer Seerr must not break the list decode.
struct SeerrDownloadingItem: Codable, Sendable, Equatable {
    let externalId: Int?
    let size: Double?
    let sizeLeft: Double?
    /// Radarr/Sonarr queue status, lowercased by Seerr: downloading, queued, paused, completed, warning, failed, delay.
    let status: String?
    /// "HH:MM:SS" from the download client; display only, `estimatedCompletionTime` is what the UI counts down.
    let timeLeft: String?
    /// ISO 8601 with milliseconds (JSON.stringify of a JS Date). Kept as a string because the shared
    /// Seerr decoder has no date strategy; read through `estimatedCompletion`.
    let estimatedCompletionTime: String?
    let title: String?
    let downloadId: String?
    let episode: Episode?

    struct Episode: Codable, Sendable, Equatable {
        let seasonNumber: Int?
        let episodeNumber: Int?
    }

    /// Fully downloaded, waiting for (or in) the Radarr/Sonarr import. The size check covers a client
    /// that reports the transfer done (seeding) before Radarr/Sonarr flips the queue status.
    var isCompleted: Bool {
        if status?.lowercased() == "completed" { return true }
        guard let size, size > 0, let sizeLeft else { return false }
        return sizeLeft <= 0
    }

    /// Part of one of `seasons`. An entry without episode info (a season pack) cannot be attributed, so
    /// it may belong to any of them.
    func mayBelong(to seasons: Set<Int>) -> Bool {
        episode?.seasonNumber.map(seasons.contains) ?? true
    }

    var estimatedCompletion: Date? {
        guard let raw = estimatedCompletionTime else { return nil }
        if let date = try? Self.fractional.parse(raw) { return date }
        return try? Self.plain.parse(raw)
    }

    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plain = Date.ISO8601FormatStyle()
}

/// What a request's queue entries add up to, for the badge.
struct SeerrDownloadProgress: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        /// At least one entry is still transferring (or queued/paused in the client).
        case downloading
        /// Every entry finished downloading; Radarr/Sonarr is importing.
        case importing
    }

    let phase: Phase
    /// 0...1, nil when the client reported no sizes yet (queued, magnet resolving).
    let fraction: Double?
    /// Latest completion estimate across entries.
    let eta: Date?

    init?(items: [SeerrDownloadingItem]) {
        guard !items.isEmpty else { return nil }
        phase = items.allSatisfy(\.isCompleted) ? .importing : .downloading
        let total = items.reduce(0) { $0 + max($1.size ?? 0, 0) }
        if total > 0 {
            let left = items.reduce(0) { $0 + min(max($1.sizeLeft ?? 0, 0), max($1.size ?? 0, 0)) }
            fraction = min(max(1 - left / total, 0), 1)
        } else {
            fraction = phase == .importing ? 1 : nil
        }
        eta = items.compactMap(\.estimatedCompletion).max()
    }

    /// Whole percent for display, rounded down: 99.99 % reads "99 %", never a "100 %" that is still
    /// transferring. Only a finished download (importing) shows 100.
    var displayPercent: Int? {
        guard let fraction else { return nil }
        let percent = Int((fraction * 100).rounded(.down))
        return phase == .downloading ? min(percent, 99) : percent
    }

    /// Whole minutes left, rounded up, for the "12 min remaining" line: 0 means under a minute, nil
    /// means nothing to show (importing, no estimate, or the estimate already passed). Minutes, not
    /// seconds: a figure ticking every second on a TV pulls the eye for no gain.
    func remainingMinutes(now: Date) -> Int? {
        guard phase == .downloading, let eta else { return nil }
        let seconds = eta.timeIntervalSince(now)
        guard seconds > 0 else { return nil }
        return seconds < 60 ? 0 : Int((seconds / 60).rounded(.up))
    }
}

extension SeerrMediaInfo {
    /// Queue progress on the regular (non-4K) axis, the one the title badge and the cards follow.
    var downloadProgress: SeerrDownloadProgress? {
        SeerrDownloadProgress(items: downloadStatus ?? [])
    }
}

extension SeerrRequest {
    /// Queue entries that belong to THIS request: the 4K list for a 4K request, and for a series only
    /// the episodes of the seasons it asked for (another request on the same show shares the media).
    var activeDownloads: [SeerrDownloadingItem] {
        let items = (is4k == true ? media?.downloadStatus4k : media?.downloadStatus) ?? []
        guard type == .tv, let seasons, !seasons.isEmpty else { return items }
        let requested = Set(seasons.map(\.seasonNumber))
        return items.filter { $0.mayBelong(to: requested) }
    }

    var downloadProgress: SeerrDownloadProgress? {
        SeerrDownloadProgress(items: activeDownloads)
    }
}

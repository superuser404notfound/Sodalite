import Foundation

/// How long "My Requests" waits before reloading while something is on its way.
///
/// Seerr only learns about the Radarr/Sonarr queues through its `download-sync` job (every 60 s by
/// default, 30 s at the fastest the admin UI offers), so polling faster than that just re-reads the
/// same numbers. An admin can read the job's next run and reload right after it; everyone else polls
/// at Seerr's own web UI rate (15 s, `refreshIntervalHelper.ts`).
enum MyRequestsLiveRefresh {
    /// Non-admin rate, and the admin fallback when the schedule cannot be read.
    static let fallbackDelay: TimeInterval = 15
    /// Nothing in a queue, only Seerr's Processing: an unreleased or still searched title can sit there
    /// for months, and the next change is Seerr's own library scan, so a slow look is enough.
    static let settleDelay: TimeInterval = 120
    /// Margin after the job's start so its queue fetch has landed before we read.
    static let syncGrace: TimeInterval = 3
    static let minDelay: TimeInterval = 3
    static let maxDelay: TimeInterval = 65

    /// Delay before the next reload. `job` is nil for non-admins or when the schedule could not be read.
    static func nextDelay(job: SeerrJob?, now: Date) -> TimeInterval {
        guard let job else { return fallbackDelay }
        if job.running == true { return clamp(syncGrace) }
        if let next = job.nextExecution, next > now {
            return clamp(next.timeIntervalSince(now) + syncGrace)
        }
        if let cron = job.cronSchedule, let period = period(ofCron: cron) {
            return clamp(period)
        }
        return fallbackDelay
    }

    /// Period of the six-field cron shapes Seerr writes for a seconds/minutes job: `*/N * * * * *`,
    /// `0 * * * * *`, `0 */M * * * *`. nil for anything else.
    static func period(ofCron cron: String) -> TimeInterval? {
        let fields = cron.split(separator: " ").map(String.init)
        guard fields.count == 6 else { return nil }
        let seconds = fields[0]
        let minutes = fields[1]
        if minutes == "*" {
            if let step = stepValue(seconds) { return TimeInterval(min(step, 60)) }
            if Int(seconds) != nil { return 60 }
            return nil
        }
        if Int(seconds) != nil, let step = stepValue(minutes) {
            return TimeInterval(step * 60)
        }
        return nil
    }

    /// True when the cached job's next run is still ahead, so it can be reused without another call.
    static func isFresh(_ job: SeerrJob?, now: Date) -> Bool {
        guard let job, job.running != true, let next = job.nextExecution else { return false }
        return next > now
    }

    private static func stepValue(_ field: String) -> Int? {
        guard field.hasPrefix("*/"), let step = Int(field.dropFirst(2)), step > 0 else { return nil }
        return step
    }

    private static func clamp(_ value: TimeInterval) -> TimeInterval {
        min(max(value, minDelay), maxDelay)
    }
}

extension SeerrRequest {
    /// Worth watching live: still open and either in Seerr's processing state or with queue entries.
    var isInFlight: Bool {
        guard status == .approved else { return false }
        if downloadProgress != nil { return true }
        switch mediaStatus {
        case .processing, .unknown, nil: return true
        default: return false
        }
    }

    /// In flight with queue entries: the numbers move between two syncs, so it is worth the fast rate.
    var isDownloading: Bool {
        status == .approved && downloadProgress != nil
    }
}

import Foundation

/// One entry of GET /api/v1/settings/jobs (ADMIN only).
struct SeerrJob: Codable, Sendable, Equatable {
    static let downloadSyncID = "download-sync"

    let id: String
    /// Six-field cron with seconds, e.g. `0 * * * * *` (Seerr's default for download-sync) or `*/30 * * * * *`.
    let cronSchedule: String?
    /// ISO 8601 string (JS Date); read through `nextExecution`.
    let nextExecutionTime: String?
    let running: Bool?

    var nextExecution: Date? {
        guard let raw = nextExecutionTime else { return nil }
        if let date = try? Self.fractional.parse(raw) { return date }
        return try? Self.plain.parse(raw)
    }

    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plain = Date.ISO8601FormatStyle()
}

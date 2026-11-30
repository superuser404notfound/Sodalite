import Foundation

/// One token refresh at a time per client. Silo access tokens live 8 hours, so an Apple TV that
/// slept through one wakes with Home firing six requests at once, all answered 401. They all wait
/// for the same refresh here; six refreshes in a row would rotate the refresh token under each
/// other.
@MainActor
final class SiloTokenRefresher {
    private var inFlight: Task<SiloTokens, Error>?

    var isRefreshing: Bool { inFlight != nil }

    /// Joins the refresh already running, or starts `perform` as the one that runs.
    func refresh(_ perform: @escaping @MainActor () async throws -> SiloTokens) async throws -> SiloTokens {
        if let inFlight { return try await inFlight.value }
        let task = Task { @MainActor in try await perform() }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }
}

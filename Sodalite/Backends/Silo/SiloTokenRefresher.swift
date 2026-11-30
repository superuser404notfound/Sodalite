import Foundation

/// One token refresh at a time per client. Silo access tokens live 8 hours, so an Apple TV that
/// slept through one wakes with Home firing six requests at once, all answered 401. They all wait
/// for the same refresh here; six refreshes in a row would rotate the refresh token under each
/// other.
///
/// A refresh belongs to the identity epoch it started in. A request from a newer session never
/// joins an older session's refresh; it starts its own.
@MainActor
final class SiloTokenRefresher {
    private var inFlight: (epoch: UInt64, task: Task<SiloTokens, Error>)?

    func isRefreshing(epoch: UInt64) -> Bool { inFlight?.epoch == epoch }

    /// Joins the refresh already running for `epoch`, or starts `perform` as the one that runs.
    func refresh(
        epoch: UInt64, _ perform: @escaping @MainActor () async throws -> SiloTokens
    ) async throws -> SiloTokens {
        if let inFlight, inFlight.epoch == epoch { return try await inFlight.task.value }
        let task = Task { @MainActor in try await perform() }
        inFlight = (epoch, task)
        defer { if inFlight?.epoch == epoch { inFlight = nil } }
        return try await task.value
    }
}

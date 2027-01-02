import Foundation

/// The live sessions this app holds open on a Silo. Silo ends one that sends no heartbeat for 45
/// seconds, and an open stream alone does not count, so each is kept alive here until it is closed.
@MainActor
final class SiloLiveSessions {
    private struct Session {
        let profile: SiloProfileBinding
        let release: Bool
        let epoch: UInt64
        /// Sends for this session once the live client stands for another profile or server.
        let snapshot: SiloClient
        var isPaused = false
        var heartbeat: Task<Void, Never>?
    }

    private let client: SiloClient
    private var sessions: [String: Session] = [:]

    init(client: SiloClient) {
        self.client = client
    }

    func open(id: String, profile: SiloProfileBinding, release: Bool, interval: Duration) {
        sessions[id] = Session(profile: profile, release: release, epoch: client.identityEpoch,
                               snapshot: client.reportSnapshot())
        sessions[id]?.heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self, await self.beat(id) else { return }
            }
        }
    }

    /// False once the session is over and needs no more heartbeats.
    private func beat(_ id: String) async -> Bool {
        guard let session = sessions[id] else { return false }
        do {
            try await sender(session).send(SiloLiveTV.heartbeatRequest(id: id, isPaused: session.isPaused,
                                                                       profile: session.profile))
            return true
        } catch let problem as SiloProblem where problem.status == 404 || problem.status == 410 {
            LogTap.shared.note("[Silo] the live session ended on the server (\(problem.code ?? "\(problem.status)"))")
            return false
        } catch {
            // The next one may get through; the server waits three intervals.
            return true
        }
    }

    /// The live client renews the account token, the snapshot cannot, so the live one sends as long as
    /// it is still the session this channel was opened under.
    private func sender(_ session: Session) -> SiloClient {
        client.identityEpoch == session.epoch ? client : session.snapshot
    }

    func holds(_ id: String) -> Bool { sessions[id] != nil }

    /// The player's reports say whether the viewer paused. Silo gives a paused channel's stream back
    /// after its own limit.
    func setPaused(_ isPaused: Bool, id: String) { sessions[id]?.isPaused = isPaused }

    func close(id: String) async throws {
        let session = sessions.removeValue(forKey: id)
        session?.heartbeat?.cancel()
        // A handle a killed launch left behind is closed as the profile of now.
        let request = SiloLiveTV.stopRequest(id: id, release: session?.release ?? false, profile: session?.profile)
        do {
            try await (session.map(sender) ?? client).send(request)
        } catch let problem as SiloProblem where problem.status == 404 || problem.status == 410 {
            // Already over.
        }
    }
}

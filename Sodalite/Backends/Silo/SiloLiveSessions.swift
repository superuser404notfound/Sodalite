import Foundation

/// The live sessions this app holds open on a Silo. Silo ends one that sends no heartbeat for 45
/// seconds, and an open stream alone does not count, so each is kept alive here until it is closed.
@MainActor
final class SiloLiveSessions {
    private struct Session {
        let profile: SiloProfileBinding
        let release: Bool
        let sender: Sender
        var pausedAt: ContinuousClock.Instant?
        /// Set when a heartbeat learned that the session is over. A resume pressed after that no
        /// longer changes how long it had been paused.
        var endedAt: ContinuousClock.Instant?
        var heartbeat: Task<Void, Never>?
    }

    /// Who sends for a session. Taken before the start goes out, so an account switch while it is on
    /// its way does not hand the session to the new account.
    struct Sender {
        fileprivate let epoch: UInt64
        /// Sends once the live client stands for another profile or account.
        fileprivate let snapshot: SiloClient
    }

    private let client: SiloClient
    private var sessions: [String: Session] = [:]

    init(client: SiloClient) {
        self.client = client
    }

    func sender() -> Sender { Sender(epoch: client.accountEpoch, snapshot: client.reportSnapshot()) }

    func open(id: String, profile: SiloProfileBinding, release: Bool, interval: Duration, sender: Sender) {
        sessions[id] = Session(profile: profile, release: release, sender: sender)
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
            try await resolved(session.sender).send(SiloLiveTV.heartbeatRequest(id: id, isPaused: session.pausedAt != nil,
                                                                       profile: session.profile))
            return true
        } catch let problem as SiloProblem where problem.status == 404 || problem.status == 410 {
            sessions[id]?.endedAt = .now
            LogTap.shared.note("[Silo] the live session ended on the server (\(problem.code ?? "\(problem.status)"))")
            return false
        } catch {
            // The next one may get through; the server waits three intervals.
            return true
        }
    }

    /// The live client renews the account token, the snapshot cannot, so the live one sends as long as
    /// it is still the account this channel was opened under. It also knows the address of now.
    private func resolved(_ sender: Sender) -> SiloClient {
        client.accountEpoch == sender.epoch ? client : sender.snapshot
    }

    /// What the server says about a session held here, and how long the viewer had it paused. nil
    /// when it does not answer.
    func state(_ id: String) async -> (session: SiloTVSessionDTO, pausedFor: Duration)? {
        guard let held = sessions[id] else { return nil }
        let pausedFor = held.pausedAt.map { (held.endedAt ?? .now) - $0 } ?? .zero
        let request = SiloLiveTV.sessionRequest(id: id, waitSeconds: nil, profile: held.profile, timeout: 6)
        guard let session = try? await resolved(held.sender).send(request, as: SiloTVSessionDTO.self) else { return nil }
        return (session, pausedFor)
    }

    func holds(_ id: String) -> Bool { sessions[id] != nil }

    /// The player's reports say whether the viewer paused. Silo gives a paused channel's stream back
    /// after its own limit.
    func setPaused(_ isPaused: Bool, id: String) {
        guard let held = sessions[id], held.endedAt == nil, (held.pausedAt != nil) != isPaused else { return }
        sessions[id]?.pausedAt = isPaused ? .now : nil
    }

    func close(id: String) async throws {
        let session = sessions.removeValue(forKey: id)
        session?.heartbeat?.cancel()
        // A handle a killed launch left behind is closed as the profile of now.
        let request = SiloLiveTV.stopRequest(id: id, release: session?.release ?? false, profile: session?.profile)
        do {
            try await (session.map { resolved($0.sender) } ?? client).send(request)
        } catch let problem as SiloProblem where problem.status == 404 || problem.status == 410 {
            // Already over.
        }
    }
}

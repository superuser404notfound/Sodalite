import Foundation

/// The Silo sessions this client opened, with what every report about one needs: the installation
/// it was started on, the profile it belongs to, its next sequence number and its stop id.
///
/// One ledger per backend, so every copy of a reporter (the player's, a pinned stop's) numbers the
/// same session from the same counter.
@MainActor
final class SiloPlaybackLedger {
    struct Session {
        let id: String
        let itemID: String
        let fileID: String
        let installationID: String
        let profile: SiloProfileBinding
        /// Minted once at the open, sent with every stop and every retry of it.
        let stopID: String
        /// The plan's stream token, which also authorizes the plan's sidecars.
        let streamToken: String?
        let delivery: String?
        /// Root-relative or absolute, as the plan wrote it.
        let streamPath: String
        let subtitles: [SiloSubtitleInventoryDTO]
        var lastSequence: Int64 = 0
        var stopStarted = false
        var stopped = false
    }

    private var sessions: [String: Session] = [:]
    /// Open order, newest last: a sidecar or a preview of a file belongs to its newest session.
    private var order: [String] = []

    func open(_ session: Session) {
        sessions[session.id] = session
        order.removeAll { $0 == session.id }
        order.append(session.id)
        // A long binge opens one session per episode; the ones long stopped are of no use.
        while order.count > 32, let oldest = order.first { order.removeFirst(); sessions[oldest] = nil }
    }

    func session(_ id: String) -> Session? { sessions[id] }

    /// The newest session still open for a file.
    func newest(fileID: String) -> Session? {
        order.reversed().lazy.compactMap { self.sessions[$0] }.first { $0.fileID == fileID && !$0.stopped }
    }

    func newest(itemID: String) -> Session? {
        order.reversed().lazy.compactMap { self.sessions[$0] }.first { $0.itemID == itemID && !$0.stopped }
    }

    /// The next number of a session's samples. A 409 for a number does not give it back: the next
    /// sample takes the one after.
    func nextSequence(_ id: String) -> Int64? {
        guard var session = sessions[id] else { return nil }
        session.lastSequence += 1
        sessions[id] = session
        return session.lastSequence
    }

    func markStopStarted(_ id: String) { sessions[id]?.stopStarted = true }
    func markStopFailed(_ id: String) { sessions[id]?.stopStarted = false }
    func markStopped(_ id: String) { sessions[id]?.stopped = true }
}

/// Silo's reports, bound to one profile (the LTM-201 rule). Silo hands one account token to every
/// profile of the account and refreshes it in place, so the token says nothing about whose report
/// it is; the profile does. A report goes out with the headers of the profile its session started
/// under, and only while that is the profile this reporter was taken under, so a report made under
/// profile A never lands in B and a token refresh never stops one.
@MainActor
final class SiloPlaybackReporter: PlaybackReporting {
    private let client: SiloClient
    private let ledger: SiloPlaybackLedger
    private let liveSessions: SiloLiveSessions?
    private let profileID: String?

    init(client: SiloClient, ledger: SiloPlaybackLedger, liveSessions: SiloLiveSessions? = nil, profileID: String?) {
        self.client = client
        self.ledger = ledger
        self.liveSessions = liveSessions
        self.profileID = profileID
    }

    /// The start was the report: `playback/start` registered the session and its position.
    func reportStart(_ event: PlaybackEvent) async throws {}

    func reportProgress(_ event: PlaybackEvent) async throws {
        // A live channel has no position to save; its heartbeat only passes on whether it is paused.
        if let id = event.session?.rawValue, let liveSessions, liveSessions.holds(id) {
            liveSessions.setPaused(event.isPaused, id: id)
            return
        }
        let session = try bound(event)
        guard let sequence = ledger.nextSequence(session.id) else { throw CancellationError() }
        let body = SiloProgressBody(installationId: session.installationID, sequence: sequence,
                                    position: max(0, event.position.inSeconds), isPaused: event.isPaused)
        do {
            _ = try await client.send(SiloPlaybackEncoding.progressRequest(sessionID: session.id, body, profile: session.profile),
                                      as: SiloMutationDTO.self)
        } catch let problem as SiloProblem {
            if problem.status == 409, problem.code == "progress_conflict" {
                // Two samples went out with one number (a pinned copy racing the timer). The higher
                // number wins on the server, and the next sample has one.
                LogTap.shared.note("[Silo] progress sample \(sequence) conflicted, the next one is \(sequence + 1)")
                return
            }
            throw Self.ended(problem) ?? problem
        }
    }

    func reportStop(_ event: PlaybackEvent) async throws {
        // The player closes a live channel through its tuner handle.
        if let id = event.session?.rawValue, liveSessions?.holds(id) == true { return }
        let session = try bound(event)
        guard !session.stopped else { return }
        ledger.markStopStarted(session.id)
        let sequence = ledger.nextSequence(session.id)
        let body = SiloStopBody(installationId: session.installationID, stopId: session.stopID,
                                sequence: sequence, position: max(0, event.position.inSeconds),
                                isPaused: event.isPaused)
        try await stop(session, body)
    }

    /// The session's end without a final sample, for one nobody stopped: a route opened but never
    /// played, one a reload replaced. Its resume point stays what the reports wrote. Silo has no
    /// separate encode to kill; its stop ends the transcode.
    func stopTranscode(_ handle: PlaybackSessionHandle) async throws {
        guard let session = ledger.session(handle.rawValue), session.profile.id == profileID,
              !session.stopStarted, !session.stopped else { return }
        ledger.markStopStarted(session.id)
        try await stop(session, SiloStopBody(installationId: session.installationID, stopId: session.stopID,
                                             sequence: nil, position: nil, isPaused: nil))
    }

    private func stop(_ session: SiloPlaybackLedger.Session, _ body: SiloStopBody) async throws {
        do {
            _ = try await client.send(SiloPlaybackEncoding.stopRequest(sessionID: session.id, body, profile: session.profile),
                                      as: SiloMutationDTO.self)
            ledger.markStopped(session.id)
        } catch let problem as SiloProblem where problem.status == 404 || problem.status == 410 {
            // Already over on the server: nothing left to stop.
            ledger.markStopped(session.id)
        } catch {
            // Never arrived, or no answer came back. A later stop or release sends the same stop id,
            // which the server takes as the same stop either way.
            ledger.markStopFailed(session.id)
            throw error
        }
    }

    /// The session this event reports on, when it is this reporter's to report. A session this
    /// client did not open, or one of another profile, is dropped the way a report without a bound
    /// reporter always was.
    private func bound(_ event: PlaybackEvent) throws -> SiloPlaybackLedger.Session {
        guard let handle = event.session, let session = ledger.session(handle.rawValue),
              let profileID, session.profile.id == profileID else {
            throw CancellationError()
        }
        return session
    }

    /// Silo's answers for a session that is over. The two 410s mean leave: the long pause and an
    /// administrator's end (with the server's words). A 404 is a session the server no longer knows
    /// (a restart, an idle expiry), which the protocol recovers with a new attempt at the saved
    /// position (`playback-protocol-v3.md` §2.5, §6.2).
    static func ended(_ problem: SiloProblem) -> PlaybackSessionEnded? {
        switch (problem.status, problem.code) {
        case (410, "playback_session_paused_timeout"): .expired
        case (410, _): .ended(message: problem.detail)
        case (404, _): .lost
        default: nil
        }
    }
}

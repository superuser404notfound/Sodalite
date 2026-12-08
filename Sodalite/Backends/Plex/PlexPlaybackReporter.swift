import Foundation

/// The Plex sessions this backend opened, with what every timeline report of one needs: the item,
/// its length, the token of the profile it started under, and how long it has played.
///
/// One ledger per backend, so every copy of a reporter (the player's, a pinned stop's) adds to the
/// same session.
@MainActor
final class PlexPlaybackLedger {
    struct Session {
        /// `X-Plex-Session-Identifier`, one UUID per load.
        let id: String
        let itemID: String
        let partKey: String
        let durationMs: Int?
        /// The server token of the profile that opened it. Every report carries this one, never the
        /// token the client holds when the report is sent.
        let token: String
        var lastTimeMs: Int?
        var lastState: PlexPlaybackEncoding.State?
        var lastReportAt: ContinuousClock.Instant?
        var playedMs = 0
        var stopped = false
    }

    private var sessions: [String: Session] = [:]
    /// Open order, newest last.
    private var order: [String] = []

    func open(_ session: Session) {
        sessions[session.id] = session
        order.removeAll { $0 == session.id }
        order.append(session.id)
        // A binge opens one session per episode; the ones long stopped are of no use.
        while order.count > 32, let oldest = order.first { order.removeFirst(); sessions[oldest] = nil }
    }

    func session(_ id: String) -> Session? { sessions[id] }

    /// Writes down a report about to go out and answers the `playbackTime` it carries: what the
    /// session played since the last report counts only while it was playing.
    func note(_ id: String, state: PlexPlaybackEncoding.State, timeMs: Int,
              now: ContinuousClock.Instant = .now) -> Int {
        guard var session = sessions[id] else { return 0 }
        if session.lastState == .playing, let last = session.lastReportAt {
            session.playedMs += Int(((now - last).inSeconds * 1000).rounded())
        }
        session.lastState = state
        session.lastReportAt = now
        session.lastTimeMs = timeMs
        if state == .stopped { session.stopped = true }
        sessions[id] = session
        return session.playedMs
    }

    func markStopped(_ id: String) { sessions[id]?.stopped = true }
    func markStopFailed(_ id: String) { sessions[id]?.stopped = false }
}

/// Plex's reports: `:/timeline` for start, progress and stop, under the session's own identifier
/// and with the token of the profile it started under (the LTM-201 rule). A session this backend
/// did not open is dropped, the way a report without a bound reporter always was.
@MainActor
final class PlexPlaybackReporter: PlaybackReporting {
    private let client: PlexClient
    private let ledger: PlexPlaybackLedger

    init(client: PlexClient, ledger: PlexPlaybackLedger) {
        self.client = client
        self.ledger = ledger
    }

    func reportStart(_ event: PlaybackEvent) async throws {
        try await send(event, state: .playing)
    }

    func reportProgress(_ event: PlaybackEvent) async throws {
        try await send(event, state: event.isPaused ? .paused : .playing)
    }

    func reportStop(_ event: PlaybackEvent) async throws {
        let session = try bound(event)
        guard !session.stopped else { return }
        do {
            try await send(event, state: .stopped)
        } catch is PlaybackSessionEnded {
            // Over on the server already: nothing left to stop.
        } catch {
            ledger.markStopFailed(session.id)
            throw error
        }
    }

    /// The end of a session nobody stopped (a reload replaced it), at the last position it reported.
    /// One that never reported has nothing on the server to end. A direct play has no transcode.
    func stopTranscode(_ handle: PlaybackSessionHandle) async throws {
        guard let session = ledger.session(handle.rawValue), !session.stopped, let time = session.lastTimeMs else { return }
        let played = ledger.note(session.id, state: .stopped, timeMs: time)
        do {
            _ = try await timeline(session, state: .stopped, timeMs: time, playedMs: played)
        } catch {
            // Never arrived: a later stop or release may try again.
            ledger.markStopFailed(session.id)
            throw error
        }
    }

    private func send(_ event: PlaybackEvent, state: PlexPlaybackEncoding.State) async throws {
        let session = try bound(event)
        if state != .stopped, session.stopped { throw CancellationError() }
        let time = Int(max(0, event.position.inSeconds) * 1000)
        let played = ledger.note(session.id, state: state, timeMs: time)
        let answer = try await timeline(session, state: state, timeMs: time, playedMs: played)
        if let code = answer?.terminationCode {
            LogTap.shared.note("[Plex] the server ended session \(session.id) (\(code))")
            ledger.markStopped(session.id)
            throw PlaybackSessionEnded.ended(message: answer?.terminationText)
        }
    }

    private func timeline(_ session: PlexPlaybackLedger.Session, state: PlexPlaybackEncoding.State,
                          timeMs: Int, playedMs: Int) async throws -> PlexTimelineAnswerDTO? {
        let request = PlexPlaybackEncoding.timelineRequest(
            itemID: session.itemID, state: state, time: timeMs, duration: session.durationMs,
            playbackTime: playedMs, sessionID: session.id)
        let data = try await client.reportSnapshot(token: session.token).sendData(request)
        // An answer without a body, or one that does not read, ends nothing.
        let answer: PlexContainer<PlexTimelineAnswerDTO>? = try? await HTTPClient.decodeValue(from: data, using: PlexClient.decoder)
        return answer?.mediaContainer
    }

    private func bound(_ event: PlaybackEvent) throws -> PlexPlaybackLedger.Session {
        guard let handle = event.session, let session = ledger.session(handle.rawValue),
              session.itemID == event.itemID else { throw CancellationError() }
        return session
    }
}

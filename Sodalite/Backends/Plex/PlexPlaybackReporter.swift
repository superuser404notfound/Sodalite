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
        /// The server token of the profile that opened it, or the renewal of it a report went out
        /// under. Reports never take the token of another profile the client holds by then.
        var token: String
        /// A transcoder session under the same id: it is pinged while paused and stopped on its own.
        var isTranscode = false
        /// A track: its reports say `type=music`.
        var isMusic = false
        /// A tuned live session: its reports name the program (`ratingKey`) and the session path
        /// (`key`) instead of the channel the player plays.
        var live: (ratingKey: String, key: String)?
        var transcodeStopped = false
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

    /// The newest session that plays `itemID`.
    func newest(itemID: String) -> Session? {
        order.reversed().lazy.compactMap { self.sessions[$0] }.first { $0.itemID == itemID }
    }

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

    /// The token a report of `id` goes out under: the client's own while it still stands for the
    /// session's profile (the same token or a renewal of it, which is then written down), else the
    /// token the session holds. So a renewal mid-play carries the reports on, and a switch to
    /// another profile still leaves them in the profile that played (LTM-201).
    func reportToken(_ id: String, client: PlexClient) -> String? {
        guard let session = sessions[id] else { return nil }
        guard let current = client.currentToken(sameProfileAs: session.token) else { return session.token }
        if current != session.token { sessions[id]?.token = current }
        return current
    }

    /// Sends a request of session `id` under `reportToken`. A snapshot asks for no refetch, so a 401
    /// because the profile's token was renewed while it was on the way goes out once more with the
    /// renewal.
    func sendReport(_ request: PlexRequest, session id: String, client: PlexClient) async throws -> Data {
        guard let token = reportToken(id, client: client) else { throw CancellationError() }
        do {
            return try await client.reportSnapshot(token: token).sendData(request)
        } catch APIError.unauthorized {
            guard let renewed = reportToken(id, client: client), renewed != token else {
                throw APIError.unauthorized(message: nil)
            }
            return try await client.reportSnapshot(token: renewed).sendData(request)
        }
    }
    func markStopFailed(_ id: String) { sessions[id]?.stopped = false }

    /// Answers whether the transcoder of `id` still needs its stop, and writes down that it got one.
    func takeTranscodeStop(_ id: String) -> Bool {
        guard let session = sessions[id], session.isTranscode, !session.transcodeStopped else { return false }
        sessions[id]?.transcodeStopped = true
        return true
    }
}

/// Plex's reports: `:/timeline` for start, progress and stop, under the session's own identifier
/// and with the token of the profile it started under (the LTM-201 rule). A session this backend
/// did not open is dropped, the way a report without a bound reporter always was.
///
/// Under a transcode the same reports drive the transcoder too: a pause starts the keep-alive
/// pings, a play ends them, and a stop ends them and then stops the transcoder.
@MainActor
final class PlexPlaybackReporter: PlaybackReporting {
    private let client: PlexClient
    private let ledger: PlexPlaybackLedger
    private let keepAlive: PlexTranscodeKeepAlive

    init(client: PlexClient, ledger: PlexPlaybackLedger, keepAlive: PlexTranscodeKeepAlive) {
        self.client = client
        self.ledger = ledger
        self.keepAlive = keepAlive
    }

    func reportStart(_ event: PlaybackEvent) async throws {
        try await send(event, state: .playing)
    }

    func reportProgress(_ event: PlaybackEvent) async throws {
        try await send(event, state: event.isPaused ? .paused : .playing)
    }

    func reportStop(_ event: PlaybackEvent) async throws {
        let session = try bound(event)
        keepAlive.end(session.id)
        guard !session.stopped else { return }
        do {
            try await send(event, state: .stopped)
        } catch is PlaybackSessionEnded {
            // Over on the server already: nothing left to stop.
        } catch {
            ledger.markStopFailed(session.id)
            await stopTranscoder(session)
            throw error
        }
        await stopTranscoder(session)
    }

    /// The end of a session nobody stopped (a reload replaced it, or the teardown's kill after its
    /// stop), at the last position it reported. One that never reported has no timeline to end, but
    /// its transcoder may run all the same.
    func stopTranscode(_ handle: PlaybackSessionHandle) async throws {
        guard let session = ledger.session(handle.rawValue) else { return }
        keepAlive.end(session.id)
        var failure: Error?
        if !session.stopped, let time = session.lastTimeMs {
            let played = ledger.note(session.id, state: .stopped, timeMs: time)
            do {
                _ = try await timeline(session, state: .stopped, timeMs: time, playedMs: played)
            } catch {
                // Never arrived: a later stop or release may try again.
                ledger.markStopFailed(session.id)
                failure = error
            }
        }
        await stopTranscoder(session)
        if let failure { throw failure }
    }

    private func send(_ event: PlaybackEvent, state: PlexPlaybackEncoding.State) async throws {
        let session = try bound(event)
        if state != .stopped, session.stopped { throw CancellationError() }
        if session.isTranscode, state != .stopped { holdTranscoder(session, paused: state == .paused) }
        let time = Int(max(0, event.position.inSeconds) * 1000)
        let played = ledger.note(session.id, state: state, timeMs: time)
        let answer = try await timeline(session, state: state, timeMs: time, playedMs: played)
        if let code = answer?.terminationCode {
            LogTap.shared.note("[Plex] the server ended session \(session.id) (\(code))")
            keepAlive.end(session.id)
            ledger.markStopped(session.id)
            throw PlaybackSessionEnded.ended(message: answer?.terminationText)
        }
    }

    /// Pings while paused, under the session's own token like its reports.
    private func holdTranscoder(_ session: PlexPlaybackLedger.Session, paused: Bool) {
        guard paused else {
            keepAlive.end(session.id)
            return
        }
        let id = session.id
        keepAlive.paused(id) { [client, ledger] in
            // Best effort: a missed ping costs nothing the next one does not make up.
            _ = try? await ledger.sendReport(PlexTranscode.pingRequest(session: id), session: id, client: client)
        }
    }

    /// `transcode/universal/stop`, once per session and after its stopped timeline. Best effort: the
    /// server ends an idle transcoder by itself, so a failure is only logged.
    private func stopTranscoder(_ session: PlexPlaybackLedger.Session) async {
        guard ledger.takeTranscodeStop(session.id) else { return }
        do {
            _ = try await ledger.sendReport(PlexTranscode.stopRequest(session: session.id), session: session.id, client: client)
        } catch {
            LogTap.shared.note("[Plex] transcoder stop failed: \(error.localizedDescription)")
        }
    }

    private func timeline(_ session: PlexPlaybackLedger.Session, state: PlexPlaybackEncoding.State,
                          timeMs: Int, playedMs: Int) async throws -> PlexTimelineAnswerDTO? {
        let request = PlexPlaybackEncoding.timelineRequest(
            itemID: session.live?.ratingKey ?? session.itemID, state: state, time: timeMs, duration: session.durationMs,
            playbackTime: playedMs, sessionID: session.id, isMusic: session.isMusic, liveKey: session.live?.key)
        let data = try await ledger.sendReport(request, session: session.id, client: client)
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

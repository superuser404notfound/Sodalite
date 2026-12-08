import Foundation
import AetherEngine

extension PlayerViewModel {

    /// Sodalite#81: every position the server would get also lands in the manifest, online or not.
    func recordLocalProgress(position: Duration, played: Bool) {
        guard let local = localDownload, let store = downloadStore, position > .zero || played else { return }
        let now = Date()
        try? store.update(itemID: local.id) {
            $0.progress.position = played ? .zero : position
            $0.progress.played = $0.progress.played || played
            $0.progress.lastPlayed = now
        }
    }

    /// Position from playbackTime (survives player.stop(), unlike player.currentTime). Falls back to
    /// resumePosition only when playbackTime == 0; NOT max(playhead, resumePosition), which clamped a
    /// rewind past the resume point back up so Jellyfin never recorded it.
    var currentPosition: Duration {
        Self.reportedPosition(playbackTime: playbackTime, resume: resumePosition)
    }

    nonisolated static func reportedPosition(playbackTime: Double, resume: Duration) -> Duration {
        let playhead = Duration.playhead(seconds: playbackTime)
        return playhead > .zero ? playhead : resume
    }

    /// The session the reports of what plays now belong to. Kept while item, version and server
    /// session stay, rebuilt when one of them changes. Start and progress ask `playbackService`
    /// when they are made, as they always did.
    var playbackSession: PlaybackSession {
        let handle = playSessionID.map(PlaybackSessionHandle.init(rawValue:))
        if let current = currentPlaybackSession,
           current.describes(itemID: item.id, versionID: mediaSourceID, handle: handle) {
            return current
        }
        let session = PlaybackSession(itemID: item.id, versionID: mediaSourceID, handle: handle) { [weak self] in
            self?.playbackService
        }
        currentPlaybackSession = session
        return session
    }

    /// The playhead sits where the episode is over as far as the viewer is concerned: at or past the
    /// outro marker, or inside the no-marker end window. Live has no end to reach.
    var hasReachedEndOfContent: Bool {
        guard !isLiveSession, hasStartedPlaying else { return false }
        return NextEpisodePolicy.isInsideTriggerWindow(
            outroStartSeconds: outroSegment?.startSeconds,
            sourceTime: itemSourceTime,
            remainingSeconds: effectiveDuration > 0 ? effectiveDuration - playbackTime : .infinity
        )
    }

    /// What a stop report should carry, given where the playhead is. See `PlaybackCompletionReport`:
    /// Jellyfin files an item as played from this number alone, and an outro marker on a show with
    /// minutes of credits sits below the line it compares against.
    var completionAwarePosition: Duration {
        PlaybackCompletionReport.position(
            playhead: currentPosition,
            runtime: item.runtime,
            reachedEndOfContent: hasReachedEndOfContent
        )
    }

    /// Trakt sees the same session the server does: start, pause and stop, never live TV.
    func traktScrobble(_ action: TraktEndpoint.ScrobbleAction, position: Duration) {
        guard !isLiveSession else { return }
        if action == .stop {
            guard traktScrobbleState?.itemID == item.id else { return }
            traktScrobbleState = nil
        } else {
            traktScrobbleState = (item.id, action == .start)
        }
        let trakt = DependencyContainer.shared.trakt
        trakt.scrobble(action, item: item, position: position)
        if action == .stop { trakt.syncAfterPlayback() }
    }

    func reportStart() async {
        guard !hasReportedStart else { return }
        hasReportedStart = true
        let position = currentPosition
        traktScrobble(.start, position: position)
        do {
            try await playbackSession.start(at: position, method: activePlayMethod)
        } catch {
            #if DEBUG
            print("[SessionReport] Start FAILED: \(error)")
            #endif
        }
    }

    /// `whileHeld` is for the one report that belongs to the suspension itself, the position sent on
    /// the way out (`progressReportsHeldForSuspension`).
    /// `allowsZero` is for the restart, whose whole point is to move the resume point to 0.
    func reportProgress(whileHeld: Bool = false, allowsZero: Bool = false) async {
        // The item is the movie while a pre-roll plays, and nothing about the movie happened yet.
        guard !isPlayingPreroll else { return }
        guard whileHeld || !progressReportsHeldForSuspension || isPlaying else { return }
        let position = currentPosition
        guard position > .zero || allowsZero else { return } // Don't report position 0
        recordLocalProgress(position: position, played: false)
        if hasReportedStart, let state = traktScrobbleState, state.itemID == item.id, state.playing != isPlaying {
            traktScrobble(isPlaying ? .start : .pause, position: position)
        }
        // Taken before the await: a rung, track or episode switch can replace the session while this
        // report is on the wire, and the old one's "gone" answer is about the old one.
        let session = playbackSession
        do {
            try await session.progress(at: position, isPaused: !isPlaying, method: activePlayMethod)
        } catch let ended as PlaybackSessionEnded {
            serverEndedSession(ended, session: session)
        } catch {
            #if DEBUG
            print("[SessionReport] Progress FAILED: \(error)")
            #endif
        }
    }

    /// The server answered a report with "this session is over".
    ///
    /// A session the server lost (a restart, an idle expiry after the reports were held in the
    /// background) is recovered the way Silo's protocol has a client do it: one new attempt at the
    /// current position, through the reopen a rung switch takes, paused again if the viewer was
    /// paused. If that reopen fails, the player leaves with the notice below.
    ///
    /// The two ends are left. Silo ends a session paused longer than its limit (15 minutes by
    /// default), and its protocol has a client that lists `paused_timeout_v1` leave playback with its
    /// own notice and never start a fresh session at the same position; the player stops at once (so
    /// PiP, the lock screen and Control Center have nothing dead to resume) and the host closes with
    /// the notice. The server kept the resume point, so Resume continues there. An administrator's end
    /// says the server's own words.
    func serverEndedSession(_ ended: PlaybackSessionEnded, session: PlaybackSession) {
        guard !isTearingDown, !isLiveSession, serverEndedNotice == nil else { return }
        guard session === currentPlaybackSession else {
            LogTap.shared.note("[Session] a replaced session was gone on the server; the current one plays on")
            return
        }
        switch ended {
        case .lost:
            // Capped: a server that keeps forgetting sessions would otherwise get a fresh one forever.
            guard lostRecoveriesThisItem < Self.lostRecoveriesPerItem,
                  lostRecoveriesThisLaunch < Self.lostRecoveriesPerLaunch else {
                leavePlayback(notice: Self.serverEndedDefaultNotice)
                return
            }
            lostRecoveriesThisItem += 1
            lostRecoveriesThisLaunch += 1
            LogTap.shared.note("[Session] the server lost the session at \(String(format: "%.1f", playbackTime))s, "
                               + "starting a new one there")
            let wasPlaying = isPlaying
            reopenServerSession(log: "[Session] reopen after the server lost the session", quality: nil,
                                audioStreamIndex: playingJellyfinAudioStreamIndex)
            // Set after the reopen: its session reset would clear them. The load runs in a task.
            recoversLostSession = true
            pausesAfterReopen = !wasPlaying
        case .expired:
            leavePlayback(notice: String(localized: "player.notice.pausedTooLong",
                                         defaultValue: "Paused too long, so the server ended playback."))
        case .ended(let message):
            let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            leavePlayback(notice: trimmed.isEmpty ? Self.serverEndedDefaultNotice : trimmed)
        }
    }

    /// One recovery per item, three per player launch; past that the player leaves.
    static let lostRecoveriesPerItem = 1
    static let lostRecoveriesPerLaunch = 3

    static var serverEndedDefaultNotice: String {
        String(localized: "player.notice.serverEnded", defaultValue: "The server ended playback.")
    }

    /// The server refused the stream with HTTP `status`. When the backend says no retry changes that
    /// (Plex's paywall on remote playback), the player leaves with the backend's notice instead of the
    /// error screen, a replaced-item lookup or any retry. Returns whether it left.
    func leavesForRefusedStream(status: Int?) -> Bool {
        guard let status, !isLiveSession, !isLocalSession, !isTearingDown, serverEndedNotice == nil,
              let route = openedRoute,
              let notice = playbackService.notice(forRefusal: status, of: route) else { return false }
        leavePlayback(notice: notice)
        return true
    }

    /// The HTTP status the engine's request for the stream was refused with. Only that refusal is
    /// about the route; an `APIError` from our own requests (the offer, a re-ask) is about another URL.
    nonisolated static func refusedStatus(engineInfo: PlaybackErrorInfo?) -> Int? {
        guard engineInfo?.kind == .sourceRefused else { return nil }
        return engineInfo?.underlyingCode
    }

    /// Stops the player and hands the host its notice to close with.
    func leavePlayback(notice: String, log: String? = nil) {
        LogTap.shared.note(log ?? "[Session] the server ended the session at \(String(format: "%.1f", playbackTime))s, leaving")
        serverEndedNotice = notice
        stopPlayback()
        onServerEndedPlayback?(notice)
    }

    /// Sends one stop report and tells the rest of the app about it. Every session close ends here
    /// (audit PCORE-R201), so the notification shape and the shelf refresh cannot drift again.
    /// `session` is already pinned to the reporter the stop goes through.
    @MainActor static func deliverStop(
        _ session: PlaybackSession, at position: Duration, method: PlayMethod?, liveTuner: LiveTunerHandle?,
        seriesID: String?, serverID: String?, refreshesShelf: Bool = true
    ) async {
        do {
            try await session.stop(at: position, method: method, liveTuner: liveTuner)
            // Payload lets detail/Home patch this item's resume position in
            // place, race-free, instead of re-fetching (issue #24). The series and server ids let Home
            // bring a hidden show back and name the right server on a combined Home.
            var userInfo: [String: Any] = [
                PlaybackProgressKey.itemID: session.itemID,
                PlaybackProgressKey.position: position
            ]
            userInfo[PlaybackProgressKey.seriesID] = seriesID
            userInfo[PlaybackProgressKey.serverID] = serverID
            NotificationCenter.default.post(name: .playbackProgressDidChange, object: nil, userInfo: userInfo)
            // Inside the do: a failed report means the server never learned the new
            // position, so the shelf has nothing new to fetch.
            // Not at an auto-advance seam: Home defers its reload there on purpose (#12).
            if refreshesShelf { TopShelfRefresher.invalidate() }
        } catch {
            #if DEBUG
            print("[SessionReport] Stop FAILED: \(error)")
            #endif
        }
    }

    func startProgressReporting() {
        progressTimer?.cancel()
        progressTimer = nil
        // Every caller reaches this across an await (reportStart), and stopPlayback may have run in
        // that gap: a timer armed now would outlive the session and keep rewriting its position.
        guard !isTearingDown else { return }
        progressTimer = Task { [weak self] in
            // Wait for the first time update, then report so short views track.
            var delay: Duration = .seconds(2)
            while !Task.isCancelled {
                try? await Task.sleep(for: delay)
                delay = .seconds(10)
                guard !Task.isCancelled else { return }
                // Re-resolved per tick, so the timer never keeps a dismissed view model alive.
                guard let self, !self.isTearingDown else { return }
                // A scheduled night mode switches by the hour, mid-film included (AetherEngine#923).
                self.applyAudioShaping()
                await self.reportProgress()
            }
        }
    }

    /// Report progress on pause/seek. Task handle is tracked so stopPlayback()
    /// can cancel an orphaned report after dismiss on a slow CDN.
    func reportProgressIfNeeded() {
        progressReportOnDemandTask?.cancel()
        progressReportOnDemandTask = Task { @MainActor [weak self] in
            await self?.reportProgress()
        }
    }

    func stopProgressReporting() {
        progressTimer?.cancel()
        progressTimer = nil
    }

    /// Sodalite#184: asks the server whether another client played this item while the session was
    /// suspended. nil when there is no answer in time: a television that just woke may not have its
    /// network back yet, and the viewer is looking at the player while this runs.
    func serverMovedOnWhileSuspended(since suspendedAt: Date, position: Duration) async -> Bool? {
        guard let service = itemService as? UserItemDataServing else { return nil }
        let itemID = item.id
        let userID = userID
        let server = await withTaskGroup(of: UserItemData?.self) { group in
            group.addTask { try? await service.userData(itemID: itemID, userID: userID) }
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let server else { return nil }
        return SuspendedSessionReturn.serverMovedOn(server: server, suspendedAt: suspendedAt,
                                                    position: position)
    }
}

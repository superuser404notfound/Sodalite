import Foundation
import AetherEngine

extension PlayerViewModel {

    /// Resolves the successor once per session, right after the first frame.
    ///
    /// Deliberately not gated on the end window any more: fast-forwarding or scrubbing to 100% skips
    /// that window entirely, so `nextEpisode` stayed nil and end-of-media routed like end-of-content,
    /// closing the player instead of advancing (Sodalite#67). One small item query per episode buys a
    /// successor that is ready however the playhead reaches the end.
    func resolveNextEpisode() {
        guard !hasFetchedNextEpisode else { return }

        // Shuffle/play queue: next item is the next queue entry, resolved synchronously. Must run before the seriesId guard (queue items are often movies, no seriesId). Queue exhausted -> nextEpisode stays nil and the engine's .idle handler dismisses.
        if isQueuePlayback {
            hasFetchedNextEpisode = true
            let nextIdx = queueIndex + 1
            if playQueue.indices.contains(nextIdx) {
                nextEpisode = playQueue[nextIdx]
            }
            return
        }

        guard item.seriesId != nil else { return }

        hasFetchedNextEpisode = true
        // Sodalite#81: while the server answers it names the successor, as for any session, and a
        // downloaded one then plays from the device. Offline only a downloaded immediate successor
        // continues a local session.
        if isLocalSession, serverReachability() != .reachable {
            if let store = downloadStore,
               let local = Self.nextDownloadedEpisode(
                   after: item, in: store.items.values.filter { store.completedItem($0.id) != nil }) {
                nextEpisode = local.snapshot.item
            }
            return
        }
        Task { await fetchNextEpisode() }
    }

    static func nextDownloadedEpisode(after item: MediaItem, in pool: [DownloadedItem]) -> DownloadedItem? {
        guard let series = item.seriesId, let season = item.parentIndexNumber else { return nil }
        guard let index = item.indexNumber else {
            // A date-based show (no episode numbers) has no gap to detect offline: the next air date
            // that is on the device is the one to play, which is what a week downloaded for a trip
            // wants.
            let sameSeason = pool.filter {
                $0.snapshot.item.seriesId == series && $0.snapshot.item.parentIndexNumber == season
            }
            guard let next = EpisodeSuccession.next(after: item, in: sameSeason.map(\.snapshot.item)) else { return nil }
            return sameSeason.first { $0.snapshot.item.id == next.id }
        }
        // Only the IMMEDIATE successor: with E1 and E5 downloaded, E1 must not skip to E5. Without a
        // server nothing says whether a season has more episodes, so a season boundary is never
        // crossed offline; online the server names the successor and it plays from the device when
        // it is downloaded (see resetSessionState).
        return pool.first {
            $0.snapshot.item.seriesId == series && $0.snapshot.item.parentIndexNumber == season
                && $0.snapshot.item.indexNumber == index + 1
        }
    }


    private func fetchNextEpisode() async {
        guard let seriesID = item.seriesId else { return }

        // Snapshot identifiers up front in case `item` mutates mid-await.
        let current = item
        let currentID = item.id

        // Strict physical ordering, see EpisodeSuccession. An episode without an index still has a
        // successor there when it carries an air date (date-based shows).
        guard EpisodeSuccession.canAdvance(from: item) else { return }

        do {
            // A card that names its season by number only (Silo) reads the season list first.
            var knownSeasons: [MediaItem]?
            if current.seasonId == nil, current.parentIndexNumber != nil {
                knownSeasons = try await playbackService.getSeasons(seriesID: seriesID, userID: userID)
            }
            guard let currentSeasonID = EpisodeSuccession.seasonID(of: current, in: knownSeasons ?? []) else { return }

            let episodes = try await playbackService.getEpisodes(
                seriesID: seriesID, seasonID: currentSeasonID, userID: userID
            )
            if let candidate = EpisodeSuccession.next(after: current, in: episodes) {
                // Episode may have been switched via the picker mid-fetch; a stale result would seed the OLD episode's successor.
                guard item.id == currentID else { return }
                nextEpisode = candidate
                return
            }

            let seasons: [MediaItem]
            if let knownSeasons {
                seasons = knownSeasons
            } else {
                seasons = try await playbackService.getSeasons(seriesID: seriesID, userID: userID)
            }
            guard let nextSeason = EpisodeSuccession.season(after: currentSeasonID, in: seasons) else { return }

            let nextSeasonEpisodes = try await playbackService.getEpisodes(
                seriesID: seriesID, seasonID: nextSeason.id, userID: userID
            )
            if let firstEpisode = EpisodeSuccession.first(in: nextSeasonEpisodes) {
                guard item.id == currentID else { return }
                nextEpisode = firstEpisode
            }
        } catch {
            #if DEBUG
            print("[NextEpisode] Fetch failed: \(error)")
            #endif
        }
    }

    /// Warms the successor's source shortly before the switch (AetherEngine#551).
    ///
    /// Two costs sit at that seam and this removes both. The switch drops the cached PlaybackInfo,
    /// so the next episode asks the server for it again while the viewer waits, and the engine then
    /// opens a cold source, which on a non-fast-start MP4 is two to three sequential round trips
    /// before the first sample read. Fetching the response here keeps it for the switch, and the URL
    /// it yields is warmed on the same pass.
    ///
    /// Not armed when the successor is first known, which is at the first frame: a PlaybackInfo
    /// response would be forty minutes old by the time it was used, and the warmed bytes would sit
    /// in memory for all of it. `successorWarmLeadSeconds` is where that trade is written down.
    func warmSuccessorIfDue(remainingSeconds: Double) {
        guard !hasWarmedSuccessor, !isLiveSession, let next = nextEpisode else { return }
        guard NextEpisodePolicy.shouldWarmSuccessor(
            outroStartSeconds: outroSegment?.startSeconds,
            sourceTime: itemSourceTime,
            remainingSeconds: remainingSeconds
        ) else { return }
        hasWarmedSuccessor = true
        Task { [weak self] in await self?.warmSuccessor(next) }
    }

    func warmSuccessor(_ next: MediaItem) async {
        // A downloaded successor needs no PlaybackInfo and no stream to warm.
        if downloadStore?.completedItem(next.id) != nil { return }
        // Read once, before the await: a rung picked while this is in flight must not relabel a
        // response fetched at the old cap.
        let quality = effectiveStreamingQuality
        guard let offer = try? await playbackService.offer(PlaybackRequest(
            itemID: next.id, userID: userID,
            capabilities: .aetherEngine(maxStreamingBitrate: quality.maxStreamingBitrate), purpose: .stream
        )) else { return }
        // Minutes pass at most, but the successor can still move underneath this: an episode picked
        // from the season list replaces it, and a response naming the old one would then put its
        // source id under the new item's path, which the server answers with a 400 (Sodalite#71).
        guard nextEpisode?.id == next.id else { return }
        cachedPlaybackInfo = PrefetchedPlaybackInfo(itemID: next.id, quality: quality, offer: offer)
        guard let source = PlaybackStreamSelection.defaultSource(in: offer) else { return }
        // No position: the next episode always starts at its beginning.
        await PlaybackStreamSelection.warm(source, using: playbackService, preloads: preloadsStreams(),
                                           vodSegmentDuration: preferences.networkBufferDepth.vodSegmentDuration)
    }

    /// Starts the auto-advance timer. `from` is always clock-derived (`NextEpisodePolicy.countdownStart`),
    /// so it can never outlive the source; no default, a call site that forgets it is a compile error
    /// rather than a silent return of the old fixed length.
    func startNextEpisodeCountdown(from seconds: Int) {
        // Autoplay off: still show the overlay for manual pick, but skip the auto-transition timer.
        // Countdown off (Sodalite#67): same here, and the switch happens at end-of-media instead, so
        // credits and post-credit scenes play out in full.
        guard preferences.autoplayNextEpisode, preferences.autoplayCountdown else {
            // Written only on change: with no timer to take ownership the clock sink calls this on
            // every tick while the card is up, and Observation invalidates on the write, not on the
            // value, so a blind assignment would re-render the overlay 10x a second through the credits.
            if isCountdownActive { isCountdownActive = false }
            if nextEpisodeCountdown != 0 { nextEpisodeCountdown = 0 }
            return
        }

        // PiP on the NATIVE backend: advance immediately (invisible countdown; the 5.12.0 in-place
        // item handover keeps the window alive through the swap). SW backend (Phase A): the reload
        // rebuilds renderer+layer and would kill the window, so no auto-advance; the episode runs
        // out and onPiPContentEnded closes the window (layer-stable reload is Phase B).
        if player.pictureInPictureActive {
            isCountdownActive = false
            nextEpisodeCountdown = 0
            nextEpisodeTimer?.cancel()
            nextEpisodeTimer = nil
            guard pipCanAdvanceCurrentBackend else {
                LogTap.shared.note("[NextEp] pip active, backend cannot advance in place")
                return
            }
            LogTap.shared.note("[NextEp] pip active, advancing immediately")
            Task { @MainActor [weak self] in
                await self?.playNextEpisode()
            }
            return
        }

        nextEpisodeCountdown = max(1, seconds)
        nextEpisodeCountdownTotal = nextEpisodeCountdown
        isCountdownActive = true
        nextEpisodeTimer?.cancel()
        LogTap.shared.note("[NextEp] countdown_start from=\(nextEpisodeCountdown)s nextId=\(nextEpisode?.id ?? "nil")")
        // [weak self]: the engine outlives the VM, the countdown timer must not.
        nextEpisodeTimer = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.nextEpisodeCountdown > 0 else { break }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self.nextEpisodeCountdown -= 1
            }
            guard !Task.isCancelled, self != nil else { return }
            LogTap.shared.note("[NextEp] countdown_fired")
            // New task: calling playNextEpisode() directly would let a nextEpisodeTimer cancel propagate into player.load (CancellationError).
            Task { @MainActor [weak self] in
                await self?.advanceAfterCountdown()
            }
        }
    }

    /// A countdown that ran out while the app was suspended or still asking the server what happened
    /// meanwhile (#184) must not advance: the stop it would send for the old episode is the stale
    /// write the hold exists to prevent. The card stays up and the viewer decides (audit final
    /// review FR-PLR-3). A session that kept playing in PiP or on background audio is the newest
    /// writer and advances as before.
    func advanceAfterCountdown() async {
        if isAwaitingBackgroundReload || (progressReportsHeldForSuspension && !playedWhileReportsHeld) {
            LogTap.shared.note("[NextEp] countdown_held: session is suspended, not advancing")
            return
        }
        await playNextEpisode()
    }

    func playNextEpisode() async {
        guard let next = nextEpisode else {
            LogTap.shared.note("[NextEp] playNextEpisode: bailing, nextEpisode is nil")
            return
        }
        // Second latch behind stopPlayback's timer cancel: a countdown firing into a torn-down session must not load on the shared engine behind a dismissed player (startPlayback resets isTearingDown at entry).
        guard !isTearingDown else {
            LogTap.shared.note("[NextEp] playNextEpisode: bailing, session is tearing down")
            return
        }
        LogTap.shared.note("[NextEp] playNextEpisode enter: from=\(item.id) to=\(next.id)")
        // Queue: advance the cursor so the next resolveNextEpisode seeds from the entry after the one we're loading. resetSessionState deliberately leaves playQueue/queueIndex untouched.
        if isQueuePlayback {
            queueIndex += 1
        }
        nextEpisodeTimer?.cancel()
        nextEpisodeTimer = nil
        showNextEpisodeOverlay = false

        stopProgressReporting()
        cancellables.removeAll()

        // The shared close: Trakt stop, notification, shelf refresh and encode kill, fire-and-forget so a slow server cannot stall the switch (DrHurt #12).
        makeServerSessionClose(position: completionAwarePosition, refreshesShelf: false)()

        // Do NOT call player.stop(): a full stop tears down the native AVPlayer, and AVKit fails to re-register its Now-Playing session against a swapped player, blanking the CC widget (issue #15). engine.load(newURL) reloads in place, preserving the AVPlayer across the seam.
        LogTap.shared.note("[NextEp] reload_in_place (no engine stop)")

        resetSessionState(.itemSwitch(to: next))

        LogTap.shared.note("[NextEp] start_playback_enter id=\(item.id)")
        await startPlayback()
        LogTap.shared.note("[NextEp] start_playback_exit error=\(errorMessage ?? "nil") isPlaying=\(isPlaying)")
    }

    /// How much of the per-session state a reset wipes.
    enum SessionResetScope {
        /// The player moves to another item (auto-advance, queue, season picker).
        case itemSwitch(to: MediaItem)
        /// The same item loads again from a stopped engine (outage retry, rung switch, item recovery).
        case sameItemReload
    }

    /// The one place per-session state is cleared. Every path that starts another session on this view
    /// model (both episode switches, the outage retry, the rung switch, the item recovery) calls it, so a
    /// field cannot be wiped by one path and forgotten by another (audit PCORE-R202). A new per-session
    /// field goes here, and into `SessionResetTests`. The item switch deliberately keeps the engine, the
    /// play queue, `isInputLocked`, the picker's season list (issue #15) and `prerollsConsumed`.
    func resetSessionState(_ scope: SessionResetScope) {
        resetTrackState(clearsStreams: scope.isItemSwitch)
        // The engine comes back at 1.0x; the speed badge must match it instead of the prior session's rate.
        activeSpeedIndex = 2
        // Every new session starts its own picture scan (Sodalite#118). A same-item reload keeps the
        // area, which seeds the next scan, so its look-ahead carries on where this one stopped.
        stopPictureAreaScan()
        if pictureAreaScanState == .scanning { pictureAreaScanState = .idle }
        pictureChoiceCarries = !scope.isItemSwitch
        // Every scope can bring a new play session id, and the reports must not ride the old one.
        currentPlaybackSession = nil
        streamTimeline = nil
        routeSubtitleMethod = nil
        openedRoute = nil
        recoversLostSession = false
        pausesAfterReopen = false
        burnReopenAfterLoad = false
        guard case .itemSwitch(let newItem) = scope else { return }
        // The next item's route can be direct play; until it lands, a pick goes to the engine.
        lastRouteServesHLSPlaylist = false
        lostRecoveriesThisItem = 0
        burnedSubtitleIndex = nil

        item = newItem
        localDownload = downloadStore?.completedItem(newItem.id)
        // Single choke point for every in-session item switch (auto-advance, queue, season picker), so
        // the detail view behind the player can follow along and backing out lands on the episode that
        // was actually watched instead of the one that was started.
        NotificationCenter.default.post(
            name: .playerDidSwitchItem,
            object: nil,
            userInfo: [PlayerItemSwitchKey.item: newItem]
        )
        advanceSessionGeneration()
        startFromBeginning = true
        // The outgoing episode's area keeps the zoom across the swap and until the new episode's own
        // scan answers, so a scope series does not flash its bars at every episode. Display only: a
        // seeded scan would skip sampling and could crop a wider episode.
        provisionalPictureArea = detectedPictureArea ?? provisionalPictureArea
        detectedPictureArea = nil
        pictureAreaScanState = .idle
        pictureAreaScanURL = nil
        // A response the successor warm fetched for THIS item is the one thing worth carrying across
        // the switch: it is exactly what the seam would otherwise ask the server for again while the
        // viewer waits on a black screen. Anything naming another item still goes, for the reason
        // `startPlayback` states where it reads this.
        if cachedPlaybackInfo?.matching(newItem.id, quality: effectiveStreamingQuality) == nil {
            cachedPlaybackInfo = nil
        }
        resetUpscaleOverride()
        errorMessage = nil
        videoFormat = .sdr
        clearVideoFormatAnnouncement()
        didAttemptReplacedItemRecovery = false
        nextEpisode = nil
        hasFetchedNextEpisode = false
        hasWarmedSuccessor = false
        nextEpisodeCancelled = false
        nextEpisodeOverlayDismissed = false
        nextEpisodeCountdown = 10
        isCountdownActive = false
        lastPlaybackTimeForNextEpisode = 0
        hasReportedStart = false
        hasStartedPlaying = false
        // The carry belongs to the file it was taken from (audit final review FR-PLR-2).
        pendingSessionCarry = nil
        showControls = false
        isScrubbing = false
        controlsFocus = .progressBar
        trackDropdown = .none
        progress = 0
        playbackTime = 0
        // The end time would otherwise count the previous item's rest against this one (Sodalite#251).
        remainingSeconds = 0
        remainingSampledAt = nil
        lastDisplayedSecond = -1
        resumePosition = .zero
        resumeOverrideSeconds = nil
        outageResumeSeconds = nil
        serverConfirmedUnreachable = false
        introSegment = nil
        outroSegment = nil
        recapSegment = nil
        commercialSegments = []
        activeSkipSegment = nil
        didAutoSkipCurrentIntro = false
        didAutoSkipCurrentRecap = false
        didAutoSkipCurrentOutro = false
        autoSkippedCommercialStarts = []
        didSkipCurrentSegment = nil
    }

    /// What the engine drops on every load, mirrored on the view-model side: both subtitle picks, their
    /// cues and the overlay state that draws them. `clearsStreams` is for a different item, whose
    /// stream list is not this one's; a reload of the same item re-reads it from PlaybackInfo anyway.
    func resetTrackState(clearsStreams: Bool) {
        if clearsStreams {
            subtitleStreams = []
            externalEngineTrackIDs = [:]
            activeAudioIndex = nil
        }
        subtitleCues = []
        activeSubtitleIndex = nil
        activeSubtitleCodec = nil
        subtitleLoadingDidChange(false)
        secondarySubtitleCues = []
        activeSecondarySubtitleIndex = nil
        // Silent forced fallback is per-item (streams + audio language); the next load re-resolves it.
        forcedSubtitleFallback = .none
        // This path bypasses teardown() for AVPlayer reuse (issue #15), so deactivate explicitly: stale ASS script and subtitle-search overlay would otherwise survive onto the next episode.
        deactivateASSRendering()
        dismissSubtitleSearch()
        subtitleDeleteState = .hidden
    }

    func cancelNextEpisode() {
        nextEpisodeTimer?.cancel()
        nextEpisodeTimer = nil
        showNextEpisodeOverlay = false
        isCountdownActive = false

        // Cancelling after the source already finished (overlay shown from the .ended handler, or
        // autoplay off so it just parks there) leaves an engine session that is terminal: seek and
        // play are both no-ops in `.ended`. Close like any other end-of-content instead of handing
        // back a frozen last frame, and take it as a rejected successor.
        if hasStartedPlaying, player.state == .ended {
            nextEpisodeCancelled = true
            onPlaybackReachedEnd?()
            return
        }
        // Still running: this only clears the card off the credits. The advance survives it and fires
        // at the real end of the episode (Sodalite#67); with autoplay off there is nothing to survive,
        // and end-of-media routes the dismissal as a rejection.
        nextEpisodeOverlayDismissed = true
    }

    /// Tear down overlay + countdown when the user scrubs back out of the end-window. Unlike `cancelNextEpisode` it does NOT set `nextEpisodeCancelled = true`, so the overlay re-triggers naturally on playing forward again.
    func resetNextEpisodeOverlayState() {
        nextEpisodeTimer?.cancel()
        nextEpisodeTimer = nil
        showNextEpisodeOverlay = false
        isCountdownActive = false
        nextEpisodeCountdown = 10
    }

    // MARK: - Season Episode Picker

    /// Loads the current season's episodes (in disc order, see `EpisodeSuccession.inDiscOrder`) into `seasonEpisodes` for the transport-bar picker. No-ops for items without a series + season.
    func loadSeasonEpisodes() async {
        let current = item
        guard let seriesID = current.seriesId else {
            seasonEpisodes = []
            return
        }
        do {
            var seasonID = current.seasonId
            if seasonID == nil, current.parentIndexNumber != nil {
                let seasons = try await playbackService.getSeasons(seriesID: seriesID, userID: userID)
                seasonID = EpisodeSuccession.seasonID(of: current, in: seasons)
            }
            guard let seasonID else {
                seasonEpisodes = []
                return
            }
            let episodes = try await playbackService.getEpisodes(
                seriesID: seriesID, seasonID: seasonID, userID: userID
            )
            // The picker may have switched episodes during the reads.
            guard item.id == current.id else { return }
            seasonEpisodes = EpisodeSuccession.sortedInDiscOrder(episodes)
        } catch {
            #if DEBUG
            print("[SeasonPicker] Fetch failed: \(error)")
            #endif
            seasonEpisodes = []
        }
    }

    /// Switches playback to a season-list episode, mirroring the playNextEpisode flow (same reset surface + reportStop/reportStart cycle). Bounds-checked so a stale dropdown highlight can't crash.
    func selectEpisode(at index: Int) async {
        guard seasonEpisodes.indices.contains(index) else { return }
        let target = seasonEpisodes[index]
        guard target.id != item.id else { return }

        // Manual pick breaks the shuffle queue: revert to ordinary series auto-advance from here on.
        playQueue = []
        queueIndex = 0

        nextEpisodeTimer?.cancel()
        nextEpisodeTimer = nil
        showNextEpisodeOverlay = false

        stopProgressReporting()
        cancellables.removeAll()

        // The shared close: Trakt stop, notification, shelf refresh and encode kill, fire-and-forget so a slow server cannot stall the switch (DrHurt #12).
        makeServerSessionClose(position: completionAwarePosition, refreshesShelf: false)()

        // No player.stop() (mirrors playNextEpisode): engine.load(newURL) reloads in place so AVKit's Now-Playing session survives the seam (issue #15).
        resetSessionState(.itemSwitch(to: target))

        await startPlayback()
    }
}

extension PlayerViewModel.SessionResetScope {
    var isItemSwitch: Bool {
        if case .itemSwitch = self { return true }
        return false
    }
}

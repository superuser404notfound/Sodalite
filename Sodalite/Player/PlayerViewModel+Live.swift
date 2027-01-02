import Foundation
import Combine
import AetherEngine

extension PlayerViewModel {

    /// The four ways a live tune can reach the picture, in the same vocabulary the `[LiveDirect] route=`
    /// log line uses. Deliberately not translated: the value only earns its place by matching the log
    /// token a report is correlated against, and a translated one cannot be searched for.
    enum LiveRoute: String, Equatable {
        /// Engine ingest straight from the provider's playlist, Jellyfin out of the data path.
        case direct
        /// Jellyfin remuxes or re-encodes, the engine reads its TranscodingUrl.
        case transcode
        /// A tuner-backed channel read from the buffered stream Jellyfin named in MediaSourceInfo.Path,
        /// which skips the second ffmpeg it would otherwise spawn to copy it (#70).
        case tunerFile = "tunerfile"
        /// The static stream route, the pure-copy path a DirectPlay/DirectStream channel needs.
        case staticStream = "static"
    }

    /// Live load: try the tuner's HLS upstream directly first (engine ingest, Jellyfin out of the data path), fall back to the Jellyfin-mediated path once per session. Channels without a TranscodingUrl (tuner hosts, TS/static) go straight to the server path, which picks its own route there (#70). Design: docs/superpowers/specs/2026-06-11-live-hls-ingest-direct-play-design.md.
    func loadLiveStream() async throws {
        // A channel that direct-played before needs nothing from Jellyfin but its upstream URL, and that
        // URL is remembered. Skipping stage-1 drops the two serialized server round trips a zap otherwise
        // pays: AutoOpenLiveStream (Jellyfin connects to the provider itself and ffprobes it) and the
        // awaited tuner close that has to follow it.
        if !didAttemptLiveFallback,
           let memory = directStreamMemory,
           let remembered = memory.upstream(userID: userID, channelID: item.id) {
            LogSecrets.registerUpstreamCredentials(in: remembered)
            let reader = HLSLiveIngestReader(playlistURL: remembered)
            do {
                liveRoute = .direct
                LogTap.shared.note("[LiveDirect] route=direct source=remembered upstream=\(LogSecrets.upstreamDescription(remembered))")
                // No tuner was opened, so there is nothing to release and no transcode to correlate. The
                // synthesized ids exist purely so the Jellyfin session reports still form one session.
                try await startDirectIngest(
                    reader: reader,
                    playSessionID: UUID().uuidString,
                    mediaSourceID: item.id
                )
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A provider can re-point a channel in its m3u without the Jellyfin item id changing. Drop
                // the stale URL and negotiate a fresh one in THIS tune; the once-per-session server
                // fallback is for a freshly negotiated URL failing, not for a stale remembered one.
                usedDirectLivePath = false
                memory.forget(userID: userID, channelID: item.id)
                lastIngestError = reader.terminalError
                let detail = reader.terminalError.map { " ingest=\($0)" } ?? ""
                LogTap.shared.note("[LiveDirect] remembered upstream failed, renegotiating: \(error)\(detail)")
            }
        }

        // A first tune needs the same thing a remembered one does, the provider URL, and Jellyfin names it
        // for an M3U channel without opening anything. The open is what costs on a channel's first tune:
        // the server connects to the provider itself, waits at least 3 s and ffprobes (#204).
        if !didAttemptLiveFallback, let unopened = try await unopenedDirectUpstream() {
            let reader = HLSLiveIngestReader(playlistURL: unopened.upstream)
            do {
                liveRoute = .direct
                LogTap.shared.note("[LiveDirect] route=direct source=unopened upstream=\(LogSecrets.upstreamDescription(unopened.upstream))")
                try await startDirectIngest(
                    reader: reader,
                    playSessionID: unopened.playSessionID,
                    mediaSourceID: unopened.mediaSourceID
                )
                directStreamMemory?.remember(unopened.upstream, userID: userID, channelID: item.id)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // The opened answer would name the same URL, so it has nothing to retry: this is the
                // negotiated direct attempt failing, and it takes the once-per-session fallback.
                didAttemptLiveFallback = true
                usedDirectLivePath = false
                lastIngestError = reader.terminalError
                let detail = reader.terminalError.map { " ingest=\($0)" } ?? ""
                LogTap.shared.note("[LiveDirect] route=fallback reason=\(error)\(detail)")
                try await loadLiveStreamViaServer()
                return
            }
        }

        // Stage-1 PlaybackInfo: copy ceiling + the tuner upstream URL (MediaSourceInfo.Path) for the direct attempt.
        var offer = try await openLiveTuner(
            maxStreamingBitrate: PlaybackCapabilities.liveCopyCeilingBitrate,
            enableDirectPlay: !(didAbandonLiveTunerFile && liveFormIsPerOpen))
        guard var source = offer.sources.first else { throw PlayerEngineError.noSource }
        var stageOneTuner = source.liveTuner

        do {
            // Inside the do block so the catch below releases the stage-1 tuner, same as every other
            // live failure (#70). Logged on every tune, not only on a refusal: a report needs to tell
            // "checked, the audio is fine" apart from "the server named no audio at all" (#100).
            var audioDecision = noteLiveAudioDecision(for: source)
            if case .refuse(let codec) = audioDecision {
                // Without the permission a second ask would only reach a TranscodingUrl whose job
                // copies the soundtrack (`TryStreamCopy`), a silent picture after a second tuner open.
                guard canTranscodeAudio else {
                    LogTap.shared.note("[Live] audio re-encode skipped: user policy forbids audio transcoding")
                    throw PlayerEngineError.liveAudioNeedsServerTranscoding(codec: codec.displayName)
                }
                // A refusal used to end here, on the reasoning that a server offering no re-encode has
                // none to give. It has: Jellyfin never CHECKS the audio codec of a tuner channel. The
                // lineup-derived audio stream carries no `IsDefault` flag, `PlayDefaultAudioTrack` is
                // on for every user by default, and StreamBuilder then narrows its candidate audio
                // streams to the default ones, which leaves the list EMPTY and the codec comparison
                // skipped entirely. Container and video codec pass, so the verdict is DirectPlay, and
                // DirectPlay is the one answer that carries neither a TranscodingUrl nor a reason.
                // Asking again with direct play off takes that verdict away: the transcode path does
                // look at the soundtrack, names AudioCodecNotSupported, and hands back a URL the
                // server rebuilds the audio on (its ffmpeg has had the AC-4 decoder since v6.0.1-8).
                // Costs a second tuner open, and only ever on a channel that was about to be refused.
                if let stale = stageOneTuner {
                    // Before the second open, never after: Jellyfin's id names the CHANNEL, so the
                    // second open would replace this registration and leave the first ingesting with
                    // no handle (#70, same rule as the re-encode cap re-negotiation below).
                    releaseTuner(stale, reason: "re-asking without direct play")
                    stageOneTuner = nil
                }
                offer = try await openLiveTuner(
                    maxStreamingBitrate: PlaybackCapabilities.liveCopyCeilingBitrate,
                    enableDirectPlay: false)
                guard let retried = offer.sources.first else { throw PlayerEngineError.noSource }
                source = retried
                stageOneTuner = source.liveTuner
                audioDecision = noteLiveAudioDecision(for: source, pass: "noDirectPlay")
                if case .refuse = audioDecision {
                    throw PlayerEngineError.liveAudioUnsupported(codec: codec.displayName)
                }
            }

            // Direct eligibility, decided in liveDirectIngestEligibility: a remux channel whose Path is
            // a real http(s) PROVIDER playlist. Jellyfin's own LiveStreamFiles route is not one, and the
            // guard that used to stand here could not tell them apart (#70).
            let eligibility = Self.liveDirectIngestEligibility(
                offersTranscode: source.offersTranscode, path: source.liveRoute?.path,
                audioNeedsServerReencode: audioDecision.requiresServerReencode)
            if !didAttemptLiveFallback, case .eligible(let upstream) = eligibility {
                // An IPTV provider's path can carry the account password with nothing to name it, and
                // the engine logs this URL's segments too (audit DIAG-2).
                LogSecrets.registerUpstreamCredentials(in: upstream)
                // Reader created here so its terminalError is reachable in the catch fallback log.
                let reader = HLSLiveIngestReader(playlistURL: upstream)
                do {
                    try await loadLiveDirect(offer: offer, source: source, upstream: upstream, reader: reader)
                    return
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Once per session, fall back to the Jellyfin path; the direct attempt already closed (awaited) the stage-1 tuner, so the server path re-negotiates fresh.
                    didAttemptLiveFallback = true
                    usedDirectLivePath = false
                    lastIngestError = reader.terminalError
                    let detail = reader.terminalError.map { " ingest=\($0)" } ?? ""
                    LogTap.shared.note("[LiveDirect] route=fallback reason=\(error)\(detail)")
                    try await loadLiveStreamViaServer()
                    return
                }
            } else {
                // The route this ends on is named by loadLiveStreamViaServer, which is where it is decided.
                LogTap.shared.note("[LiveDirect] direct ingest not eligible (\(eligibility.logReason))")
            }

            // Ineligible route (static/server): reuse the stage-1 tuner so it isn't leaked and the server path avoids a duplicate roundtrip.
            try await loadLiveStreamViaServer(
                reusing: (offer: offer, source: source), onStageOneReleased: { stageOneTuner = nil })
        } catch {
            // The tuner is open from the moment PlaybackInfo answered. If this tune never got far enough
            // to hand it to the session, nothing else will ever close it: Jellyfin's MediaSourceManager
            // releases a live stream only when CloseLiveStream drives its consumer count to zero, or at
            // server shutdown. There is no idle reaper anywhere in that path, so an abandoned zap leaves a
            // tuner ingesting into the transcode folder for as long as the server stays up (#70: three
            // temp files still growing after 9 to 17 hours). Identity-checked, so a load that was
            // superseded cannot close the tuner its successor is already using.
            if let stageOneTuner, activeLiveTuner != stageOneTuner {
                releaseTuner(stageOneTuner, reason: "tune abandoned before the session owned it")
            }
            throw error
        }
    }

    /// Channels whose unopened answer named no provider playlist, so later tunes in this process skip
    /// the extra round trip and open straight away (HDHomeRun, raw-TS M3U entries).
    static var channelsWithoutUnopenedUpstream: Set<String> = []

    /// The provider playlist an unopened live PlaybackInfo names, or nil when the tune needs the opened
    /// answer. Opens nothing, so there is no tuner to close and nothing for the gate or the ledger.
    /// The audio check is skipped with the probe: the lineup streams carry no codec to check, the same
    /// position the remembered route is in. Any failure but cancellation falls back to the open.
    private func unopenedDirectUpstream() async throws -> (upstream: URL, playSessionID: String?, mediaSourceID: String)? {
        let itemID = item.id
        guard !Self.channelsWithoutUnopenedUpstream.contains(itemID), let live = livePlayback else { return nil }
        let offer: PlaybackOffer
        do {
            offer = try await live.peekLive(
                PlaybackRequest(itemID: itemID, userID: userID, capabilities: .aetherEngine(), purpose: .live),
                maxStreamingBitrate: PlaybackCapabilities.liveCopyCeilingBitrate)
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            LogTap.shared.note("[LiveDirect] unopened PlaybackInfo failed, opening: \(error)")
            return nil
        }
        try Task.checkCancellation()
        guard let source = offer.sources.first,
              let upstream = Self.liveUnopenedDirectUpstream(path: source.liveRoute?.path) else {
            Self.channelsWithoutUnopenedUpstream.insert(itemID)
            return nil
        }
        // Same reason as on the opened route: the path can carry the account password (audit DIAG-2).
        LogSecrets.registerUpstreamCredentials(in: upstream)
        return (upstream, offer.session?.rawValue, source.id)
    }

    /// The audio verdict plus the one line that carries it into a report, in that order, because a
    /// decision taken without the line is one no retest can confirm (#100).
    private func noteLiveAudioDecision(
        for source: OfferedSource, pass: String? = nil
    ) -> LiveAudioSupport.Decision {
        // An offer the user's policy turns into a stream copy is no offer (#100).
        let serverOffersAudioReencode = canTranscodeAudio && source.liveRoute?.offersAudioReencode == true
        LogTap.shared.note(LiveAudioSupport.logLine(
            for: source.tracks, serverOffersAudioReencode: serverOffersAudioReencode, pass: pass))
        return LiveAudioSupport.decision(
            for: source.tracks, serverOffersAudioReencode: serverOffersAudioReencode)
    }

    /// Open the tuner via PlaybackInfo without letting cancellation strand it.
    ///
    /// `AutoOpenLiveStream` opens the tuner as part of answering, and the id that would close it again
    /// exists only in that answer. A request cancelled in flight therefore leaves a tuner open that no
    /// one can name, which is the one leak shape a teardown cannot clean up after the fact. The request
    /// runs in an unstructured task, which does not inherit the caller's cancellation, so the handle
    /// always comes back; if the tune it was for is gone by then, the tuner is released instead.
    /// A viewer giving up during the seconds Jellyfin spends probing a tuner is the common case on a slow
    /// channel, not a corner (#70).
    ///
    /// The caller does not wait for that, though: a dead provider holds the answer for a minute, and a
    /// zap that waited for the tune it overtook queued every later press behind it (#173). A cancelled
    /// caller returns at once and hands the request to the gate, which closes its late answer.
    private func openLiveTuner(
        maxStreamingBitrate: Int, enableDirectPlay: Bool = true
    ) async throws -> PlaybackOffer {
        guard let svc = livePlayback else { throw PlayerEngineError.noSource }
        let itemID = item.id
        let user = userID
        // Never open while one of our own closes is still unanswered: the id Jellyfin closes by names
        // the CHANNEL, not this stream, so an open that overtakes a close either orphans the tuner it
        // replaces or hands that close the stream we are about to play (LiveTunerGate, #70).
        // An open of this channel we gave up on is waited for as long as its answer can take: the
        // close that follows that answer would otherwise land on the stream this open is for.
        let unsettled = await LiveTunerGate.shared.settle(
            timeout: liveTunerCloseSettle, opening: itemID,
            abandonedOpenTimeout: svc.liveOpenTimeout.inSeconds + 5)
        try Task.checkCancellation()
        if unsettled > 0 {
            LogTap.shared.note("[Live] opening with \(unsettled) tuner close(s) or abandoned open(s) still unanswered")
        }
        let request = Task {
            try await svc.openLive(
                PlaybackRequest(itemID: itemID, userID: user, capabilities: .aetherEngine(), purpose: .live),
                maxStreamingBitrate: maxStreamingBitrate,
                enableDirectPlay: enableDirectPlay)
        }
        guard case .answered(let outcome) = await Self.outcome(of: request) else {
            LogTap.shared.note("[Live] tune superseded while PlaybackInfo was out, its tuner closes on arrival")
            LiveTunerGate.shared.abandonOpen(itemID: itemID) { [self] in
                guard let offer = try? await request.value else { return }
                await closeLateTuner(offer, itemID: itemID)
            }
            throw CancellationError()
        }
        let offer: PlaybackOffer
        do {
            offer = try outcome.get()
        } catch {
            lastTunerOpenError = error
            throw error
        }
        let source = offer.sources.first
        noteTunerOpened(offer, itemID: itemID)
        if Task.isCancelled || isTearingDown {
            if let stranded = source?.liveTuner {
                releaseTuner(stranded, reason: "tune cancelled while the tuner was opening")
            }
            throw CancellationError()
        }
        return offer
    }

    private func closeLateTuner(_ offer: PlaybackOffer, itemID: String) async {
        guard let key = offer.sources.first?.liveTuner else { return }
        noteTunerOpened(offer, itemID: itemID)
        await releaseTuner(key, reason: "late answer for a superseded tune").value
    }

    private func noteTunerOpened(_ offer: PlaybackOffer, itemID: String) {
        let source = offer.sources.first
        // The open half of the ledger. Without it a capture shows closes with nothing to pair them
        // against, and a tuner we opened and never closed looks exactly like one we never opened (#70).
        if let key = source?.liveTuner {
            LogTap.shared.note(
                "[Live] tuner opened stream=\(Self.liveLogToken(Self.liveTunerStreamID(source?.liveRoute?.path)))"
                + " key=\(Self.liveLogToken(key.rawValue))"
            )
            // And the durable half of it (#147). A log line dies with the process; this handle has to
            // outlive it, because a session that ends with the Apple TV rather than with a Back press
            // runs no teardown at all and Jellyfin never reaps what nobody closed.
            LiveTunerLedger.shared.remember(OpenLiveStreamRecord(
                userID: userID,
                itemID: itemID,
                tuner: key,
                mediaSourceID: source?.id,
                session: offer.session,
                openedAt: Date()
            ))
        } else {
            // Not a tuner channel, or an answer that opened nothing. Said out loud because the one thing
            // worse than a tuner we forgot to close is a tuner we were never given a handle for.
            LogTap.shared.note("[Live] PlaybackInfo answered without a live stream id, nothing to close later")
        }
    }

    /// The request's result, or `.superseded` as soon as the caller is cancelled, whichever comes first. Awaiting
    /// `request.value` alone would not observe the caller's cancellation at all.
    private static func outcome(of request: Task<PlaybackOffer, Error>) async -> TunerOpenOutcome {
        let race = FirstOutcome()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                race.arm(continuation)
                Task { race.finish(.answered(await request.result)) }
            }
        } onCancel: {
            race.finish(.superseded)
        }
    }

    /// Close a tuner we opened, without waiting on it and without swallowing the outcome. A close that
    /// quietly fails is a tuner that ingests until the server restarts, and the note is the only trace a
    /// report can carry back (#70).
    ///
    /// "Accepted", not "released", on purpose: `MediaInfoController.CloseLiveStream` answers 204 for
    /// any id, and `MediaSourceManager.CloseLiveStream` does nothing at all when the id is not in
    /// `_openStreams`. The status code says the request was understood, never that a tuner let go.
    /// The key token is what pairs this line with the `tuner opened` line above it.
    @discardableResult
    func releaseTuner(_ tuner: LiveTunerHandle, reason: String) -> Task<Void, Never> {
        LiveTunerGate.shared.close(tunerCloseWork(tuner, reason: reason))
    }

    /// The request side of a tuner close, ledger bookkeeping included. Taken out of the ledger here, on
    /// the way to the request, and back into it if the request never arrived (#147): a close that THREW
    /// is one no server ever saw, and that handle is one the next launch should still find.
    func tunerCloseWork(_ tuner: LiveTunerHandle, reason: String) -> @Sendable () async -> Void {
        let svc = livePlayback
        let token = Self.liveLogToken(tuner.rawValue)
        let stranded = LiveTunerLedger.shared.take(tuner)
        return {
            do {
                guard let svc else { throw PlayerEngineError.noSource }
                try await svc.closeLive(tuner)
                LogTap.shared.note("[Live] tuner close accepted key=\(token) (\(reason))")
            } catch {
                LogTap.shared.note("[Live] tuner close FAILED key=\(token) (\(reason)): \(error)")
                if let stranded {
                    await MainActor.run { LiveTunerLedger.shared.restore(stranded) }
                }
            }
        }
    }

    /// The id Jellyfin names its buffered tuner file after (`LiveStream.UniqueId`, the id in the
    /// `route=tunerfile path=` line and the file name in the server's transcode folder). It is the only
    /// id in a live answer that differs between two opens of the SAME channel; the tuner handle does
    /// not, which is the whole reason LiveTunerGate exists.
    static func liveTunerStreamID(_ path: LiveSourcePath?) -> String? {
        guard case .tunerFile(let streamID) = path else { return nil }
        return streamID
    }

    /// Short, pairable form of a live id for the log. Full ids are two or three MD5s long and the HUD
    /// wraps them into unreadability; the tail is enough to pair an open with its close.
    static func liveLogToken(_ id: String?) -> String {
        guard let id, !id.isEmpty else { return "none" }
        // Aliased first, so the tail is the one the `LogTap` funnel leaves in the full id elsewhere.
        return id.count <= 8 ? id : "…" + String(LogIDAliases.apply(to: id).suffix(8))
    }

    /// Direct play: close the Jellyfin tuner first (single-connection providers must never see two concurrent connections), then hand the upstream playlist to the engine's HLS ingest.
    private func loadLiveDirect(
        offer: PlaybackOffer,
        source: OfferedSource,
        upstream: URL,
        reader: HLSLiveIngestReader
    ) async throws {
        // Stage-1 negotiated this source before the tuner was handed over, so the direct route describes
        // the channel from the same answer the server path would have used.
        activePlaybackSource = source
        if let tuner = source.liveTuner {
            // Awaited (spec decision 3): single-connection providers must never see the Jellyfin tuner and our direct connection at once, and a straggling close must not race the fallback's freshly opened tuner. Bounded so a hung server can't stall the tune.
            // Started outside the group on purpose: the bound is on how long this tune WAITS, not on the
            // request. Cancelling the close was the same as never sending it, and a tuner nobody closes
            // is one nobody will: Jellyfin has no idle reaper for an open live stream (#70).
            let close = releaseTuner(tuner, reason: "handing the channel to direct ingest")
            enum CloseRace { case closed, timedOut }
            let outcome = await withTaskGroup(of: CloseRace.self) { group -> CloseRace in
                group.addTask {
                    await close.value
                    return .closed
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    return .timedOut
                }
                let first = await group.next() ?? .timedOut
                group.cancelAll()
                return first
            }
            if outcome != .closed {
                // Still running, and it will log its own outcome. Noted here so a report can tell "the
                // close was slow" apart from "the close never happened".
                LogTap.shared.note("[LiveDirect] tuner close still in flight after 3s, proceeding")
            }
        }
        liveRoute = .direct
        LogTap.shared.note("[LiveDirect] route=direct upstream=\(LogSecrets.upstreamDescription(upstream))")
        try await startDirectIngest(
            reader: reader,
            playSessionID: offer.session?.rawValue,
            mediaSourceID: source.id
        )
        // Only a URL that actually played is worth remembering; the next tune of this channel skips
        // stage-1 entirely and goes straight to the ingest above.
        directStreamMemory?.remember(upstream, userID: userID, channelID: item.id)
    }

    /// The one `LoadOptions` both live routes load with (audit PHOST-R202). Zapping-first join
    /// (AetherEngine#195): TARGETDURATION tracks the channel GOP, so short-GOP channels show a picture
    /// in ~3-6s instead of 18s+; a bursty Jellyfin transcode fills the startup cushion at I/O speed
    /// either way, and the observed-cadence floor keeps bursty ingest patient.
    private func liveLoadOptions() -> LoadOptions {
        LoadOptions(
            suppressDisplayCriteria: false,
            forceDolbyVisionOnNonDVDisplay: preferences.forceDolbyVisionOnNonDVDisplay,
            preferHDR10PlusOverForcedDolbyVision: preferences.preferHDR10PlusOverForcedDolbyVision,
            upscalesLowResolutionVideo: effectiveEnhancedUpscaling,
            upscaleScaler: liveUpscaleScaler,
            upscalesFullHDVideo: effectiveEnhancedUpscaling,
            ewaLanczos: Self.ewaLanczos,
            upscaleYieldsToAtmos: true,
            lineArt: lineArtSettings,
            matchContentEnabled: Self.matchContentEnabled,
            panelIsInHDRMode: Self.panelIsInHDRMode,
            audioBridgeMode: preferences.audioBridgeMode,
            // Passed for parity with VOD. Engine 7.70.0 keeps object rendering VOD-only, so this changes
            // nothing on live today; it is forward-looking.
            objectAudioRendering: preferences.objectAudioRendering,
            isLive: true,
            dvrWindowSeconds: liveDVRWindowSeconds > 0 ? liveDVRWindowSeconds : nil,
            liveJoinProfile: .fastZap,
            liveEdgeCushionSeconds: preferences.liveDelay.seconds,
            // Raw ASS event lines for the styled-subtitle path (ASSRenderCoordinator); only affects ASS/SSA content.
            preserveASSMarkup: true,
            // Engine picks the preferred-language audio on the first frame (#72), replacing the
            // post-load selectAudioTrack reload that misfired on single-track channels.
            preferredAudioLanguages: effectivePreferredAudioLanguage().map { [$0] } ?? [],
            teletextPage: preferences.liveTeletextPage.page,
            audioDelaySeconds: preferences.audioDelaySeconds,
            audioShaping: effectiveAudioShaping(),
            deinterlaceDecomb: preferences.deinterlaceDecomb,
            sharedOutputRole: sharedOutputRole,
            hostRetriesExhaustedLiveReplay: true
        )
    }

    /// Hand an upstream playlist to the engine's HLS ingest and wire the live session state around it.
    /// Shared by the negotiated direct path and the remembered-URL shortcut, which differ only in where
    /// the URL and the session ids come from.
    private func startDirectIngest(
        reader: HLSLiveIngestReader,
        playSessionID: String?,
        mediaSourceID: String
    ) async throws {
        // The renegotiation awaits above this can outlive a Back; the retune Task is not loadTask
        // (audit PHOST-204).
        if isTearingDown { throw CancellationError() }
        self.playSessionID = playSessionID
        self.mediaSourceID = mediaSourceID
        activeLiveTuner = nil
        usedDirectLivePath = true

        observeLiveEdge()
        try await player.load(
            source: .custom(reader, formatHint: "mpegts"),
            options: liveLoadOptions(),
            // #64: the viewer's audio pick, named at load. It is the only way onto a track other than
            // the container default here, because the ingest is forward-only and the engine refuses
            // to re-point such a session in place (it logs the refusal).
            audioSourceStreamIndex: pendingLiveAudioStreamIndex.map(Int32.init)
        )

        let engine = player
        scrubPreview.configureLive(enabled: preferences.showScrubPreview) { [weak engine] seconds, maxWidth in
            await engine?.liveScrubThumbnail(atSessionSeconds: seconds, maxWidth: maxWidth)
        }
    }

    /// Jellyfin-mediated live load: open the tuner via PlaybackInfo, pick the infinite live media source, prefer its HLS TranscodingUrl, hand it to the engine with isLive + a DVR window, and set the tuner handle for teardown.
    ///
    /// - Parameter prefetched: reuses a stage-1 PlaybackInfo from the router (avoids a second tuner + duplicate roundtrip); nil triggers a fresh negotiation.
    /// - Parameter onStageOneReleased: told when the prefetched tuner was closed here, so the caller's
    ///   failure path does not close it a second time.
    private func loadLiveStreamViaServer(
        reusing prefetched: (offer: PlaybackOffer, source: OfferedSource)? = nil,
        onStageOneReleased: () -> Void = {}
    ) async throws {
        // Engine-decode live: request a copy-TS source (liveProfile = Protocol=http, full codec list) and hand to AetherEngine like VOD. The engine demuxes the TS, dispatching h264/hevc to native AVPlayer loopback and MPEG-2/VC-1/MPEG-4 Part 2 to SW, so every codec plays with no re-encode. High copy ceiling (maxStreamingBitrate) keeps the server stream-copying rather than downscaling.
        var offer: PlaybackOffer
        var source: OfferedSource
        if let prefetched {
            offer = prefetched.offer
            source = prefetched.source
        } else {
            offer = try await openLiveTuner(maxStreamingBitrate: PlaybackCapabilities.liveCopyCeilingBitrate)
            guard let first = offer.sources.first else { throw PlayerEngineError.noSource }
            source = first
        }

        // Two-stage bitrate negotiation: MaxStreamingBitrate is both copy threshold AND encoder target. For a codec NOT in liveProfile's copy list (VideoCodecNotSupported) the high ceiling becomes a 200 Mbps real-time encode target Jellyfin answers with HTTP 500 (device repro: "Infomercial"); re-request at a bounded encode cap, releasing the first probe's tuner.
        if source.liveRoute?.needsVideoReencode == true || Self.liveSourceVideoCodecUnknown(source) {
            // Closed BEFORE the second open, not after it. Jellyfin's id names the channel, so the
            // second open would replace this stream's registration and leave it ingesting with a tuner
            // and no handle. The release that used to sit below was guarded on the two ids differing,
            // which only happens when the re-request lands on a different profile of the channel; on a
            // single-profile tuner host the ids match and the guard skipped every release (#70).
            if let staleTuner = source.liveTuner {
                releaseTuner(staleTuner, reason: "re-negotiating at the re-encode cap")
                if prefetched != nil { onStageOneReleased() }
            }
            offer = try await openLiveTuner(maxStreamingBitrate: PlaybackCapabilities.liveReencodeCapBitrate)
            guard let rebounded = offer.sources.first else { throw PlayerEngineError.noSource }
            source = rebounded
        }

        playSessionID = offer.session?.rawValue
        mediaSourceID = source.id
        activePlaybackSource = source
        activeLiveTuner = source.liveTuner

        // Resolve the progressive TS URL the engine's AVIOReader consumes. Three shapes, ranked in
        // chooseLiveServerRoute: a real re-encode has to come from the server, so its TranscodingUrl
        // wins; otherwise the tuner's own buffered stream wins, because a TranscodingUrl that is only a
        // copy-remux is a second ffmpeg copying the very file the tuner route reads (#70); the static
        // route is the fallback whose pure-copy path keeps a DirectPlay/DirectStream channel from
        // black-screening (device repro: "ATV HD", directPlay=1). All three are the same kind of
        // resource to the loader: a growing MPEG-TS with no Content-Length from ProgressiveFileStream.
        let routes = livePlayback?.liveServerRoutes(for: source)
        let staticURL = routes?.staticStream
        let transcodeURL = routes?.transcode
        if routes?.tunerFile != nil, transcodeURL == nil, staticURL == nil { liveFormIsPerOpen = true }
        let tunerFileURL = didAbandonLiveTunerFile && !liveFormIsPerOpen ? nil : routes?.tunerFile
        // Jellyfin re-encodes only for a codec outside liveProfile's copy list. Everything else it
        // offers a TranscodingUrl for is a stream copy, and that copy's input is the tuner file itself.
        let transcodeIsReencode = source.liveRoute?.isRealReencode == true

        let tsURL: URL
        let isTunerFileRoute: Bool
        switch Self.chooseLiveServerRoute(transcodeURL: transcodeURL,
                                          tunerFileURL: tunerFileURL,
                                          staticURL: staticURL,
                                          transcodeIsReencode: transcodeIsReencode) {
        case .transcode(let url):
            tsURL = url
            isTunerFileRoute = false
            liveRoute = .transcode
            // The reasons, not just the verdict: "reencode=true" alone cannot say whether the server
            // is re-encoding the picture or only the soundtrack, and those are different routes home.
            let listed = (source.liveRoute?.diagnosticReasons ?? []).joined(separator: ",")
            LogTap.shared.note("[LiveDirect] route=transcode reencode=\(transcodeIsReencode)"
                               + " reasons=\(listed.isEmpty ? "none" : listed)")
        case .tunerFile(let url):
            tsURL = url
            isTunerFileRoute = true
            liveRoute = .tunerFile
            // Path only: the query carries the access token and this line lands in the diagnostic HUD.
            LogTap.shared.note("[LiveDirect] route=tunerfile path=\(url.path)")
        case .staticStream(let url):
            tsURL = url
            isTunerFileRoute = false
            liveRoute = .staticStream
            LogTap.shared.note("[LiveDirect] route=static")
        case nil:
            throw PlayerEngineError.noSource
        }
        usedLiveTunerFilePath = isTunerFileRoute

        observeLiveEdge()

        let options = liveLoadOptions()
        // #64: same pick on the server route, where the engine could re-point in place but a
        // re-tune is what the viewer asked for either way. One spelling, one behaviour.
        let liveAudioIndex = pendingLiveAudioStreamIndex.map(Int32.init)

        if isTearingDown { throw CancellationError() }
        do {
            try await player.load(url: tsURL, startPosition: nil, options: options,
                                  audioSourceStreamIndex: liveAudioIndex)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Only the tuner-file route can fail for a reason the server routes survive: a proxy that
            // does not forward /LiveTv, or a server whose tuner host fills MediaSourceInfo.Path with a
            // route it does not serve. Retreat once per session instead of surfacing, onto the server's
            // own copy of the same stream where there is one and the static route otherwise; the
            // stage-1 tuner is still open, so the retreat reuses it rather than opening a second one.
            guard isTunerFileRoute else { throw error }
            let retreat: (url: URL, route: LiveRoute)
            if let transcodeURL {
                retreat = (transcodeURL, .transcode)
            } else if let staticURL {
                retreat = (staticURL, .staticStream)
            } else if let packaged = try await reopenPackaged(after: source, released: onStageOneReleased) {
                // Silo hands out one form per open, so the playlist takes a new one.
                retreat = (packaged, .transcode)
            } else {
                throw error
            }
            didAbandonLiveTunerFile = true
            usedLiveTunerFilePath = false
            liveRoute = retreat.route
            // The thrown value alone is often just a type name; the engine's own classification beside it
            // is what says whether the read was refused, timed out or could not be demuxed (#71).
            LogTap.shared.note(
                "[LiveDirect] route=\(retreat.route.rawValue) reason=tunerfile_load_failed(\(error)) "
                + PlayerEngineErrorPresentation.logLine(for: player.errorInfo, engineMessage: "\(error)")
            )
            try await player.load(url: retreat.url, startPosition: nil, options: options,
                                  audioSourceStreamIndex: liveAudioIndex)
        }

        // Live scrub preview frames come from the engine's DVR segment cache (liveScrubThumbnail), not a FrameExtractor (live source is forward-only, FFmpeg has no network). Retune-safe: configureLive resets first.
        let engine = player
        scrubPreview.configureLive(enabled: preferences.showScrubPreview) { [weak engine] seconds, maxWidth in
            await engine?.liveScrubThumbnail(atSessionSeconds: seconds, maxWidth: maxWidth)
        }
    }

    /// The same channel again as a stream the server packages. nil when the server offers none.
    private func reopenPackaged(after source: OfferedSource, released: () -> Void) async throws -> URL? {
        if let tuner = source.liveTuner {
            activeLiveTuner = nil
            releaseTuner(tuner, reason: "the source's own stream did not play")
            released()
        }
        let offer = try await openLiveTuner(maxStreamingBitrate: PlaybackCapabilities.liveCopyCeilingBitrate,
                                            enableDirectPlay: false)
        guard let packaged = offer.sources.first else { return nil }
        playSessionID = offer.session?.rawValue
        mediaSourceID = packaged.id
        activePlaybackSource = packaged
        activeLiveTuner = packaged.liveTuner
        return livePlayback?.liveServerRoutes(for: packaged).transcode
    }

    /// Mirror the engine's live-edge publishers into @Observable fields for the DVR transport (no-polling Combine, same as VOD). Single-shot per session via the `hasLiveEdgeObservers` latch; `cancellables` is wiped on teardown/episode-transition, and a live retune re-runs loadLiveStream on the SAME view model.
    func observeLiveEdge() {
        guard !hasLiveEdgeObservers else { return }
        hasLiveEdgeObservers = true
        player.clock.$seekableLiveRange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] range in self?.liveSeekableRange = range }
            .store(in: &cancellables)
        player.clock.$isAtLiveEdge
            .receive(on: DispatchQueue.main)
            .sink { [weak self] atEdge in self?.isAtLiveEdge = atEdge }
            .store(in: &cancellables)
        player.clock.$behindLiveSeconds
            .receive(on: DispatchQueue.main)
            .sink { [weak self] behind in self?.behindLiveSeconds = behind }
            .store(in: &cancellables)

        // DVR scrubber baseline: map the playhead across the seekable window into `progress` (live duration is 0, so VOD progress math would pin it to 0; the main $currentTime sink skips its progress write for live, making this the sole writer during a live session).
        player.clock.$currentTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] time in
                guard let self, self.isLiveSession, !self.isScrubbing else { return }
                guard let range = self.liveSeekableRange else { return }
                // Sodalite#104: the anchor is where the KNOB is, so a press moves from what the
                // viewer sees. Its distance behind the edge comes from THIS tick rather than from the
                // mirrored property, which arrives on a separate sink from the same publish and would
                // be one tick stale at exactly the moment a press reads it.
                let behind = max(0, range.upperBound - time)
                let edge = Self.liveEdgeWallClock()
                let block = Self.liveRailBlock(
                    programs: Self.railPrograms(window: self.liveProgramWindow,
                                                launched: self.liveProgram),
                    playheadWallClock: edge.addingTimeInterval(-behind),
                    liveEdgeWallClock: edge,
                    fallbackSpanSeconds: liveDVRWindowSeconds)
                self.progress = Self.liveRailGeometry(
                    block: block, liveEdgeWallClock: edge, behindLiveSeconds: behind,
                    residentSeconds: range.upperBound - range.lowerBound).playhead
            }
            .store(in: &cancellables)
    }

    /// Sodalite#104: the depth this session asks the engine to record, which is also the width of the
    /// rail on a channel with no guide data. One number for both, because a rail whose scale is not
    /// the window it represents is the defect this issue exists for.
    var liveDVRWindowSeconds: Double {
        let limit = activePlaybackSource?.liveRoute?.rewindLimit?.inSeconds ?? .infinity
        return min(preferences.liveBufferDepth.seconds, limit)
    }

    /// Sodalite#104: the stretch of wall clock the rail spans.
    ///
    /// A live rail needs a denominator that does NOT move while the viewer holds still, and the only
    /// honest one is a block of time. The programme on air is that block where the channel has guide
    /// data: its start and end are fixed, so the knob moves when time moves and at no other moment.
    /// Where there is no guide, the block is a rolling window ending at the live edge, which is the
    /// same shape one programme's width wide.
    ///
    /// What this replaces, and why it cannot come back: the seekable range's lower bound is the moment
    /// the channel was tuned and never moves, while its upper bound follows the edge, so a
    /// position-within-the-range fraction has a numerator and a denominator that both grow at one
    /// second per second and runs to 1 wherever the viewer is. Measured on a device, a viewer holding
    /// thirteen seconds behind live was drawn walking from 0.271 to 0.552 in ten seconds and would
    /// have reached 0.97 after five minutes without ever moving.
    struct LiveRailBlock: Equatable {
        let start: Date
        let end: Date
        /// The programme this block frames, nil when the rail is a rolling window instead.
        let program: Program?

        var seconds: Double { Swift.max(0, end.timeIntervalSince(start)) }

        /// Where a wall clock sits across the block, clamped onto it.
        func fraction(at wallClock: Date) -> Float {
            guard seconds > 0 else { return 1 }
            return Float(Swift.max(0, Swift.min(1, wallClock.timeIntervalSince(start) / seconds)))
        }

        /// The wall clock a fraction of the rail names.
        func wallClock(at fraction: Float) -> Date {
            start.addingTimeInterval(Double(fraction) * seconds)
        }

        /// Quarter-hour marks across the block, on the WALL clock rather than on the block's own
        /// length: a programme that starts at 20:15 has its marks at 20:30 and 20:45, which is where
        /// a viewer reading a clock expects them. Empty for a block too long to mark usefully.
        var quarterHourFractions: [Double] {
            guard seconds > 0, seconds <= 12 * 3600 else { return [] }
            let quarter: TimeInterval = 15 * 60
            let startRef = start.timeIntervalSinceReferenceDate
            var marks: [Double] = []
            var t = (startRef / quarter).rounded(.down) * quarter
            while t < end.timeIntervalSinceReferenceDate {
                let fraction = (t - startRef) / seconds
                if fraction > 0.001, fraction < 0.999 { marks.append(fraction) }
                t += quarter
            }
            return marks
        }
    }

    /// Sodalite#104: what the rail is drawn from.
    struct LiveRailGeometry: Equatable {
        let playhead: Float
        /// Where the session's own recording starts. Everything to the left of it aired before the
        /// tune, or has fallen out of the DVR window, and cannot be played.
        let availableFrom: Float
        /// Where the live edge sits inside the block, which is only the right end while the programme
        /// on air is the one being watched.
        let liveEdge: Float
    }

    /// The block the PLAYHEAD is inside, which on a timeshifted session is not the programme on air.
    static func liveRailBlock(programs: [Program],
                              playheadWallClock: Date,
                              liveEdgeWallClock: Date,
                              fallbackSpanSeconds: Double) -> LiveRailBlock {
        if let program = programs.first(where: { $0.isAiring(at: playheadWallClock) }),
           let start = program.startDate, let end = program.endDate, end > start {
            return LiveRailBlock(start: start, end: end, program: program)
        }
        return LiveRailBlock(start: liveEdgeWallClock.addingTimeInterval(-fallbackSpanSeconds),
                             end: liveEdgeWallClock, program: nil)
    }

    /// The live edge as a wall clock. Every DVR reads the newest media it holds as "now": the true
    /// broadcast time of that frame is the encoder's and the segmenter's latency behind it, which
    /// nothing in the session can measure, and which is seconds against a block that is half an hour.
    static func liveEdgeWallClock(now: Date = Date()) -> Date { now }

    /// Where the playhead, the recording and the live edge sit on the block.
    static func liveRailGeometry(block: LiveRailBlock,
                                 liveEdgeWallClock: Date,
                                 behindLiveSeconds: Double,
                                 residentSeconds: Double) -> LiveRailGeometry {
        let playheadAt = liveEdgeWallClock.addingTimeInterval(-Swift.max(0, behindLiveSeconds))
        let floorAt = liveEdgeWallClock.addingTimeInterval(-Swift.max(0, residentSeconds))
        return LiveRailGeometry(playhead: block.fraction(at: playheadAt),
                                availableFrom: block.fraction(at: floorAt),
                                liveEdge: block.fraction(at: liveEdgeWallClock))
    }

    /// The seconds on the session axis that a scrub position names, clamped to what can be played.
    ///
    /// The rail speaks wall clock and the engine speaks session seconds, and the live edge is the one
    /// place the two axes are pinned to each other.
    static func liveScrubTarget(scrubProgress: Float,
                                block: LiveRailBlock,
                                liveEdgeWallClock: Date,
                                seekable: ClosedRange<Double>) -> Double {
        let behind = liveEdgeWallClock.timeIntervalSince(block.wallClock(at: scrubProgress))
        let target = seekable.upperBound - behind
        return Swift.min(Swift.max(target, seekable.lowerBound), seekable.upperBound)
    }

    /// Sodalite#104: has a scrub arrived at the live edge, which is the bar's return-to-live
    /// affordance?
    ///
    /// The edge is a PLACE on the rail, and on a programme block it is not the right end of it: the
    /// stretch that has not aired is drawn but cannot be aimed at, and a viewer an hour behind is
    /// inside an earlier programme whose end is itself in the past. Asking the question against the
    /// edge rather than against the end of the rail is what keeps those two cases apart.
    ///
    /// This used to be `>= 0.99`, a fraction of the DVR window standing in for a distance from live.
    /// A window is not a fixed length: 1% of it is 18 s at a 30 minute depth, 6 s at ten minutes and
    /// 1.2 s at two, so the same press meant different things on the same channel depending on how
    /// long it had been playing.
    static func liveScrubReachedLiveEdge(scrubProgress: Float, liveEdge: Float) -> Bool {
        scrubProgress >= liveEdge
    }

    /// Sodalite#104: the rail geometry for the session as it stands.
    ///
    /// Both transport bars read this one value. The tvOS round that shipped with the view holding
    /// its own copy of the arithmetic is exactly why it lives here: the copy drifted, and the badge
    /// and the knob then disagreed about the same stepping edge.
    var liveRail: LiveRailGeometry {
        guard let range = liveSeekableRange else {
            return LiveRailGeometry(playhead: 1, availableFrom: 0, liveEdge: 1)
        }
        return Self.liveRailGeometry(block: liveRailBlock,
                                     liveEdgeWallClock: Self.liveEdgeWallClock(),
                                     behindLiveSeconds: behindLiveSeconds,
                                     residentSeconds: range.upperBound - range.lowerBound)
    }

    /// The block the rail is drawn across right now: the programme the playhead is inside, or a
    /// rolling window where the channel has no guide data.
    var liveRailBlock: LiveRailBlock {
        let edge = Self.liveEdgeWallClock()
        return Self.liveRailBlock(
            programs: Self.railPrograms(window: liveProgramWindow, launched: liveProgram),
            playheadWallClock: edge.addingTimeInterval(-max(0, behindLiveSeconds)),
            liveEdgeWallClock: edge,
            fallbackSpanSeconds: liveDVRWindowSeconds)
    }

    /// Sodalite#104: the guide the rail reads.
    ///
    /// The fetched window, or the programme the session was LAUNCHED with until that window arrives.
    /// Without the second half the rail spends the first minutes of every session on its no-guide
    /// fallback while the title overlay above it already names the programme: reported from a device
    /// as a rail labelled 3:27 to 4:57 under a title that read "Loudenvielle, Highlights", which is
    /// the rolling window (ninety minutes of buffer depth, ending at "now") wearing a programme's
    /// clothes.
    static func railPrograms(window: [Program],
                             launched: Program?) -> [Program] {
        window.isEmpty ? [launched].compactMap { $0 } : window
    }

    /// What follows the block on screen, for the next-up line. Nil while the guide says nothing about
    /// what comes after it, which is also what a rolling-window rail reports.
    var liveNextProgram: Program? {
        let blockEnd = liveRailBlock.end
        return liveProgramWindow
            .filter { ($0.startDate ?? .distantPast) >= blockEnd }
            .min { ($0.startDate ?? .distantFuture) < ($1.startDate ?? .distantFuture) }
    }

    /// What a live bar draws the knob at: the in-flight scrub while scrubbing, else the rail.
    var liveDisplayedProgress: Float {
        isScrubbing ? scrubProgress : liveRail.playhead
    }

    /// How far behind the live edge the playhead sits, as a transport label.
    static func liveBehindLabel(seconds: Double) -> String {
        let behind = max(0, Int(seconds))
        return String(format: "-%d:%02d", behind / 60, behind % 60)
    }

    /// The position a live bar prints where a VOD bar prints elapsed time: how far the playhead is
    /// from the live edge, or the wall clock of the picture once it is AT the edge.
    ///
    /// A live session has no elapsed time worth reading (it would be seconds since the tune) and no
    /// remaining time at all, which is what left the iOS bar printing -00:00 next to a thirty second
    /// rewind. It used to print the word LIVE at the edge, which the badge at the other end of the
    /// same row was already saying: on the phone the two sit close enough together to read as a
    /// stutter. The badge keeps that word, this slot keeps a number in both states, and the slot
    /// never goes empty, which would walk the play button off centre every time the edge is crossed.
    var livePositionLabel: String {
        Self.livePositionLabel(
            isAtLiveEdge: isAtLiveEdge,
            behindLiveSeconds: behindLiveSeconds,
            playheadWallClock: Self.liveEdgeWallClock()
                .addingTimeInterval(-max(0, behindLiveSeconds)))
    }

    static func livePositionLabel(isAtLiveEdge: Bool,
                                  behindLiveSeconds: Double,
                                  playheadWallClock: Date) -> String {
        isAtLiveEdge ? clockLabel(for: playheadWallClock)
                     : liveBehindLabel(seconds: behindLiveSeconds)
    }

    /// A wall clock as every live label prints it, so the rail's two ends, the clock tracking the
    /// knob and the position slot cannot disagree about the format.
    static func clockLabel(for date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    /// Snap back to the live edge and play there (the return-to-live chip, and a scrub that reaches
    /// the edge).
    ///
    /// Sodalite#104: the chip supersedes a scrub that has not committed. Without this the rail would
    /// keep drawing a `scrubProgress` the viewer has just overruled, and any pending commit would
    /// seek back out of live a fraction of a second after the return landed.
    ///
    /// Round 3: arriving at live means watching it. A session left paused there is behind the edge a
    /// second later, so the badge would give the edge up again and the chip would come back for the
    /// press the viewer just made. The resume used to be a `thenPlay:` parameter that only the scrub
    /// commit passed, so both buttons that ARE Return to Live left a paused session paused; there is
    /// no parameter left to forget.
    func returnToLiveEdge() {
        let resume = !isPlaying
        skipCommitTask?.cancel()
        skipCommitTask = nil
        seekReadout = nil
        isScrubbing = false
        scrubPreview.clear()
        pendingSkipBackOrigin = nil
        skipBackBurstOrigin = nil
        Task {
            await player.seekToLiveEdge()
            if resume { player.play() }
        }
    }

    /// Commit a live (DVR) scrub: map `scrubProgress` (0...1) across the
    /// current `liveSeekableRange` and seek, clamped to the window. Scrubbing
    /// fully right (>= 0.99) snaps to the live edge rather than seeking near
    /// it, so the right edge doubles as the return-to-live affordance in v1.
    func commitLiveScrub(thenPlay: Bool = false) {
        guard isScrubbing,
              let range = liveSeekableRange,
              range.upperBound > range.lowerBound else {
            if isScrubbing { noteScrubDiscarded("the live session has no seekable range to map it across") }
            isScrubbing = false
            pendingSkipBackOrigin = nil
            skipBackBurstOrigin = nil
            return
        }
        let p = scrubProgress
        // Mirror VOD commit: set progress before clearing isScrubbing so displayedProgress doesn't flash back to the pre-scrub value before the seek lands.
        progress = p
        isScrubbing = false
        scrubPreview.clear()

        if Self.liveScrubReachedLiveEdge(scrubProgress: p, liveEdge: liveRail.liveEdge) {
            pendingSkipBackOrigin = nil
            skipBackBurstOrigin = nil
            returnToLiveEdge()
            scheduleControlsHide()
            return
        }

        // Sodalite#104: across the RAIL's block, which is what the viewer aimed along.
        let target = Self.liveScrubTarget(scrubProgress: p, block: liveRailBlock,
                                          liveEdgeWallClock: Self.liveEdgeWallClock(),
                                          seekable: range)
        openSkipBackSubtitlesIfNeeded(targetTime: target)
        Task {
            await player.seek(to: target)
            if thenPlay { player.play() }
            scheduleControlsHide()
        }
    }

    /// Feed the scrub preview during a live scrub: map the scrub fraction
    /// across the DVR window to absolute session seconds (the same math
    /// commitLiveScrub uses for the seek).
    func updateLiveScrubPreview() {
        guard let range = liveSeekableRange, range.upperBound > range.lowerBound else { return }
        // Mirror commitLiveScrub, through the same rule and the same span, so the preview matches
        // where the commit lands.
        let edge = liveRail.liveEdge
        let p = Self.liveScrubReachedLiveEdge(scrubProgress: scrubProgress, liveEdge: edge)
            ? edge : scrubProgress
        scrubPreview.update(targetSeconds: Self.liveScrubTarget(
            scrubProgress: p, block: liveRailBlock,
            liveEdgeWallClock: Self.liveEdgeWallClock(), seekable: range))
    }

    /// Sodalite#104: the engine moved the resume because the pause outlived the buffer.
    ///
    /// A session paused for longer than its DVR depth has had the position it was parked on evicted by
    /// the sliding window, so there is nothing to resume from and the engine clamps into what is still
    /// held. That is the right answer and it used to happen in silence: measured on the harness with a
    /// 30 s window and a 70 s pause, the resume landed fourteen seconds further on without a word.
    ///
    /// The sentence names what the viewer LOST, not where the playhead went, because that is the part
    /// they cannot see for themselves: the rail already shows the position, and the badge already says
    /// whether it is live.
    func noteLiveResumeClamped(_ clamp: LiveResumeClamp) {
        LogTap.shared.note(String(
            format: "[Live] #104 resume clamped: skipped %.1fs, resuming %.1fs behind live",
            clamp.skippedSeconds, clamp.behindLiveSeconds))
        guard clamp.skippedSeconds >= 1 else { return }
        showTransientNotice(Self.liveResumeClampedNotice(skippedSeconds: clamp.skippedSeconds))
    }

    /// "The pause outlasted the live buffer, 2 minutes were not recorded."
    static func liveResumeClampedNotice(skippedSeconds: Double) -> String {
        let spelled = Duration.seconds(Int(skippedSeconds.rounded()))
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
        return String(format: String(localized: "livetv.resumeClamped",
                                     defaultValue: "The pause outlasted the live buffer, %@ were not recorded."),
                      spelled)
    }

    /// Whether a channel whose own stream dropped comes back in the server's packaged form. One drop
    /// is the source's hiccup, and packaging could cost the surround sound or be refused. A stream
    /// that never played, or dropped again right after, is one this player does not get along with.
    static func leavesOwnStream(hasPlayed: Bool, droppedAgain: Bool) -> Bool {
        !hasPlayed || droppedAgain
    }

    /// Engine `liveSourceReset` entry: a connection drop made the server restart its stream from byte 0 (Jellyfin transcode respawn), so the engine parked. Recovery is full re-negotiation (fresh PlaybackInfo, new PlaySessionId, transcode anchored at live edge, new engine load). Loop-guarded: one retune in flight, minimum spacing, bounded per session.
    func handleLiveSourceReset() {
        guard isLiveSession else {
            LogTap.shared.note("[Live] retune skipped: not a live session")
            return
        }
        // A server the outage watchdog has confirmed dead cannot serve a retune either: it would open a
        // tuner nobody answers and end in the retune-exhausted message, three attempts and a minute later.
        // The outage error is already on screen with its retry.
        guard !serverConfirmedUnreachable else {
            LogTap.shared.note("[Live] retune skipped: server confirmed unreachable")
            hostLoadActive = false
            return
        }
        guard !liveRetuneInFlight else {
            // A second reset rides on the in-flight retune; logged so a STUCK latch (hung loadLiveStream) is visible rather than silently swallowing all future recovery.
            LogTap.shared.note("[Live] retune skipped: already in flight (count=\(liveRetuneCount))")
            return
        }
        let tooSoon = lastLiveRetuneAt.map { Date().timeIntervalSince($0) < 20 } ?? false
        let changesForm = usedLiveTunerFilePath && liveFormIsPerOpen
            && Self.leavesOwnStream(hasPlayed: liveFirstPlayingAt != nil, droppedAgain: tooSoon || liveRetuneCount > 0)
        guard liveRetuneCount < 3, !tooSoon || changesForm else {
            // Every retune fails (server replays from byte 0, or transcode keeps dying); stop cycling tuners and surface. Generalized message since this gate also terminates the mid-session engine-error retune path.
            LogTap.shared.note(
                "[Live] retune EXHAUSTED (count=\(liveRetuneCount) tooSoon=\(tooSoon)); surfacing error"
            )
            hostLoadActive = false
            releaseLiveTunerIfNeeded()
            setEnginePlaybackError(message: String(
                localized: "player.error.liveRetuneExhausted",
                defaultValue: "The live stream keeps failing. Please try the channel again."
            ))
            return
        }
        // A direct-ingest source that died mid-watch is suspect; retune via the Jellyfin path, not the dead upstream. Next manual zap tries direct again (flags reset per startPlayback).
        if usedDirectLivePath {
            didAttemptLiveFallback = true
            usedDirectLivePath = false
            LogTap.shared.note("[LiveDirect] route=fallback reason=mid_session_source_reset")
        } else if usedLiveTunerFilePath, liveFormIsPerOpen, !changesForm {
            LogTap.shared.note("[LiveDirect] route=tunerfile opening again reason=mid_session_source_reset")
        } else if usedLiveTunerFilePath {
            // Same logic one route down (#70): the tuner's buffered stream died mid-watch, so retune via
            // Jellyfin's static route, which re-reads that same stream through its own copy-remux.
            didAbandonLiveTunerFile = true
            usedLiveTunerFilePath = false
            LogTap.shared.note("[LiveDirect] route=tunerfile abandoned reason=mid_session_source_reset")
        } else {
            LogTap.shared.note("[Live] retune starting (count=\(liveRetuneCount + 1), already on server route)")
        }

        liveRetuneInFlight = true
        liveRetuneCount += 1
        lastLiveRetuneAt = Date()
        hostLoadActive = true
        Task { [weak self] in
            guard let self else { return }
            await self.retuneLiveStream()
            self.liveRetuneInFlight = false
        }
    }

    /// Waits before each retained-history retry. The source just repeated media the engine already
    /// played, so an immediate retry reads the same repeat; the wait lets it move on.
    static let liveReplayRetryDelays: [Double] = [5, 15]

    /// Engine `liveSourceReplayExhausted` entry (AetherEngine#747): the source repeated media the
    /// engine had already played and its own reopens found nothing new. Unlike `liveSourceReset`, the
    /// session still holds the DVR window and the packet history, and a retune would throw both away
    /// (and can replay the broadcast again). So retry on that session after a wait, twice, and only
    /// then retune. A `false` from the engine means the session cannot continue (custom ingest
    /// without a reopen, changed track layout): retune at once.
    func handleLiveSourceReplayExhausted() {
        guard isLiveSession, !serverConfirmedUnreachable, !liveRetuneInFlight else {
            LogTap.shared.note("[Live] replay retry skipped: retune in flight or server unreachable")
            return
        }
        guard liveReplayRetryCount < Self.liveReplayRetryDelays.count else {
            LogTap.shared.note("[Live] replay retries spent (\(liveReplayRetryCount)); retuning")
            handleLiveSourceReset()
            return
        }
        let delay = Self.liveReplayRetryDelays[liveReplayRetryCount]
        liveReplayRetryCount += 1
        let attempt = liveReplayRetryCount
        let session = playSessionID
        LogTap.shared.note("[Live] source repeated itself; retry \(attempt) on the same session in \(Int(delay))s")
        liveReplayRetryTask?.cancel()
        liveReplayRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            // A zap or retune in the meantime owns the session now; this retry belongs to the old one.
            guard let self, !Task.isCancelled, self.playSessionID == session, !self.liveRetuneInFlight else { return }
            self.liveReplayRetryTask = nil
            if self.player.retryLiveSourceRecovery() {
                LogTap.shared.note("[Live] replay retry \(attempt) accepted, cache and history kept")
            } else {
                LogTap.shared.note("[Live] replay retry \(attempt) refused by the engine; retuning")
                self.handleLiveSourceReset()
            }
        }
    }

    func cancelLiveReplayRetry() {
        liveReplayRetryTask?.cancel()
        liveReplayRetryTask = nil
        liveReplayRetryCount = 0
    }

    /// Live audio switch (#64): re-tune the channel with the picked stream named at load.
    ///
    /// Not a whim of the UI. The engine cannot re-point the audio of a live session on the direct
    /// route, because the ingest reader is forward-only and rebuilding that pipeline would re-consume
    /// a drained FIFO; `selectAudioTrack` refuses it and logs the refusal. Naming the stream at load
    /// works on exactly that kind of source, measured on the CLI, so a switch is a re-join: a few
    /// seconds of black, then the channel back at the live edge on the chosen track.
    ///
    /// The pick outlives this call: every later load of the session, including a recovery retune,
    /// carries it, so a dropped connection cannot quietly put the viewer back on the default track.
    func switchLiveAudioTrack(streamIndex: Int) {
        guard isLiveSession, !liveRetuneInFlight else { return }
        pendingLiveAudioStreamIndex = streamIndex
        // The live subtitle pick re-arms per load; without clearing its latches the $subtitleTracks
        // sink would treat the new session's list as one it has already handled.
        resetLiveSubtitleAutoSelect()
        liveRetuneInFlight = true
        hostLoadActive = true
        LogTap.shared.note("[Live] audio switch: retuning with stream \(streamIndex)")
        Task { [weak self] in
            guard let self else { return }
            await self.retuneLiveStream()
            self.liveRetuneInFlight = false
            self.stateLiveAudioSwitchOutcome(requested: streamIndex)
        }
    }

    /// Say where the switch landed. The engine validates the index against the re-opened container and
    /// falls back to its own pick when it does not name a real track there, which is the right
    /// behaviour and an invisible one: the viewer sees a re-join that ends on the same track and has
    /// nothing to read. A channel whose stream indices move between tunes fails exactly that way.
    private func stateLiveAudioSwitchOutcome(requested: Int) {
        let landed = player.activeAudioTrackIndex
        if landed == requested {
            LogTap.shared.note("[Live] audio switch: now on stream \(requested)")
        } else {
            LogTap.shared.note(
                "[Live] audio switch: asked for stream \(requested), landed on "
                + "\(landed.map(String.init) ?? "none") (tracks=\(player.audioTracks.map { $0.id }))"
            )
        }
    }

    /// Close the session on the server: stop report with the tuner handle, the tuner release and the
    /// orphan-transcode kill. The one close for the recovery retune, the channel zap, the outage retry
    /// and the suspension release (audit PHOST-R201).
    ///
    /// The handles are taken on entry (the fields are cleared at once) and the whole close runs inside
    /// `LiveTunerGate`, so a second close finds nothing to take and every later open waits for this one
    /// (PHOST-205, R-SESSION-CLOSE-3). Returns nil when there is nothing to close.
    /// `awaitingEncodingKill` is for the suspension release, which must finish inside its background task.
    @discardableResult
    func beginLiveSessionClose(awaitingEncodingKill: Bool = false) -> LiveSessionClose? {
        stopProgressReporting()
        let deadTuner = activeLiveTuner
        let deadSession = playSessionID
        let reportedStart = hasReportedStart
        activeLiveTuner = nil
        hasReportedStart = false
        guard reportedStart || deadTuner != nil || deadSession != nil else { return nil }
        let live = livePlayback
        // Through the player's own service, not a session-bound one, because that is the client
        // this stop has always gone through.
        let session = reportedStart || deadTuner != nil ? playbackSession.pinned(to: playbackService) : nil
        let position = completionAwarePosition
        let method = activePlayMethod
        let seriesID = item.seriesId
        let serverID = item.serverID
        let closeTuner = deadTuner.map { tunerCloseWork($0, reason: "session teardown") }
        // Unstructured, so a zap cancelling the retune that awaits this cannot drop the report mid-flight.
        let reported = Task {
            if let session {
                await Self.deliverStop(session, at: position, method: method, liveTuner: deadTuner,
                                       seriesID: seriesID, serverID: serverID)
            }
        }
        let finished = LiveTunerGate.shared.close {
            await reported.value
            await closeTuner?()
            guard let deadSession else { return }
            let session = PlaybackSessionHandle(rawValue: deadSession)
            if awaitingEncodingKill {
                try? await live?.stopTranscode(session)
            } else {
                Task.detached { try? await live?.stopTranscode(session) }
            }
        }
        return LiveSessionClose(reported: reported, finished: finished)
    }

    /// Zap and retune wait for the stop report only; `LiveTunerGate` keeps every later open behind the
    /// tuner close. The suspension release waits for all of it, inside its background task.
    func closeLiveSessionServerSide(awaitingEncodingKill: Bool = false) async {
        guard let close = beginLiveSessionClose(awaitingEncodingKill: awaitingEncodingKill) else { return }
        if awaitingEncodingKill {
            await close.finished.value
        } else {
            await close.reported.value
        }
    }

    /// Close the dead session, then re-run the live load. Engine `load` supersedes the parked session internally; a CancellationError means a newer load (channel zap) took over mid-retune.
    func retuneLiveStream() async {
        let channelID = liveChannel?.id
        let priorRetune = liveRetuneTask
        let pendingZap = zapCommitTask
        let retune = Task { [weak self] in
            await priorRetune?.value
            await pendingZap?.value
            await self?.performLiveRetune(channelID: channelID)
        }
        liveRetuneTask = retune
        await retune.value
    }

    private func performLiveRetune(channelID: String?) async {
        // A zap landed while this waited: the channel it was asked for is gone, and so is its session.
        guard liveChannel?.id == channelID else { return }
        lastIngestError = nil
        lastTunerOpenError = nil
        tileRefusal = nil
        // Close the dead session server-side BEFORE opening the new one, so an orphan ffmpeg cannot fill the server disk.
        let deadSession = playSessionID
        var ending: LiveTuneRefused?
        if let tuner = activeLiveTuner {
            ending = await livePlayback?.endedForGood(tuner)
            // "Try again" on the outage screen opened the channel anew in the meantime.
            guard activeLiveTuner == tuner else { return }
        }
        guard !isTearingDown, liveChannel?.id == channelID else { return }
        await closeLiveSessionServerSide()
        // Not loadTask, so stopPlayback cannot cancel this: a Back during the stop report or the new
        // tune has to be read off the latch, or the tune plays on behind a dismissed player.
        guard !isTearingDown, !Task.isCancelled, liveChannel?.id == channelID else { return }
        if let ending {
            LogTap.shared.note("[Live] the server ended the channel for good, no retune")
            hostLoadActive = false
            setEnginePlaybackError(message: ending.message)
            return
        }
        do {
            try await loadLiveStream()
            if isTearingDown {
                player.stop()
                releaseLiveTunerIfNeeded()
                if let fresh = playSessionID, fresh != deadSession {
                    let live = livePlayback
                    let session = PlaybackSessionHandle(rawValue: fresh)
                    Task.detached { try? await live?.stopTranscode(session) }
                }
                return
            }
            // The retune raised the flag and only the error path used to lower it, so a recovered
            // channel kept its spinner over a running picture (multiview tile, 2026-11-10).
            hostLoadActive = false
            await reportStart()
            startProgressReporting()
        } catch is CancellationError {
            // Superseded by a newer load or a zap; the zap's close releases whatever this opened.
        } catch {
            hostLoadActive = false
            releaseLiveTunerIfNeeded()
            classifyTileRefusalIfNeeded()
            setEnginePlaybackError(message: ErrorText.user(for: error))
        }
    }

    /// Release the live tuner if open. Idempotent: clears `activeLiveTuner` then fires a detached close so a slow server can't stall teardown. No-op for VOD. Belt-and-suspenders against a dropped stop report (which also carries the handle).
    func releaseLiveTunerIfNeeded() {
        guard let tuner = activeLiveTuner else { return }
        activeLiveTuner = nil
        releaseTuner(tuner, reason: "session teardown")
    }

    /// Sodalite#147: the app is on its way out of the foreground, so close the session server-side
    /// while there is still a process able to speak.
    ///
    /// Every other release hangs off a teardown that only runs on screen: a stop, a failed load, a
    /// retune. A session that ends because the DEVICE went away runs none of them, and what is left
    /// behind is a tuner and a `.ts` that grow until the server restarts, because Jellyfin has no
    /// reaper for an open live stream (#70).
    ///
    /// The signal is the engine's own pipeline, not a guess about the app. While a pipeline is up it
    /// is READING that tuner, which is exactly what the tvOS PiP window and iOS background playback
    /// are for, and closing underneath it would take the picture away from a viewer who still has it.
    /// Once the engine has torn it down, nothing is reading and the handle is dead weight. tvOS tears
    /// down on the way into the background (no grace window there), iOS defers a paused teardown by
    /// its 15 s window, so the wait covers both and gives up rather than guessing.
    ///
    /// `liveTunerReleasedWhileSuspended` is the answer, and it has to be a stored flag rather than a
    /// return value: this runs in a task that is long finished by the time the foreground return asks,
    /// and a released tuner is what makes that return a tune rather than a resume, because there is
    /// nothing left to resume onto.
    /// Sodalite#175: a multiview tile hidden behind another tile's full screen hands its tuner back the
    /// way a suspension does; `retuneLiveStream()` brings it back when the grid shows again.
    /// True when the tuner really went back. A direct-route tile holds none and a failed one shows an
    /// error, so there is nothing to bring back for them (audit PHOST-203).
    func parkHiddenLiveTile() async -> Bool {
        guard isLiveSession, activeLiveTuner != nil, errorMessage == nil, tileRefusal == nil else { return false }
        player.stop()
        liveTunerReleasedWhileSuspended = false
        await releaseLiveSessionForSuspension(waitingForTeardownUpTo: 5)
        return liveTunerReleasedWhileSuspended
    }

    func releaseLiveSessionForSuspension(waitingForTeardownUpTo timeout: TimeInterval) async {
        guard isLiveSession, let deadTuner = activeLiveTuner else { return }
        let deadSession = playSessionID
        let deadline = Date().addingTimeInterval(timeout)
        while player.playbackBackend != .none, Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        // Coming back to the foreground cancels the WAIT and nothing else. A session still holding a
        // live pipeline is one the viewer can still see, and the retune the return decides on closes
        // the old tuner itself before it opens the next.
        guard !Task.isCancelled else { return }
        guard player.playbackBackend == .none else {
            LogTap.shared.note(
                "[Live] #147 suspension: the pipeline is still up after \(Int(timeout))s "
                + "(PiP or background playback), leaving the tuner open")
            return
        }
        // A retune or zap that ran during the wait already closed this tuner and opened its own.
        guard activeLiveTuner == deadTuner, playSessionID == deadSession else { return }

        liveTunerReleasedWhileSuspended = true
        // Same three as a retune, and in the same order: the stop report carries the handle and is
        // also what clears the session the server still lists as playing, the encoding kill is
        // addressed to this device and this play session, and the explicit close is the belt to that
        // report's braces.
        await closeLiveSessionServerSide(awaitingEncodingKill: true)
        LogTap.shared.note(
            "[Live] #147 suspension: closed the live session server-side, key="
            + "\(Self.liveLogToken(deadTuner.rawValue))")
    }

    /// Whether the server's probe failed to identify the source's video codec (no streams, or a video stream without a codec). Jellyfin can't stream-copy what it couldn't identify, so the high copy ceiling silently becomes a 200 Mbps ENCODE target (HTTP 500); route through the bounded re-encode cap up front, where ffmpeg's runtime probe may still read it.
    static func liveSourceVideoCodecUnknown(_ source: OfferedSource) -> Bool {
        guard let video = source.tracks?.first(where: { $0.kind == .video })
        else { return true }
        return (video.codec ?? "").isEmpty
    }

    // MARK: - Route choices, decided in one place so a test can hold them

    /// Whether a live source may go to the engine's HLS ingest, and why not when it may not.
    ///
    /// The ingest reader asks its URL for a playlist. Jellyfin's own `/LiveTv/LiveStreamFiles/` route
    /// answers with a growing MPEG-TS instead, so handing it one fails as `playlistUnreachable` and
    /// costs the tune both the attempt and the fallback before it reaches the server route it was
    /// always going to take. The tuner-backed channel WITH a TranscodingUrl was assumed not to exist;
    /// liveProfile asks Jellyfin for a copy-remux, so the server offers one for nearly every tuner
    /// channel and the old guard let all of them through (#70).
    enum LiveDirectEligibility: Equatable {
        case eligible(URL)
        /// No TranscodingUrl: nothing here is a provider-fed remux channel.
        case notARemuxChannel
        /// Path names Jellyfin's own buffered tuner stream, which is the server route's input, not a playlist.
        case pathIsJellyfinTunerFile
        /// The soundtrack only the server can build. The upstream playlist carries the original,
        /// undecodable audio, so ingesting it directly is the one route that ends in silence (#100).
        case audioNeedsServerReencode
        /// Path is missing, a local file, or otherwise not an http(s) URL.
        case pathNotAnUpstreamURL

        var logReason: String {
            switch self {
            case .eligible: "eligible"
            case .notARemuxChannel: "transcodingUrl=none"
            case .pathIsJellyfinTunerFile: "path=jellyfin_tunerfile"
            case .audioNeedsServerReencode: "audio=needs_server_reencode"
            case .pathNotAnUpstreamURL: "path=not_an_upstream_url"
            }
        }
    }

    static func liveDirectIngestEligibility(
        offersTranscode: Bool, path: LiveSourcePath?, audioNeedsServerReencode: Bool = false
    ) -> LiveDirectEligibility {
        guard offersTranscode else { return .notARemuxChannel }
        // Ahead of the path checks: this one is a statement about the SOUND, and it is the answer a
        // report on such a channel needs to see in the line.
        guard !audioNeedsServerReencode else { return .audioNeedsServerReencode }
        switch path {
        case .tunerFile: return .pathIsJellyfinTunerFile
        case .upstream(let upstream): return .eligible(upstream)
        case .other, nil: return .pathNotAnUpstreamURL
        }
    }

    /// Whether an UNOPENED answer's Path is a provider playlist the engine can ingest (#204). Stricter
    /// than the opened check because the answer is: no probed container, and on servers that predate
    /// Jellyfin's manifest check no TranscodingUrl either, so nothing in it tells a playlist from a byte
    /// stream but the extension. HDHomeRun's `/auto/v5.1` and a raw-TS entry fail it and open as before.
    static func liveUnopenedDirectUpstream(path: LiveSourcePath?) -> URL? {
        guard case .upstream(let upstream) = path,
              ["m3u8", "m3u"].contains(upstream.pathExtension.lowercased()) else { return nil }
        return upstream
    }

    /// Which server route a live tune takes. Pure, because the decision was previously observable only
    /// by reading a log line off a device, and the ranking is the whole point of #70: a TranscodingUrl
    /// that is only a stream copy loses to the tuner file it would have copied, a real re-encode does not.
    enum LiveServerRouteChoice: Equatable {
        case transcode(URL)
        case tunerFile(URL)
        case staticStream(URL)
    }

    static func chooseLiveServerRoute(
        transcodeURL: URL?,
        tunerFileURL: URL?,
        staticURL: URL?,
        transcodeIsReencode: Bool
    ) -> LiveServerRouteChoice? {
        if let transcodeURL, transcodeIsReencode { return .transcode(transcodeURL) }
        if let tunerFileURL { return .tunerFile(tunerFileURL) }
        if let transcodeURL { return .transcode(transcodeURL) }
        if let staticURL { return .staticStream(staticURL) }
        return nil
    }

}

// MARK: - Following the programme on air

extension PlayerViewModel {

    /// A live session outlives the programme it tuned into. `item` is built from the one that was on
    /// air at tune time, and both the title above the picture and the system Now Playing entry read
    /// `item`, so past a boundary they name a show that has ended while its successor is on screen
    /// (Sodalite#96).
    ///
    /// Same shape as the overview's rows: an answer about "now" carries its own expiry, and here the
    /// expiry is the programme's end. Nothing is polled between two boundaries.
    static let liveProgramMinimumInterval: TimeInterval = 30
    /// No end date to wake on: a channel without EPG, or an answer that never arrived.
    static let liveProgramBlindInterval: TimeInterval = 300

    /// Sodalite#104: how far either side of now the guide is fetched. Behind covers the deepest DVR
    /// window a session can hold plus a programme's worth of slack, so a viewer who has rewound out of
    /// the programme on air still has the block they are actually inside. Ahead is enough for the
    /// next-up line to survive a long programme without a refetch.
    static let liveProgramReachBehind: TimeInterval = 4 * 3600
    static let liveProgramReachAhead: TimeInterval = 6 * 3600

    /// When to look again at what is on air.
    static func nextLiveProgramCheck(after program: Program?, from now: Date) -> Date {
        guard let end = program?.endDate, end > now else {
            return now.addingTimeInterval(liveProgramBlindInterval)
        }
        return max(end, now.addingTimeInterval(liveProgramMinimumInterval))
    }

    func startFollowingLiveProgram() {
        liveProgramFollow?.cancel()
        guard isLiveSession, let channel = liveChannel, let service = liveTvService else { return }
        liveProgramFollow = Task { [weak self] in
            // Sodalite#104: the first look happens straight away rather than after a wait. The
            // launch context carries the programme on air and nothing else, and the rail wants the
            // span around it: which programme the playhead is inside once it timeshifts, and which
            // one follows. Waiting five minutes for that leaves the next-up line blank on a session
            // whose title bar already names the programme.
            var checkAt = Date()
            while !Task.isCancelled {
                let wait = checkAt.timeIntervalSinceNow
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard !Task.isCancelled else { return }
                guard let self else { return }
                let adopted = await self.adoptCurrentLiveProgram(channel: channel, service: service)
                checkAt = PlayerViewModel.nextLiveProgramCheck(after: adopted, from: Date())
            }
        }
    }

    /// Ask the channel what is on air and adopt it. Returns what it found, so the caller schedules
    /// against the answer rather than against what it hoped for: a failed ask reports nothing and
    /// earns the blind interval instead of a retry every thirty seconds.
    func adoptCurrentLiveProgram(
        channel: Channel, service: LiveTVBackend
    ) async -> Program? {
        let now = Date()
        // Sodalite#104: a span rather than the airing programme alone. The rail frames the block the
        // PLAYHEAD is inside, which on a timeshifted session is an earlier programme, and it names the
        // one after it. The reach behind covers the deepest DVR window the session can hold.
        let programs = (try? await service.getPrograms(
            channelIDs: [channel.id], userID: userID,
            start: now.addingTimeInterval(-PlayerViewModel.liveProgramReachBehind),
            end: now.addingTimeInterval(PlayerViewModel.liveProgramReachAhead)))?
            .sorted { ($0.startDate ?? .distantPast) < ($1.startDate ?? .distantPast) } ?? []
        // A zap cancels the follower, but a response already decoded still arrives: it must not write
        // the old channel over the new one (audit PHOST-206).
        guard !Task.isCancelled, liveChannel?.id == channel.id else { return nil }
        liveProgramWindow = programs
        guard let airing = programs.first(where: { $0.isAiring(at: now) }) else {
            LogTap.shared.note("[LiveProgram] channel=\(channel.id) nothing on air")
            return nil
        }
        guard airing.id != liveProgram?.id else { return airing }
        liveProgram = airing
        // The whole item, not just the name: the description slot carries the programme's overview,
        // and leaving the old one under a new title is the same lie one line down.
        item = MediaItem(liveChannel: channel, program: airing)
        stageInitialNowPlayingMetadata()
        LogTap.shared.note("[LiveProgram] now \(airing.name)")
        return airing
    }
}

/// The two stages of a live session close: the stop report went out, and everything (tuner close,
/// encode kill) is done.
struct LiveSessionClose {
    let reported: Task<Void, Never>
    let finished: Task<Void, Never>
}

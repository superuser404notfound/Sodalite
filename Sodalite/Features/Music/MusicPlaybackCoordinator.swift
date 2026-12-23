import Foundation
import Combine
import AVFoundation
import MediaPlayer
import AetherEngine

/// Owns music playback end-to-end: queue, transport, the shared `AetherEngine` audio-only backend,
/// audio session, Jellyfin session reporting, and the music -> video handoff teardown. Mirrors
/// `PlayerViewModel`: `@MainActor @Observable`, Combine sinks on the engine's `@Published`, fire-and-forget reports.
///
/// The engine (`DependencyContainer.playerEngine`) is a process-wide singleton shared with the video
/// player. A video load while a music queue is live triggers the engine's own `stopInternal`, tearing
/// down the audio host; `PlayerViewModel.startPlayback` announces that with `yieldToVideo()` first, and a
/// video backend appearing triggers it as well. Either clears this coordinator's state WITHOUT
/// re-stopping the engine (it has already moved on).
///
/// System Now-Playing is owned by the engine (`ownsAudioNowPlaying`); the `+NowPlaying` extension hands it
/// the track's identity and cover and the queue's next/previous at every track change.
@MainActor
@Observable
final class MusicPlaybackCoordinator {
    // Non-private because the +NowPlaying extension (separate file) accesses them.
    let engine: AetherEngine
    /// The active server's service, asked at each use: the live backend can be rebuilt for a
    /// server of another kind, and a service taken once would keep talking to the old one.
    private let playbackServiceProvider: () -> MediaPlaybackBackend
    var playbackService: MediaPlaybackBackend { playbackServiceProvider() }
    let imageService: ArtworkService
    private let userIDProvider: () -> String?
    /// A track from another server in a combined setup is streamed from, and reported to, its own
    /// server as that server's user (Sodalite#85). nil means the active server.
    private let secondaryRoute: (MediaItem) -> (service: MediaPlaybackBackend, userID: String)?
    /// Whether an item's server still takes part. A track whose server left a combined setup has no
    /// session to stream or report through, and must not fall back to the active account.
    private let isRoutable: (MediaItem) -> Bool
    /// Pins the active session for one track: the returned resolver answers with the service that
    /// session reports through, even after a profile or server switch (audit LTM-201).
    var bindActiveReporter: () -> () -> (any PlaybackReporting)?
    /// The current track's own reporter, bound when its load started.
    private var reportResolver: (() -> (any PlaybackReporting)?)?

    private(set) var queue: [MediaItem] = []
    private(set) var currentIndex: Int = 0
    private(set) var isPlaying: Bool = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0

    /// Whether the fullscreen Now-Playing screen is up, and which view presents it. Shared rather
    /// than router-local: with the sidebar the router cannot present over an album cover, so the
    /// cover hosts the player itself (see NowPlayingPresentation).
    let nowPlayingPresentation = NowPlayingPresentation()

    // MARK: - Scrubbing (see +Scrubbing)

    /// True while the user is scrubbing the fullscreen player's progress bar
    /// (touchpad pan, left/right skip, or a held spool). The bar shows
    /// `scrubProgress` instead of the live position while this is set.
    var isScrubbing = false
    /// The previewed scrub position as a 0...1 fraction of the duration.
    var scrubProgress: Double = 0
    /// The in-flight continuous (hold-to-seek) spool task; non-nil while a
    /// left/right press is held.
    var continuousSeekTask: Task<Void, Never>?
    var seekScan: SeekScan?

    var currentItem: MediaItem? {
        guard queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }
    var hasNext: Bool { currentIndex + 1 < queue.count }
    var hasPrevious: Bool { currentIndex > 0 }

    // MARK: - Session reporting bookkeeping

    private var playSessionId: String?
    private var currentMediaSourceId: String?
    /// Backs `reportSession`, rebuilt when the track, its version or its server session changes.
    @ObservationIgnored private var currentReportSession: PlaybackSession?
    private var lastProgressReport: Date = .distantPast
    /// The single in-flight track load; each transport action cancels the previous first.
    /// loadAndPlayCurrent suspends on a network fetch before engine.load, so two rapid Next presses
    /// would race their fetches and the LAST to resolve would win the engine while currentIndex / Now
    /// Playing describe the other track.
    private var loadTask: Task<Void, Never>?
    /// Load generation, checked after every await so a superseded load can't write its session ids /
    /// now-playing over the newer track's.
    private var loadGeneration = 0
    /// Distinguishes a user-driven stop / music->video handoff from a natural track end. Latched true
    /// before any teardown so the `$state` sink doesn't mistake the stop for end-of-track (`.ended`) and recursively advance.
    private var isStopping: Bool = false
    private var cancellables = Set<AnyCancellable>()
    /// Now-Playing bookkeeping (see +NowPlaying). nowPlayingArtworkItemID = item id at artwork-load start,
    /// compared on completion to drop stale artwork.
    var nowPlayingArtworkItemID: String?
    /// Cached current-track artwork so a restage keeps showing it instead of flashing the placeholder.
    /// Cleared on stop / track change.
    var cachedArtwork: MPMediaItemArtwork?
    var cachedArtworkItemID: String?

    /// Sodalite#242: the profile's normalization mode, read at every track load. Set by the container,
    /// which resolves the active profile's preferences.
    var normalizationModeProvider: () -> MusicNormalization = { .off }
    /// The profile's Atmos heights and bridge mode, read at every track load, so a TrueHD Atmos or
    /// DTS:X track in the music library keeps its heights as it does under a picture (AE#781).
    var audioDeliveryProvider: () -> (objectAudio: ObjectAudioRendering, bridgeMode: AudioBridgeMode) = {
        (.off, .surroundCompat)
    }
    /// The profile's skip interval for a direction (-1 back, else forward), read at every press.
    var skipSecondsProvider: (Int) -> Int = { _ in 10 }
    /// What the playing track was asked to do, kept until it is replaced so its log line can carry the
    /// engine's figures.
    private var normalizationRecord: MusicNormalizationRecord?

    /// The engine calls for the gapless handover (AetherEngine#1288). The engine itself outside tests.
    private let preloader: any MusicPreloading
    /// Where `.serverRouteDidChange` is heard. Tests pass their own, so another suite's route pass
    /// does not reach them.
    private let routeNotifications: NotificationCenter
    /// Whether the next track may be read ahead from its server, the stream-preload switch
    /// (Sodalite#277). Set by the container.
    var preloadsAllowedProvider: (MediaItem) -> Bool = { _ in true }

    /// A track handed to the engine, with what its reports and its normalization line need once it plays.
    private struct StagedTrack {
        let index: Int
        let itemID: String
        let mediaSourceId: String
        let playSessionId: String?
        let reportResolver: () -> (any PlaybackReporting)?
        let normalizationRecord: MusicNormalizationRecord?
    }
    /// What the engine holds for after the current track. Kept when a replace is refused, because the
    /// engine has committed to it and plays it anyway.
    private var stagedTrack: StagedTrack?
    private var preloadTask: Task<Void, Never>?

    /// True while a track load of ours is in flight.
    var isLoading: Bool { loadTask != nil }

    /// Minimum spacing between fire-and-forget progress reports.
    private static let progressReportInterval: TimeInterval = 10

    convenience init(engine: AetherEngine,
                     playbackService: MediaPlaybackBackend,
                     imageService: ArtworkService,
                     userIDProvider: @escaping () -> String?,
                     secondaryRoute: @escaping (MediaItem) -> (service: MediaPlaybackBackend, userID: String)? = { _ in nil },
                     isRoutable: @escaping (MediaItem) -> Bool = { _ in true },
                     bindActiveReporter: (() -> () -> (any PlaybackReporting)?)? = nil,
                     preloader: (any MusicPreloading)? = nil,
                     routeNotifications: NotificationCenter = .default) {
        self.init(engine: engine, playbackServiceProvider: { playbackService }, imageService: imageService,
                  userIDProvider: userIDProvider, secondaryRoute: secondaryRoute, isRoutable: isRoutable,
                  bindActiveReporter: bindActiveReporter, preloader: preloader,
                  routeNotifications: routeNotifications)
    }

    init(engine: AetherEngine,
         playbackServiceProvider: @escaping () -> MediaPlaybackBackend,
         imageService: ArtworkService,
         userIDProvider: @escaping () -> String?,
         secondaryRoute: @escaping (MediaItem) -> (service: MediaPlaybackBackend, userID: String)? = { _ in nil },
         isRoutable: @escaping (MediaItem) -> Bool = { _ in true },
         bindActiveReporter: (() -> () -> (any PlaybackReporting)?)? = nil,
         preloader: (any MusicPreloading)? = nil,
         routeNotifications: NotificationCenter = .default) {
        self.engine = engine
        self.preloader = preloader ?? engine
        self.routeNotifications = routeNotifications
        self.isRoutable = isRoutable
        // The service is taken when a track binds, so its reports stay with that session (LTM-201).
        self.bindActiveReporter = bindActiveReporter ?? { [playbackServiceProvider] in
            let service = playbackServiceProvider()
            return { service }
        }
        self.playbackServiceProvider = playbackServiceProvider
        self.imageService = imageService
        self.userIDProvider = userIDProvider
        self.secondaryRoute = secondaryRoute
        subscribeToEngine()
    }

    /// Album / playlist the queue started from, shown as the player title (per-track title is in the queue).
    private(set) var contextTitle: String?

    // MARK: - Public transport

    /// Replace the queue and start at `index` (clamped, so a raw tap position is safe). `contextTitle`
    /// is the player heading. Also requests the fullscreen Now-Playing screen.
    func play(queue items: [MediaItem], startAt index: Int, contextTitle: String? = nil) {
        // An empty queue would present a stuck "Nothing Playing" player (dismiss onChange never fires
        // since currentItem never changes). Reachable via album views whose getSongs failed into [].
        guard !items.isEmpty else { return }
        reportStopped()
        self.contextTitle = contextTitle
        queue = items
        currentIndex = max(0, min(index, items.count - 1))
        requestNowPlayingPresentation()
        startLoadingCurrent()
    }

    /// Jump to another track in the CURRENT queue, keeping queue + context title intact.
    func skip(toQueueIndex index: Int) {
        guard queue.indices.contains(index), index != currentIndex else { return }
        reportStopped()
        currentIndex = index
        startLoadingCurrent()
    }

    /// Put the fullscreen Now-Playing screen on screen (the card resumes, not restarts).
    func requestNowPlayingPresentation() {
        nowPlayingPresentation.present()
    }

    func togglePlayPause() {
        // Reactivate the audio session before a resume (see resume()).
        if !isPlaying { configureAudioSessionIfNeeded() }
        engine.togglePlayPause()
        // isPlaying / now-playing refresh come from the engine state sink.
    }

    /// Resume playback, reactivating the audio session first: the system may have deactivated it on
    /// pause, after which AVPlayer.play() yields no audio. Used by the remote/CC play command.
    func resume() {
        configureAudioSessionIfNeeded()
        engine.play()
    }

    /// Advance, or stop if exhausted. Reports PlaybackStopped for the outgoing track BEFORE mutating
    /// currentIndex: Jellyfin marks items played / bumps play counts off the stop report, so without
    /// this only the final track of a session registered in play history.
    func next() {
        if hasNext {
            reportStopped()
            currentIndex += 1
            startLoadingCurrent()
        } else {
            stop()
        }
    }

    /// Standard "previous": >3 s in (or nothing before) restarts the current track, else steps back.
    func previous() {
        switch Self.previousAction(currentTime: currentTime, loadInFlight: loadTask != nil,
                                   hasPrevious: hasPrevious) {
        case .ignore:
            return
        case .restart:
            // Restart-in-place: source is loaded, so seek is instant and keeps the play session (a
            // full loadAndPlayCurrent would re-fetch + reload for an audible gap). Explicit play()
            // after, since restarting from paused must resume (seek alone parks the engine at 0).
            Task {
                await engine.seek(to: 0)
                engine.play()
            }
        case .stepBack:
            reportStopped()
            currentIndex -= 1
            startLoadingCurrent()
        }
    }

    enum PreviousAction: Equatable { case restart, stepBack, ignore }

    /// LTM-205: while a track is loading, `currentTime` still carries the outgoing track's clock, so
    /// the decision is made on the track being loaded, which stands at its start. A press then steps
    /// back, or does nothing when there is nothing before it (the load restarts it anyway).
    nonisolated static func previousAction(currentTime: Double, loadInFlight: Bool,
                                           hasPrevious: Bool) -> PreviousAction {
        if loadInFlight { return hasPrevious ? .stepBack : .ignore }
        return currentTime > 3 || !hasPrevious ? .restart : .stepBack
    }

    func seek(to seconds: Double) {
        Task { await engine.seek(to: seconds) }
    }

    /// User-driven stop. Latches `isStopping` first so the engine's `.idle` (then `.none`) transition
    /// is not mistaken for a natural track end / handoff and does not recursively fire.
    func stop() {
        isStopping = true
        loadTask?.cancel()
        loadTask = nil
        loadGeneration += 1
        // engine.stop() clears the engine's slot itself.
        dropStagedTrack(tellEngine: false)
        reportStopped()
        logFinishedNormalization()
        engine.stop()
        queue = []
        currentIndex = 0
        isPlaying = false
        currentTime = 0
        duration = 0
        playSessionId = nil
        currentMediaSourceId = nil
        reportResolver = nil
        clearNowPlayingInfo()
        isStopping = false
    }

    /// A video or live player is about to load on the shared engine. Clears OUR state without
    /// `engine.stop()` (that would stop the video that took over). The players announce this before
    /// `engine.load`, because inferring it from the backend reaching `.native` / `.software` missed a
    /// video whose load failed before a backend existed and left a dead queue behind (audit LTM-202).
    func yieldToVideo() {
        guard !queue.isEmpty else { return }
        isStopping = true
        // A music load still in flight must not finish into the engine after the handoff.
        loadTask?.cancel()
        loadTask = nil
        loadGeneration += 1
        // The video's load comes after this call and may never come (an offer that fails first), so the
        // staged track is cancelled here, or the engine would cross into it with nobody reporting it.
        dropStagedTrack(tellEngine: true)
        reportStopped()
        // The engine has already torn the audio host down; its report holds that track's figures.
        logFinishedNormalization()
        queue = []
        currentIndex = 0
        isPlaying = false
        currentTime = 0
        duration = 0
        playSessionId = nil
        currentMediaSourceId = nil
        reportResolver = nil
        clearNowPlayingInfo()
        isStopping = false
    }

    // MARK: - Load + play

    /// Cancel any in-flight load and load the current track. Single entry point for every transport
    /// action so loads are strictly serialized; see `loadTask`.
    private func startLoadingCurrent() {
        // The previous track's ids until PlaybackInfo answers for this one; a stop reported in that
        // window would pair the new item with the old session and the old playhead.
        currentMediaSourceId = nil
        playSessionId = nil
        reportResolver = nil
        // The engine could move on to the staged track while this load still fetches its offer.
        dropStagedTrack(tellEngine: true)
        loadTask?.cancel()
        loadGeneration += 1
        let generation = loadGeneration
        loadTask = Task { [weak self] in
            await self?.loadAndPlayCurrent(generation: generation)
            guard let self, self.loadGeneration == generation else { return }
            self.loadTask = nil
        }
    }

    private func loadAndPlayCurrent(generation: Int) async {
        guard let item = currentItem, let route = trackRoute(for: item) else { return }
        let userID = route.userID
        let playbackService = route.service
        // Bound before the first await: the reports of this track go out under the session it started in.
        reportResolver = route.reporter

        configureAudioSessionIfNeeded()

        do {
            let offer = try await playbackService.offer(PlaybackRequest(
                itemID: item.id,
                userID: userID,
                capabilities: nil,
                purpose: .music
            ))
            // Superseded while fetching (rapid Next, stop, handoff): a newer load owns the engine + bookkeeping.
            guard generation == loadGeneration else { return }
            guard let source = offer.sources.first else {
                LogTap.shared.note("[MusicCoordinator] no media source for \(item.name)")
                return
            }
            currentMediaSourceId = source.id
            playSessionId = offer.session?.rawValue

            guard let url = playbackService.audioStreamURL(
                itemID: item.id,
                versionID: source.id,
                container: source.version.container
            ) else {
                LogTap.shared.note("[MusicCoordinator] could not build audio URL for \(item.name)")
                return
            }

            // Clear the stopping latch on a fresh load so the end-of-track / handoff sinks arm for
            // this track. Here (not earlier) so a load failure leaves the latch as-is.
            isStopping = false

            logFinishedNormalization()
            let mode = normalizationModeProvider()
            let record = mode == .off ? nil : MusicNormalizationRecord(item: item, mode: mode)
            normalizationRecord = record

            let delivery = audioDeliveryProvider()
            try await engine.load(
                url: url,
                startPosition: nil,
                options: LoadOptions(
                    audioBridgeMode: delivery.bridgeMode,
                    objectAudioRendering: delivery.objectAudio,
                    audioOnly: true,
                    normalizationGainDB: record?.pick?.gainDB
                )
            )
            guard generation == loadGeneration else { return }

            // Identity and track commands BEFORE the first play(): tvOS only registers the app as the
            // system Now-Playing source (and flips the Siri Remote to a play affordance) when the card is
            // populated and handlers bound ahead of playback (WWDC17 S251). The engine bound the transport
            // commands during load.
            applyNowPlayingInfo()
            engine.play()

            reportStart()
            planNextPreload()
        } catch is CancellationError {
            // Our own supersession (loadTask.cancel() or engine generation bump); newer load owns state.
            return
        } catch {
            guard generation == loadGeneration else { return }
            LogTap.shared.note("[MusicCoordinator] load failed for \(item.name): \(error)")
            // Leave state sane: don't advance, don't flip isPlaying true.
            isPlaying = false
        }
    }

    private struct TrackRoute {
        let service: MediaPlaybackBackend
        let userID: String
        let reporter: () -> (any PlaybackReporting)?
    }

    /// The service and user a track streams from, and the reporter its reports go through. Call it
    /// synchronously, since the reporter is bound to the session active at that moment (LTM-201).
    private func trackRoute(for item: MediaItem) -> TrackRoute? {
        guard isRoutable(item) else {
            LogTap.shared.note("[MusicCoordinator] \(item.name) belongs to a server that left the combined setup")
            return nil
        }
        let route = secondaryRoute(item)
        guard let userID = route?.userID ?? userIDProvider() else { return nil }
        if let route {
            return TrackRoute(service: route.service, userID: userID, reporter: { route.service })
        }
        return TrackRoute(service: playbackService, userID: userID, reporter: bindActiveReporter())
    }

    /// The offer and stream URL of a track, as its own load would fetch them.
    private func fetchStream(for item: MediaItem, route: TrackRoute) async throws -> (source: OfferedSource, session: String?, url: URL)? {
        let offer = try await route.service.offer(PlaybackRequest(
            itemID: item.id,
            userID: route.userID,
            capabilities: nil,
            purpose: .music
        ))
        guard let source = offer.sources.first,
              let url = route.service.audioStreamURL(itemID: item.id, versionID: source.id,
                                                     container: source.version.container)
        else { return nil }
        return (source, offer.session?.rawValue, url)
    }

    // MARK: - Gapless handover (AetherEngine#1288)

    /// Hands the engine the track after the current one, so it plays on without a gap. Called once
    /// the current track plays and after every advance. A second call replaces what is staged.
    func planNextPreload() {
        preloadTask?.cancel()
        preloadTask = nil
        let queue = queue
        let allowed = preloadsAllowedProvider
        guard let index = MusicPreloadPlan.nextIndex(current: currentIndex, queueCount: queue.count,
                                                     preloadsAllowed: { allowed(queue[$0]) }) else {
            if stagedTrack != nil, preloader.cancelPreloadedNext() { stagedTrack = nil }
            return
        }
        let item = queue[index]
        guard let route = trackRoute(for: item) else {
            // A track that lost its route (its server left a combined setup) must not play from what the
            // engine still holds.
            if stagedTrack != nil, preloader.cancelPreloadedNext() { stagedTrack = nil }
            return
        }
        let generation = loadGeneration
        preloadTask = Task { [weak self] in
            let stream = try? await self?.fetchStream(for: item, route: route)
            guard let self, !Task.isCancelled, generation == self.loadGeneration,
                  self.currentIndex + 1 == index, self.queue.indices.contains(index),
                  self.queue[index].id == item.id else { return }
            self.preloadTask = nil
            guard let stream else {
                LogTap.shared.note("[MusicCoordinator] no stream to preload for \(item.name)")
                return
            }
            let mode = self.normalizationModeProvider()
            let record = mode == .off ? nil : MusicNormalizationRecord(item: item, mode: mode)
            let staged = self.preloader.preloadNext(PreloadItem(
                url: stream.url,
                token: item.id,
                normalizationGainDB: record?.pick?.gainDB,
                nowPlayingInfo: self.baseNowPlayingDict(for: item)
            ))
            guard staged else {
                LogTap.shared.note("[MusicCoordinator] engine refused the preload of \(item.name)")
                return
            }
            self.stagedTrack = StagedTrack(index: index, itemID: item.id, mediaSourceId: stream.source.id,
                                           playSessionId: stream.session, reportResolver: route.reporter,
                                           normalizationRecord: record)
        }
    }

    /// The engine could not load the staged track at the current one's end (a URL that went stale,
    /// for example). The queue moves on with a load of ours, which builds a fresh URL.
    func handleFailedAdvance(token: String) {
        guard let staged = stagedTrack, staged.itemID == token, !isStopping, loadTask == nil,
              staged.index == currentIndex + 1, queue.indices.contains(staged.index),
              queue[staged.index].id == token else {
            LogTap.shared.note("[MusicCoordinator] failed advance to \(token) ignored")
            return
        }
        LogTap.shared.note("[MusicCoordinator] the engine could not open \(token) at the join, loading it again")
        // The current track played to its end, but the engine's failed load already reset the clock, so
        // a stop at the clock would read zero and not mark it played. The one stop goes out here.
        reportStopped(at: currentItem?.runtime)
        currentIndex += 1
        startLoadingCurrent()
    }

    /// A load or stop of ours replaces whatever the engine holds, so an advance still on its way is stale.
    private func dropStagedTrack(tellEngine: Bool) {
        preloadTask?.cancel()
        preloadTask = nil
        // A refused cancel means the join is committed: the advance or failed-advance event still comes
        // and has to find the track it names.
        if tellEngine, stagedTrack != nil, !preloader.cancelPreloadedNext() { return }
        stagedTrack = nil
    }

    /// The engine moved on to a track it was handed. Does what `next()` does, without the load, since
    /// the engine already plays it. The event is the truth, so a token other than the staged one (a
    /// replace the engine refused) still moves the queue when the track is in it.
    func handleAdvanceToPreloaded(token: String) {
        let staged = stagedTrack
        stagedTrack = nil
        guard !queue.isEmpty, !isStopping, loadTask == nil else {
            LogTap.shared.note("[MusicCoordinator] advance to \(token) ignored, a load of ours replaces it")
            return
        }
        // Staged and already current: our own load of it ran (and may have failed), so it is "already on it".
        if let staged, staged.itemID == token, staged.index != currentIndex, queue.indices.contains(staged.index),
           queue[staged.index].id == token {
            guard isRoutable(queue[staged.index]) else {
                LogTap.shared.note("[MusicCoordinator] advance to \(token) lost its route, stopping")
                stop()
                return
            }
            adoptAdvance(to: staged.index, staged: staged)
            return
        }
        guard token != currentItem?.id else {
            LogTap.shared.note("[MusicCoordinator] advance to \(token) ignored, already on it")
            return
        }
        guard let index = queue.indices.first(where: { $0 > currentIndex && queue[$0].id == token })
                ?? queue.firstIndex(where: { $0.id == token }) else {
            // A join committed before the queue changed, whose replacing load failed before the engine
            // got it. Nobody owns what plays now, so it stops instead of running under another title.
            LogTap.shared.note("[MusicCoordinator] advance to \(token) is not in the queue, stopping")
            stop()
            return
        }
        guard isRoutable(queue[index]) else {
            LogTap.shared.note("[MusicCoordinator] advance to \(token) lost its route, stopping")
            stop()
            return
        }
        adoptAdvance(to: index, staged: nil)
    }

    private func adoptAdvance(to index: Int, staged: StagedTrack?) {
        // The engine's clock may already count the new track. The old one played to its end, and a
        // stop at zero would not mark it played.
        reportStopped(at: currentItem?.runtime)
        logFinishedNormalization(withEngineReport: false)
        currentIndex = index
        currentTime = 0
        if engine.duration > 0 { duration = engine.duration }
        currentMediaSourceId = staged?.mediaSourceId
        playSessionId = staged?.playSessionId
        reportResolver = staged?.reportResolver
        normalizationRecord = staged?.normalizationRecord
        applyNowPlayingInfo()
        if staged != nil {
            reportStart()
        } else {
            adoptSession(forIndex: index)
        }
        planNextPreload()
    }

    /// The engine plays a track whose offer we did not keep. Fetch one for its reports.
    private func adoptSession(forIndex index: Int) {
        guard let item = currentItem, let route = trackRoute(for: item) else { return }
        reportResolver = route.reporter
        let generation = loadGeneration
        Task { [weak self] in
            let stream = try? await self?.fetchStream(for: item, route: route)
            guard let self, let stream, generation == self.loadGeneration, self.currentIndex == index,
                  self.currentItem?.id == item.id, self.currentMediaSourceId == nil else { return }
            self.currentMediaSourceId = stream.source.id
            self.playSessionId = stream.session
            self.reportStart()
        }
    }

    /// Ensure the audio session is active. Before every load and resume, NOT one-time gated: the
    /// system can deactivate on pause, after which AVPlayer.play() yields no audio until reactivated.
    /// setCategory/setActive are idempotent, so repeated calls are cheap.
    private func configureAudioSessionIfNeeded() {
        #if os(macOS)
        // There is no app-level audio session on a Mac: output is the device's, and AVPlayer plays
        // into it without being asked.
        #else
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            LogTap.shared.note("[MusicCoordinator] audio session active, category=\(session.category.rawValue)")
        } catch {
            LogTap.shared.note("[MusicCoordinator] audio session setup FAILED: \(error.localizedDescription)")
        }
        #endif
    }

    // MARK: - Normalization (Sodalite#242)

    /// Writes the outgoing track's line. Call before the engine loads or stops anything else.
    /// `withEngineReport` is false after a handover, where the engine's report already describes the new track.
    private func logFinishedNormalization(withEngineReport: Bool = true) {
        guard let record = normalizationRecord else { return }
        normalizationRecord = nil
        // Without a gain the engine ran no stage, and its report would be an older track's.
        let report = record.pick?.gainDB == nil || !withEngineReport ? nil : engine.normalizationGainReport
        LogTap.shared.note(record.logLine(report: report))
    }

    /// The setting changed: the playing track follows at once, the engine ramps to the new gain.
    func normalizationSettingChanged() {
        guard let item = currentItem, loadTask == nil, engine.playbackBackend == .audio else { return }
        let mode = normalizationModeProvider()
        guard mode != (normalizationRecord?.mode ?? .off) else { return }
        logFinishedNormalization()
        let record = mode == .off ? nil : MusicNormalizationRecord(item: item, mode: mode)
        normalizationRecord = record
        engine.setNormalizationGain(record?.pick?.gainDB)
        // The staged track carries the old gain; hand it over again with the new one.
        if stagedTrack != nil { planNextPreload() }
    }

    // MARK: - Engine observation

    private func subscribeToEngine() {
        engine.clock.$currentTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] time in
                guard let self else { return }
                self.currentTime = time
                // Throttle progress reports to at most one per interval.
                let now = Date()
                if now.timeIntervalSince(self.lastProgressReport) >= Self.progressReportInterval {
                    self.lastProgressReport = now
                    self.reportProgress()
                }
            }
            .store(in: &cancellables)

        engine.$duration
            .receive(on: DispatchQueue.main)
            .sink { [weak self] dur in
                guard let self else { return }
                guard dur > 0, dur != self.duration else { return }
                self.duration = dur
            }
            .store(in: &cancellables)

        engine.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                self.isPlaying = (state == .playing)

                // Natural end-of-track: the engine reaches `.ended` when the source runs out (#63;
                // user-driven stop latches isStopping and drives `.idle`, so matching `.ended` is exact).
                // Only treat it as such when we didn't initiate the stop, a queue is live, AND no load
                // is in flight: a Next racing the natural end already advanced but its load only leaves
                // the terminal state after the fetch, so without the loadTask gate it double-advances.
                if state == .ended, !self.isStopping, !self.queue.isEmpty, self.loadTask == nil {
                    if self.hasNext {
                        self.next()
                    } else {
                        self.stop()
                    }
                }
            }
            .store(in: &cancellables)

        engine.$playbackBackend
            .receive(on: DispatchQueue.main)
            .sink { [weak self] backend in
                guard let self else { return }
                // Music -> video handoff: a video load flips the backend to `.native`/`.software`.
                // The engine already tore the audio host down via stopInternal, so clear OUR state
                // WITHOUT engine.stop() (that would stop the video that took over). Gated on the video
                // backends so our own stop()'s `.audio -> .none` doesn't re-enter here.
                guard backend == .native || backend == .software else { return }
                guard !self.queue.isEmpty else { return }
                self.yieldToVideo()
            }
            .store(in: &cancellables)

        // The staged URL carries the address and token of the moment it was built, and a network item
        // is opened again at the current track's end. Build it again once the route moved.
        routeNotifications.publisher(for: .serverRouteDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.stagedTrack != nil || self.preloadTask != nil else { return }
                self.planNextPreload()
            }
            .store(in: &cancellables)

        // At a handover there is no `.ended`; the `.ended` sink above stays for the last track and a
        // failed preload.
        preloader.didAdvanceToPreloaded
            .receive(on: DispatchQueue.main)
            .sink { [weak self] token in
                self?.handleAdvanceToPreloaded(token: token)
            }
            .store(in: &cancellables)
        preloader.didFailAdvanceToPreloaded
            .receive(on: DispatchQueue.main)
            .sink { [weak self] token in
                self?.handleFailedAdvance(token: token)
            }
            .store(in: &cancellables)

        // Re-publish now-playing on foreground/background. tvOS sources the Home Now-Playing badge
        // from an update landing around the background transition; if the last write was while
        // foreground (music started before minimizing) the badge never appears. Re-publishing here
        // with live state gives the system a fresh entry the moment the app backgrounds.
        NotificationCenter.default.publisher(for: AppActivity.didLeaveForeground)
            .merge(with: NotificationCenter.default.publisher(for: AppActivity.didBecomeActive))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.currentItem != nil else { return }
                self.applyNowPlayingInfo()
            }
            .store(in: &cancellables)

    }

    // MARK: - Session reporting

    /// The session of the current track. Its reporter is the track's `reportResolver`, asked when a
    /// report is made and not when it is sent, so a report already on its way stays with the account
    /// it was made under.
    private var reportSession: PlaybackSession? {
        guard let item = currentItem, let mediaSourceId = currentMediaSourceId else { return nil }
        let handle = playSessionId.map(PlaybackSessionHandle.init(rawValue:))
        if let current = currentReportSession,
           current.describes(itemID: item.id, versionID: mediaSourceId, handle: handle) {
            return current
        }
        let session = PlaybackSession(itemID: item.id, versionID: mediaSourceId, handle: handle) { [weak self] in
            self?.reportResolver?()
        }
        currentReportSession = session
        return session
    }

    private var position: Duration { .playhead(seconds: currentTime) }

    private func reportStart() {
        guard let session = reportSession else { return }
        let position = position
        guard let pinned = session.pinned() else { return }
        Task { try? await pinned.start(at: position, method: .directPlay) }
    }

    private func reportProgress() {
        guard let session = reportSession else { return }
        let position = position
        guard position > .zero else { return }
        let isPaused = !isPlaying
        guard let pinned = session.pinned() else { return }
        Task { try? await pinned.progress(at: position, isPaused: isPaused, method: .directPlay) }
    }

    private func reportStopped(at endPosition: Duration? = nil) {
        guard let session = reportSession else { return }
        let position = endPosition ?? position
        guard let pinned = session.pinned() else { return }
        Task { try? await pinned.stop(at: position, method: .directPlay, liveTuner: nil) }
    }
}

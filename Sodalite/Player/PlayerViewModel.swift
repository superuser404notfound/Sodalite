import Foundation
import Combine
import Observation
import AetherEngine
import SwiftAssRenderer
import AVKit
#if canImport(UIKit)
import UIKit
#endif
import os

/// Bridges AetherEngine with Jellyfin session reporting and the custom tvOS player UI.
/// Combine subscriptions observe the engine's @Published properties (no polling timers,
/// avoids AttributeGraph cycles). Split across +Scrubbing / +NextEpisode / +SessionReporting.
@Observable
@MainActor
final class PlayerViewModel {

    // MARK: - UI State

    var isLoading = true
    /// The rebuild behind the spinner keeps the current picture mounted (an audio switch on the native
    /// path, AetherEngine#711), so the spinner sits on a scrim over it instead of on black. Decided when
    /// the spinner appears and left alone while it fades out, or the fade-out would run on black.
    var spinnerKeepsPicture = false
    /// Set by an audio switch just before the engine raises `.loading`, read by the spinner it raises.
    private var rebuildKeepsPictureRequested = false
    /// True while the host is bringing a session up (fetching playback info, calling `player.load()`, or
    /// running a live retune), independent of the engine phase. ORed with `playbackPhase` so the pre-engine
    /// load window still shows the spinner (AetherEngine#85). `didSet` keeps `isLoading` in sync. Not private:
    /// the live retune path in the `+Live` extension (separate file) drives it.
    var hostLoadActive = false {
        didSet { recomputeLoadingIndicator() }
    }
    /// Guards against stacking the live cold-transcode debounce recheck.
    private var scheduledLiveSpinnerRecheck = false
    /// The reader is fighting the source: drives the connection chip in `PlayerOverlayView`. Debounced by
    /// `connectionNoticeDelay` so a blip does not flash it, and deliberately independent of `isLoading`,
    /// which no longer covers a stall that leaves the picture running.
    var showsConnectionNotice = false
    /// True while the error on screen is a confirmed server outage, i.e. the one error worth offering a
    /// retry for (the server is expected back; nothing about the item changed).
    var canRetryAfterOutage = false
    /// One replaced-item lookup per item: the answer is the library's, so asking it twice for the same
    /// failure would only stall the error screen. Cleared per item in `resetSessionState`.
    var didAttemptReplacedItemRecovery = false
    /// Which error-screen button is highlighted. The overlay is display-only inside the player on tvOS, so
    /// the cursor lives here and `PlayerHostController`'s press handlers move it.
    var errorFocus: PlayerErrorFocus = .back
    var errorMessage: String? {
        didSet { if errorMessage != nil { onErrorShown?() } }
    }
    /// The view model gave up on this playback: no recovery is running or possible any more.
    @ObservationIgnored var onErrorShown: (() -> Void)?
    /// SF Symbol for the active error, set with `errorMessage` via `setError(from:)`.
    var errorIcon: String?
    /// Localised error headline above `errorMessage` in the overlay.
    var errorTitle: String?
    var isPlaying = false
    var showControls = false {
        // No transport over a pre-roll on tvOS (Sodalite#244), Menu leaves there and Select skips. On
        // iPhone, iPad and Mac the close button lives in the controls, so they still open.
        didSet {
            #if os(tvOS)
            if showControls && isPlayingPreroll { showControls = false }
            #endif
        }
    }
    /// iPhone Duo standing half folded: the picture sits above the fold and the controls stay below it.
    /// Set by the iOS host from the fold's reserved region; nil everywhere else.
    var foldLayout: FoldLayout?

    var currentTime: String = "00:00"
    var totalTime: String = "00:00"
    var remainingTime: String = "-00:00"
    /// The seconds behind `remainingTime`, on the same whole-second gate. Feeds the end time (Sodalite#251).
    var remainingSeconds: Double = 0
    /// When `remainingSeconds` was read. A playing title's end counts from here, not from now: the
    /// label re-evaluates at arbitrary moments between reads, and now plus a stale rest wobbles by
    /// up to a tick, enough to flip the minute back and forth when the end sits on one.
    @ObservationIgnored var remainingSampledAt: Date?
    var progress: Float = 0

    /// Fraction of the timeline whose content is cached ahead of the playhead (disk SegmentCache
    /// read-ahead on native direct play, demux frontier on the software path). Drives the buffered
    /// layer on the scrub bar. 0 on live and until a duration resolves.
    var bufferedProgress: Float = 0

    var playbackTime: Double = 0

    /// source-PTS of displayed frame, mirrored from `AetherEngine.sourceTime`; native-path
    /// AVPlayer clock = source_pts - producer.videoShiftPts, so side-demuxer cues sync off this.
    /// Equals playbackTime on the SW path.
    var subtitleTime: Double = 0

    var isScrubbing = false
    var scrubProgress: Float = 0
    var scrubTime: String = "00:00"
    var displayedProgress: Float { isScrubbing ? scrubProgress : progress }
    var scrubStartProgress: Float = 0

    var controlsFocus: ControlsFocus = .progressBar
    var trackDropdown: TrackDropdown = .none {
        didSet {
            if case .audio = oldValue { applyAudioShapingAfterMenu() }
            switch trackDropdown {
            case .subtitle, .secondarySubtitle: break
            default: subtitleMenuSecondaryLatch = nil
            }
        }
    }
    /// Whether the open tvOS subtitle menu carries its Secondary row, decided when it opened. The row
    /// depends on the active track, which a launch pick or a search download can change under an
    /// open menu, and the remote's highlight is a row index: a row appearing or vanishing above it
    /// would make Select act on its neighbour. Cleared with the menu by `trackDropdown`.
    private(set) var subtitleMenuSecondaryLatch: Bool?
    /// The iOS audio panel, which is the touch layout's own state; see `isAudioMenuOpen`.
    var audioPanelOpen = false {
        didSet { if oldValue { applyAudioShapingAfterMenu() } }
    }

    /// iOS child lock: when true, all touch input is disabled and PlayerLockOverlay is shown.
    /// Cross-platform property but only ever set on iOS; tvOS never engages it. Per player session
    /// (not persisted); survives an in-player episode change and a foreground reload (same VM instance).
    var isInputLocked = false

    // MARK: Subtitle search (Feature #4)

    enum SubtitleSearchState: Equatable {
        case idle
        case loading
        case results([RemoteSubtitleCandidate])
        case empty
        case downloading(id: String)
        case error(String)
        /// Download POST accepted but track not attached by the time polling stopped (slow CDN).
        /// Carries the requested subtitle + the external streams that existed before the download so
        /// "Try again" re-checks without re-downloading. `message` is the localized pending copy.
        case downloadTimedOut(info: RemoteSubtitleCandidate, before: [ExternalSubtitleSignature], message: String)
    }

    var subtitleSearchVisible = false
    var subtitleSearchState: SubtitleSearchState = .idle
    /// Bumped by every search and by dismissing the overlay; a result that finds it moved is stale
    /// (audit PUI-207).
    @ObservationIgnored var subtitleSearchGeneration = 0
    /// 3-letter ISO language for the next search; seeded from preferred subtitle, then device language.
    var subtitleSearchLanguage: String = "eng"

    /// Highlighted element of the subtitle-search overlay. Display-only in SubtitleSearchView;
    /// driven by PlayerHostController press handlers.
    enum SubtitleSearchFocus: Equatable {
        case language(Int)   // index into subtitleSearchLanguageOptions
        case result(Int)     // index into the current results
        case retry           // the "Try again" button in the timed-out state
    }
    var subtitleSearchFocus: SubtitleSearchFocus = .language(0)

    /// Delete-confirmation flow for an external subtitle (hold-to-delete on its dropdown row).
    /// Host-driven overlay, display-only in SubtitleDeletePromptView. Feature #4.
    enum SubtitleDeleteState: Equatable {
        case hidden
        case confirm(streamIndex: Int)
        case deleting
        case error(String)
    }
    enum SubtitleDeleteButton { case cancel, delete }
    var subtitleDeleteState: SubtitleDeleteState = .hidden
    var subtitleDeleteFocus: SubtitleDeleteButton = .cancel
    var isSubtitleDeletePromptVisible: Bool {
        if case .hidden = subtitleDeleteState { return false }
        return true
    }

    enum ControlsFocus: Hashable {
        case progressBar
        case restartButton
        case skipSegmentButton
        case nextEpisodeButton
        case chapterButton
        case episodeButton
        case audioButton
        case subtitleButton
        case qualityButton
        case speedButton
        case pictureButton
        case upscaleButton
        case pipButton
        case multiviewButton
        case infoButton
        // Live-only "Return to Live" pill (LiveTransportBar); Up from the live scrubber when
        // behind the live edge, Select fires returnToLiveEdge(). VOD button row N/A for live.
        case returnToLiveButton
    }

    /// Stats-for-nerds side panel mount flag. While true it captures all remote presses
    /// (scroll, dismiss) so the player UI behind it stays inert.
    var showStatsOverlay: Bool = false {
        didSet {
            // Reset scroll cursor on open so the user always starts at the first section.
            if showStatsOverlay && !oldValue {
                statsSectionIndex = 0
            }
        }
    }

    /// Section-anchor cursor for the stats panel; up/down shifts it, StatsOverlayView watches
    /// via `scrollTo`. Clamped by `statsSectionAnchors.count`.
    var statsSectionIndex: Int = 0

    /// The media description the stats panel renders, resolved from the session's PlaybackInfo source with
    /// the launch item behind it. Computed in one place so the panel and the section cursor cannot disagree.
    var statsSourceFacts: PlaybackSourceFacts {
        PlaybackSourceFacts.resolve(
            session: activeVersion, item: item, selectedMediaSourceID: mediaSourceID)
    }

    /// Which stats sections have content, for both the panel and the Up/Down cursor. Engine first on the
    /// video and audio gates: on a live channel and on a slim episode payload it is the only side that
    /// knows there is a track at all.
    var statsSectionAvailability: Set<Int> {
        let facts = statsSourceFacts
        let hasEngineAudio = player.audioTracks.contains { $0.id == player.activeAudioTrackIndex }
        let hasChannelDetail = liveChannel != nil || liveRoute != nil || activeLiveTuner != nil
        return StatsSection.available(
            hasVideo: player.sourceVideoWidth > 0
                || player.sourceVideoCodecName != nil
                || facts.stream(ofType: .video) != nil,
            hasAudio: hasEngineAudio || facts.stream(ofType: .audio) != nil,
            hasSubtitle: activeSubtitleIndex != nil,
            hasSourceDetail: isLiveSession ? hasChannelDetail : facts.hasAny,
            showEngineDiagnostics: preferences.showEngineDiagnostics)
    }

    /// Ordered anchor IDs per stats section; up/down cursor jumps page through them.
    static let statsSectionAnchors: [String] = [
        "stats.section.live",       // 0: always shown when stats on
        "stats.section.playback",   // 1
        "stats.section.video",      // 2
        "stats.section.audio",      // 3
        "stats.section.subtitle",   // 4
        "stats.section.file",       // 5
        "stats.section.engine",     // 6: gated by showEngineDiagnostics
        "stats.section.buffer",     // 7: gated by showEngineDiagnostics
        "stats.section.network",    // 8: gated by showEngineDiagnostics
    ]

    enum TrackDropdown: Equatable {
        case none
        case chapter(highlighted: Int)  // index into chapters
        case episode(highlighted: Int)  // index into seasonEpisodes
        case audio(highlighted: Int)   // index into audioMenuRows
        case subtitle(highlighted: Int) // index into subtitle items (0=Off, 1..=displaySubtitleStreams)
        case secondarySubtitle(highlighted: Int) // 0=Off, 1..=secondarySubtitleCandidates
        case speed(highlighted: Int)    // index into PlayerViewModel.speedOptions
        case quality(highlighted: Int)  // index into PlayerViewModel.pickerQualities
        case picture(highlighted: Int)  // index into PictureChoice.all
    }

    var isDropdownOpen: Bool { trackDropdown != .none }

    /// Every playback speed there is; index 2 = 1.0x (matches native tvOS player's stepped set). A menu
    /// lists `offeredSpeeds`.
    nonisolated static let speedOptions: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0]

    /// The speeds the running session can play. AVPlayer breaks up above 2x, the engine's software path
    /// goes to 3x (AE#1433). The front of `speedOptions`, so an index means the same in both.
    ///
    /// Never shorter than the speed in use: during a rebuild there is no host and the limit reads 2x, while
    /// 3x comes back with the session.
    var offeredSpeeds: [Float] {
        let highest = max(Self.highestSpeedIndex(upTo: player.maxSupportedRate), activeSpeedIndex)
        return Array(Self.speedOptions[...min(highest, Self.speedOptions.count - 1)])
    }

    nonisolated static func highestSpeedIndex(upTo limit: Float) -> Int {
        speedOptions.lastIndex { $0 <= limit } ?? 2
    }

    /// A session that moved to a path with a lower limit (upscaling off, a quality switch into a transcode)
    /// takes the highest speed left there, so the badge and the end time say what plays.
    func lowerSpeedToLimit() {
        let highest = Self.highestSpeedIndex(upTo: player.maxSupportedRate)
        if activeSpeedIndex > highest { selectSpeed(index: highest) }
    }

    /// What a same-item reload (a quality switch, Sodalite#87) hands to the session it starts: the
    /// engine comes back at 1.0x with nothing picked, and the viewer's choices must not depend on
    /// track memory being on to survive it.
    struct SessionCarry: Equatable {
        let subtitleStreamIndex: Int?
        let secondarySubtitleStreamIndex: Int?
        let speedIndex: Int
        /// Set by an audio pick under a transcode (Sodalite#253): the new language runs the automatic
        /// subtitle rule over the carried pick, as an in-place audio switch does.
        var reappliesSubtitleRule = false
        /// The Jellyfin audio stream playing when the reload was asked for. A transcode names it in
        /// PlaybackInfo, a direct play hands it to the engine before the first frame.
        var audioStreamIndex: Int? = nil
    }

    var pendingSessionCarry: SessionCarry?

    /// nil is the engine's own budget, 64 MB and 256 MB on the Mac. A device with 2 GB (Apple TV HD, older
    /// iPads) gets 32 MB. What does not fit goes to the session cache on disk.
    nonisolated static func sourceByteStoreMemoryBytes(physicalMemory: UInt64) -> Int? {
        physicalMemory < 5 << 29 ? 32 << 20 : nil
    }
    static let sourceByteStoreMemoryBytes = sourceByteStoreMemoryBytes(
        physicalMemory: ProcessInfo.processInfo.physicalMemory)

    /// The rate to set again after a reload, nil at normal speed (nothing to restore).
    static func rateToRestore(speedIndex: Int) -> Float? {
        let rate = speedOptions[max(0, min(speedOptions.count - 1, speedIndex))]
        return rate == 1 ? nil : rate
    }
    var activeSpeedIndex: Int = 2

    // Tracks
    var subtitleCues: [SubtitleCue] = [] {
        didSet {
            subtitleMaxCueDuration = subtitleCues.reduce(60.0) {
                max($0, $1.endTime - $1.startTime)
            }
        }
    }
    /// Longest cue duration (floor 60s) bounding the overlay's active-cue walk-back; a fixed
    /// bound dropped long PGS cues (unbounded endTimes), engine prunes bitmap cues to 300s.
    var subtitleMaxCueDuration: Double = 60
    var activeAudioIndex: Int?
    var activeSubtitleIndex: Int?

    /// Secondary companion subtitle cues (issue #47), mirrored from `engine.secondarySubtitleCues`.
    var secondarySubtitleCues: [SubtitleCue] = [] {
        didSet {
            secondarySubtitleMaxCueDuration = secondarySubtitleCues.reduce(60.0) {
                max($0, $1.endTime - $1.startTime)
            }
        }
    }
    var secondarySubtitleMaxCueDuration: Double = 60
    var activeSecondarySubtitleIndex: Int?
    /// What the overlays draw: cues of a secondary track that is not picked are never shown, whatever
    /// the mirror still holds (audit PCORE-203).
    var shownSecondarySubtitleCues: [SubtitleCue] {
        activeSecondarySubtitleIndex == nil ? [] : secondarySubtitleCues
    }
    /// Lowercased Jellyfin codec of the secondary track; gates the same raw-ASS stripper as the primary.
    var activeSecondarySubtitleCodec: String? {
        guard let index = activeSecondarySubtitleIndex else { return nil }
        return subtitleStreams.first(where: { $0.index == index })?.codec?.lowercased()
    }

    /// Audio tracks in picker order (container-default first); picker UI indexes here, not `player.audioTracks`.
    var displayAudioTracks: [TrackInfo] {
        let tracks = transcodeAudioTracks ?? player.audioTracks
        return tracks.filter { $0.isDefault } + tracks.filter { !$0.isDefault }
    }

    /// Sodalite#253: Jellyfin's HLS master carries only the audio PlaybackInfo named, so the engine
    /// lists one track and the menu offered no other language. Under a streamed transcode the menu is
    /// the source's own audio list instead, keyed by Jellyfin index, and a pick reopens the transcode
    /// with that index. nil everywhere else.
    var transcodeAudioTracks: [TrackInfo]? {
        guard servesOneAudioPerTranscode else { return nil }
        let streams = TrackSelectionMatcher.jellyfinAudioStreams(activeVersion?.tracks)
        guard !streams.isEmpty else { return nil }
        return streams.map { TrackSelectionMatcher.audioTrackInfo($0, id: $0.index) }
    }

    /// A transcoded download keeps one audio track in its file, and live has its own retune path.
    /// A copy into a server-written playlist (`servesHLSPlaylist`) is a direct stream that carries one
    /// audio just the same.
    var servesOneAudioPerTranscode: Bool {
        (activePlayMethod == .transcode || lastRouteServesHLSPlaylist)
            && !isLiveSession && !isLocalSession && !isPlayingPreroll
    }

    /// The Jellyfin index of the audio the transcode carries (`servedAudioStreamIndex`).
    var transcodedAudioStreamIndex: Int? {
        Self.servedAudioStreamIndex(requestedAudioTrack: activePlaybackSource?.requestedAudioTrack,
                                    streams: activeVersion?.tracks)
    }

    /// Subtitle streams in picker order (Jellyfin-default first); picker UI indexes here with "Off" at 0, not `subtitleStreams`.
    var displaySubtitleStreams: [MediaTrack] {
        let streams = subtitleStreams
        return streams.filter { $0.isDefault == true } + streams.filter { $0.isDefault != true }
    }

    /// Row order of the in-player subtitle menu, the one description every consumer reads: the item
    /// builders in both transport bars, the highlight navigation, the Select commit and hold-to-delete.
    /// Live drops the secondary header (a VOD feature) and the search footer (no library item to
    /// search against). The touch picker reads it too since Sodalite#279; it used to build its own rows.
    ///
    /// The Secondary row shows only with a second text track to pick, or one to turn off. tvOS used
    /// to offer it on every title, and on most it opened onto a lone "Off".
    var subtitleMenuRows: [SubtitleMenuRow] {
        SubtitleMenuLayout.rows(streams: displaySubtitleStreams,
                                supportsSecondary: subtitleMenuSecondaryLatch ?? subtitleMenuOffersSecondary,
                                supportsSearch: supportsSubtitleSearch,
                                supportsOffset: supportsSubtitleOffset)
    }

    private var subtitleMenuOffersSecondary: Bool {
        !isLiveSession && (!secondarySubtitleCandidates.isEmpty || activeSecondarySubtitleIndex != nil)
    }

    /// The Secondary row's words, in every subtitle menu.
    var secondarySubtitleMenuLabel: String {
        guard let idx = activeSecondarySubtitleIndex,
              let stream = displaySubtitleStreams.first(where: { $0.index == idx }) else {
            return String(localized: "player.subtitle.secondary.none", defaultValue: "Secondary: Off")
        }
        return String(format: String(localized: "player.subtitle.secondary.value", defaultValue: "Secondary: %@"),
                      TrackDisplayFormatter.subtitleStreamDisplayName(for: stream))
    }

    /// The offset only moves subtitles Sodalite draws itself; AVKit's own rendition ignores it.
    var supportsSubtitleOffset: Bool {
        subtitleOffsetKey != nil && activeSubtitleIndex != nil && !nativeSubtitleRenderingActive
    }

    /// Per file, not per series, and not behind `rememberTrackSelections`: the viewer set this
    /// value for this title on purpose, it is not an inferred pick.
    var subtitleOffsetKey: String? {
        guard trackMemory != nil, !isLiveSession else { return nil }
        return TrackSelectionMemory.itemKey(userID: userID, itemID: item.id)
    }

    var itemSubtitleOffset: Double {
        subtitleOffsetKey.flatMap { trackMemory?.entry(for: $0)?.subtitleOffset } ?? 0
    }

    /// What every subtitle renderer shifts by: the global delay plus this title's own offset.
    var effectiveSubtitleDelay: Double { preferences.subtitleDelaySeconds + itemSubtitleOffset }

    func stepSubtitleOffset(by steps: Int) {
        setSubtitleOffset(SubtitleOffset.stepped(itemSubtitleOffset, by: steps))
    }

    func setSubtitleOffset(_ seconds: Double) {
        guard let key = subtitleOffsetKey, seconds != itemSubtitleOffset else { return }
        trackMemory?.recordSubtitleOffset(seconds, for: key)
        LogTap.shared.note(String(format: "[Subtitles] per-title offset %.1fs (global %.2fs, ass=%@)",
                                  seconds, preferences.subtitleDelaySeconds, assRenderer != nil ? "yes" : "no"))
        assCoordinator.refreshTimeOffset()
        applySubtitleOffsetReach()
    }

    /// AetherEngine#1015: tells the engine how far ahead of the playhead this title's subtitles can be
    /// wanted. Above 0 the engine runs its forward subtitle prefetch, which on a remote MKV or MP4
    /// downloads the video a second time, so a delay of zero or later keeps it off.
    func applySubtitleOffsetReach() {
        player.maximumSubtitleOffsetSeconds = SubtitleOffset.engineReach(effectiveDelay: effectiveSubtitleDelay)
    }

    /// In-player subtitle-search reachability; VOD-only (live has no searchable library item).
    /// Also shows the subtitle button on files with zero tracks so the download entry exists (issue #15).
    var supportsSubtitleSearch: Bool { !isLiveSession && !isLocalSession }

    /// Streams eligible as SECONDARY track: text codecs only (bitmap can't stack as a companion line),
    /// never the active primary. Picker order matches `displaySubtitleStreams`.
    var secondarySubtitleCandidates: [MediaTrack] {
        displaySubtitleStreams.filter { stream in
            stream.index != activeSubtitleIndex && !Self.isBitmapSubtitle(stream)
        }
    }

    /// The one list of picture-based subtitle codecs, every spelling Jellyfin and ffprobe use. The rank
    /// functions and the downloads planner ask `isBitmapSubtitle`, not their own copies (audit PCORE-R203).
    static let bitmapSubtitleCodecs: Set<String> = [
        "pgssub", "pgs", "hdmv_pgs_subtitle", "dvbsub", "dvb_sub", "dvb_subtitle",
        "dvdsub", "dvd_sub", "dvd_subtitle", "vobsub", "xsub",
    ]

    static func isBitmapSubtitle(_ stream: MediaTrack) -> Bool {
        bitmapSubtitleCodecs.contains(stream.codec?.lowercased() ?? "")
    }

    /// Whether a subtitle stream reaches the engine as a file of its own rather than out of the played
    /// stream. An external one always does, and under a transcode every embedded one does too
    /// (Sodalite#87): the transcode renumbers the streams, and Jellyfin serves each subtitle stream as
    /// its own file. Bitmap tracks included (Sodalite#253): PGS comes back as a raw `.sup`, DVD and DVB
    /// subtitles as a one-track Matroska file, both measured on Jellyfin 12. Left out, a picked PGS
    /// track went to the SRT loader, got HTTP 400 and showed nothing.
    static func servedAsSidecar(_ stream: MediaTrack, playMethod: PlayMethod?) -> Bool {
        stream.isExternal == true || playMethod == .transcode
    }

    /// The format the engine is told a sidecar has. Jellyfin names PGS `PGSSUB`, which the engine does
    /// not read as a bitmap format, so it would label the track SubRip; `sup` is the name it knows
    /// (AE#921). The rest pass through, and the engine sniffs the file anyway.
    static func sidecarFormatHint(_ stream: MediaTrack) -> String? {
        switch stream.codec?.lowercased() {
        case "pgssub", "pgs", "hdmv_pgs_subtitle": return "sup"
        default: return stream.codec
        }
    }

    /// The engine names an embedded track by its container index, Jellyfin by its place in a list
    /// that starts with the source's external files, so every external stream numbered below an
    /// embedded one pushes its Jellyfin index one place past the container's. A track Jellyfin does
    /// not list carries its engine id in its index already (Sodalite#247).
    static func embeddedEngineTrackID(forJellyfinIndex index: Int, in streams: [MediaTrack]) -> Int {
        if let engineID = EngineSubtitleInventory.engineTrackID(forMenuIndex: index) { return engineID }
        return index - streams.filter { $0.isExternal == true && $0.index < index }.count
    }

    /// The subtitle menu for a Jellyfin stream list. Where the played file is the one the engine
    /// opened (VOD outside a transcode), the tracks the engine found and Jellyfin does not list join
    /// it (Sodalite#247). A transcode renumbers the streams and serves text tracks as files, so the
    /// engine's table says nothing about Jellyfin's there.
    func subtitleMenuStreams(from sourceStreams: [MediaTrack]) -> [MediaTrack] {
        guard !isLiveSession, !isPlayingPreroll, subtitlePlayMethod != .transcode else {
            return Self.dedupedSubtitleStreams(from: sourceStreams)
        }
        return EngineSubtitleInventory.mergedStreams(sourceStreams: sourceStreams,
                                                     engineTracks: player.subtitleTracks)
    }

    /// Re-reads the engine's track table into the VOD menu. Runs once right after the load, before
    /// the automatic pick, so a remembered or preferred track Jellyfin does not list can be chosen,
    /// and again whenever the engine publishes later (the A53 captions surface on their first data).
    func refreshEngineSubtitleInventory() {
        guard !isLiveSession, !isPlayingPreroll, subtitlePlayMethod != .transcode else { return }
        let merged = subtitleMenuStreams(from: sourceMediaStreams)
        guard merged.map(\.index) != subtitleStreams.map(\.index) else { return }
        let added = merged.compactMap { stream in
            EngineSubtitleInventory.engineTrackID(forMenuIndex: stream.index)
                .map { "\($0):\(stream.codec ?? "?")/\(stream.language ?? "und")" }
        }
        LogTap.shared.note("[Subtitles] engine adds \(added.count) track(s) Jellyfin does not list"
            + (added.isEmpty ? "" : ": " + added.joined(separator: ", ")))
        subtitleStreams = merged
    }

    func embeddedEngineTrackID(_ index: Int) -> Int {
        Self.embeddedEngineTrackID(forJellyfinIndex: index, in: sourceMediaStreams)
    }

    /// Current season's episodes sorted by indexNumber, populated lazily after startPlayback for
    /// the transport-bar episode picker. Empty for movies/single-episode; TransportBar hides button at count <= 1.
    var seasonEpisodes: [MediaItem] = []

    /// Source-container chapters from `item.chapters`, sorted by start position so the scrub-bar
    /// and dropdown iterate in playback order. TransportBar hides the button at count <= 1.
    var chapters: [Chapter] = []

    /// Original unsorted `item.chapters` index per sorted `chapters` entry (parallel array). The
    /// server's chapter-image endpoint keys on the unsorted container position, so the sort above
    /// would fetch the wrong image without this remap.
    @ObservationIgnored private var chapterImageIndices: [Int] = []

    /// Session-local picture-fill mode, seeded from `PlaybackPreferences.pictureMode` at startPlayback.
    /// Transient override, not persisted; settings owns the global default.
    var pictureMode: PlaybackPreferences.PictureMode = .original
    /// Sodalite#118: which ratio Fill zooms to. Reset with `pictureMode` at every start, like the
    /// in-player picture choice always was; `auto` follows `detectedPictureArea`.
    var fillRatio: FillRatio = .auto
    /// The previous episode's area, shown until this episode's own scan answers. Never a scan seed.
    var provisionalPictureArea: PictureArea?
    /// Where the picture sits inside the frame, once a scan or the cache said so. Per item.
    var detectedPictureArea: PictureArea?
    var pictureAreaScanState: PictureAreaScanState = .idle
    /// The size the picture is shown in, set by the host on layout; `.zero` until then.
    var pictureSurfaceSize: CGSize = .zero
    @ObservationIgnored var pictureAreaCache: PictureAreaCache = .shared
    /// Set by the host while the picture is shown somewhere this screen's zoom does not belong.
    var pictureZoomSuppressed = false {
        didSet { if oldValue != pictureZoomSuppressed { applyPictureMode() } }
    }
    /// The stills URL the scan reads (the scrub preview's source), nil when the source has none.
    @ObservationIgnored var pictureAreaScanURL: URL?
    @ObservationIgnored var pictureAreaTask: Task<Void, Never>?
    @ObservationIgnored var pictureAreaExtractor: FrameExtractor?
    @ObservationIgnored var pictureAreaRetries = 0
    /// Moves with every scan start and stop. A same-item reload keeps the generation, so this is what
    /// tells a first pass the stop left behind that its answer belongs to no one.
    @ObservationIgnored var pictureAreaScanID = 0
    /// Set by a same-item reload: the next session start keeps the viewer's picture pick.
    @ObservationIgnored var pictureChoiceCarries = false

    /// Sodalite#223: the viewer's Enhanced Upscaling choice for this video, nil while it follows the
    /// setting. Survives the reloads of the same video (quality, outage, audio), not an item switch.
    var upscalingOverride: Bool?

    /// The engine's `activeUpscale`, mirrored so the chip can be gated on it.
    var upscaleStatus: UpscaleStatus?

    /// One toggle in flight at a time: a second press during the rebuild would race the first.
    @ObservationIgnored var upscaleToggleTask: Task<Void, Never>?
    /// Which toggle owns `upscaleToggleTask`, so a cancelled one finishing late cannot clear a newer one.
    @ObservationIgnored var upscaleToggleGeneration = 0

    var videoFormat: VideoFormat = .sdr

    /// The format the badge is currently announcing, non-nil only while its window is open
    /// (Sodalite#152). Read by the tvOS overlay in place of `showControls`; see
    /// `VideoFormatAnnouncement` for why the badge stopped riding the transport.
    var announcedVideoFormat: VideoFormat?

    @ObservationIgnored var videoFormatAnnouncementTask: Task<Void, Never>?

    // MARK: - Shuffle / play queue

    /// When non-empty, playback advances through this shuffled list instead of the series
    /// successor; current item is `playQueue[queueIndex]`. Reuses the next-episode reload-in-place
    /// path to keep the engine AVPlayer alive across items (issue #15).
    var playQueue: [MediaItem] = []
    /// Index of the current item in `playQueue` (launch item = 0; `playNextEpisode()` increments).
    var queueIndex: Int = 0

    var isQueuePlayback: Bool { !playQueue.isEmpty }

    var nextEpisode: MediaItem?
    var showNextEpisodeOverlay = false
    var nextEpisodeCountdown = 10
    /// What the countdown started FROM, so the ring can draw a fraction. Not the fixed default: the
    /// user sets the length (Sodalite#67) and the no-outro fallback passes the real remaining
    /// seconds, and both have to drain one full turn of the ring.
    var nextEpisodeCountdownTotal = 10
    /// Fired once at demux EOF when there's no next episode; PlayerHostController routes it to the
    /// Menu dismiss path. Without it the player sits on a black frame with no focus target.
    var onPlaybackReachedEnd: (() -> Void)?

    // MARK: - Picture in Picture (tvOS)

    /// PiP supported on this device, and the title plays natively or would without the upscaler; the host
    /// writes it from the player bind.
    var isPiPAvailable = false
    /// Sodalite#175: the live bar shows the Multiview chip; the host writes it, iOS never does.
    var offersMultiview = false
    /// The chip is in a tile's full screen, where it returns to the grid instead of opening one.
    var multiviewReturnsToGrid = false
    @ObservationIgnored var onMultiviewRequested: (() -> Void)?
    /// AVKit's isPictureInPicturePossible; drives the transport button's enabled/dimmed state.
    var isPiPPossible = false
    /// Host hook: the AVPictureInPictureController lives host-side (PlayerPiPController).
    var onPiPStartRequested: (() -> Void)?
    /// Host hook (tvOS): content ended while the video lives in the PiP window; the coordinator closes
    /// the window and ends the session (auto-advance is disabled in PiP, see startNextEpisodeCountdown).
    var onPiPContentEnded: (() -> Void)?

    /// PiP advance capability by backend: native everywhere (5.12.0 in-place item handover); software
    /// on iOS and the Mac (the window takes the new layer; tvOS has no SW-PiP window, FB9751461).
    var pipCanAdvanceCurrentBackend: Bool {
        if player.playbackBackend == .native { return true }
        #if os(iOS) || os(macOS)
        return player.playbackBackend == .software
        #else
        return false
        #endif
    }

    /// tvOS: Picture in Picture was asked for on an upscaled title, and the reload onto the native path is
    /// still under way. The host starts the window once AVKit says it can.
    @ObservationIgnored var pipStartPending = false

    func requestPictureInPicture() {
        guard isPiPAvailable, isPiPPossible, !pipStartPending else { return }
        hideControls()
        #if os(tvOS)
        if player.currentAVPlayer == nil {
            leaveUpscalingForPictureInPicture()
            return
        }
        #endif
        onPiPStartRequested?()
    }

    // MARK: - External playback (Sodalite#156)

    /// Where the picture is while it is not on this device's own layer: an AirPlay receiver or a wired
    /// external display, nil while the local screen is showing it. The iOS overlay puts up its remote
    /// view for anything non-nil. Written by `PlayerHostController` from the external-playback KVO,
    /// which is also the reason this stays nil on tvOS, where external playback does not exist.
    private(set) var externalPlaybackDestination: ExternalPlaybackDestination?
    private var externalPlaybackDropTask: Task<Void, Never>?

    /// Applies an external-playback edge: engaging is immediate, disengaging waits out
    /// `ExternalPlaybackPresentation.dropGrace` and is cancelled by a re-engage inside it. See that
    /// constant for the reload edge the delay absorbs.
    func setExternalPlaybackDestination(_ destination: ExternalPlaybackDestination?) {
        guard let destination else {
            // Route changes arrive in bursts while a receiver disconnects, and restarting the grace on
            // each of them would push the step-down out indefinitely. The first nil owns the clock.
            guard externalPlaybackDestination != nil, externalPlaybackDropTask == nil else { return }
            externalPlaybackDropTask = Task { [weak self] in
                try? await Task.sleep(for: ExternalPlaybackPresentation.dropGrace)
                guard !Task.isCancelled, let self else { return }
                self.externalPlaybackDropTask = nil
                self.externalPlaybackDestination = nil
                // The auto-hide refused to arm for as long as the remote view stood; the picture is
                // back on this screen, so the transport goes back to hiding over it.
                self.scheduleControlsHide()
            }
            return
        }
        externalPlaybackDropTask?.cancel()
        externalPlaybackDropTask = nil
        guard externalPlaybackDestination != destination else { return }
        externalPlaybackDestination = destination
        showControlsTemporarily()
    }

    var isCountdownActive = false
    var nextEpisodeTimer: Task<Void, Never>?
    var hasFetchedNextEpisode = false
    /// AetherEngine#551: the successor's source has been warmed for this session. Once, because the
    /// successor cannot change without `resetSessionState` clearing this, and a second warm would
    /// fetch bytes the engine already holds only to throw the first set away.
    var hasWarmedSuccessor = false
    /// Successor rejected: the card was dismissed while the engine already sat in the terminal `.ended`
    /// state, where seek and play are no-ops. Routes end-of-media like end-of-content.
    var nextEpisodeCancelled = false
    /// Card dismissed while the source still runs. Scoped to one pass through the end window like
    /// `nextEpisodeCancelled`, but it only hides the card: the episode plays out and the advance still
    /// happens at the end (Sodalite#67, both used to be the same flag).
    var nextEpisodeOverlayDismissed = false

    /// Last `currentTime` seen by the next-episode hook, used to detect backward scrubs so the
    /// overlay resets; without it the show-logic is one-way and the overlay sticks on screen.
    var lastPlaybackTimeForNextEpisode: Double = 0

    /// Whole source-second last written to the `currentTime`/`remainingTime` labels. The clock ticks
    /// at 10 Hz but the labels are second-resolution, so we only re-format/re-publish when the second
    /// changes, cutting ~9/10 redundant string allocations and label invalidations per second.
    @ObservationIgnored var lastDisplayedSecond: Int = -1

    // Intro + outro + recap markers and commercial breaks, all from Jellyfin Media Segments / intro-skipper plugin in one call.
    var introSegment: Range<Duration>?
    var outroSegment: Range<Duration>?
    var recapSegment: Range<Duration>?
    var commercialSegments: [Range<Duration>] = []
    /// The segment the player currently offers to skip (intro, recap or a break), nil when there is nothing to
    /// skip. Shows the skip pill even when controls are closed, and carries the seek target.
    var activeSkipSegment: ActiveSkipSegment?
    /// Sodalite#244. Per LAUNCH, not per session: a retry, a rung switch or the next episode runs
    /// `startPlayback()` again on this view model and must not replay the pre-rolls, so
    /// `resetSessionState` leaves it alone.
    var prerollsConsumed = false
    var isPlayingPreroll = false
    @ObservationIgnored var prerollCancellables = Set<AnyCancellable>()
    @ObservationIgnored var prerollWait: CheckedContinuation<PrerollEnd, Never>?
    /// Set once per episode after auto-skip fires; keeps the time subscriber from re-triggering before
    /// the seek moves currentTime past the segment end. One latch per kind: a shared one would let the
    /// intro's auto-skip swallow a recap that follows it in the same episode.
    var didAutoSkipCurrentIntro: Bool = false
    var didAutoSkipCurrentRecap: Bool = false
    /// Breaks already auto-skipped, by start: one latch per break, so the first one can't swallow the rest.
    var autoSkippedCommercialStarts: Set<Double> = []
    /// Outro equivalent; prevents repeat auto-skip while currentTime ticks toward outro.endSeconds.
    var didAutoSkipCurrentOutro: Bool = false
    /// Skip-lockout latch: while it names a segment, `updateSkipSegmentVisibility` refuses to re-offer
    /// it, so stale pre-seek ticks (between the flag flip and the seek landing) can't revive the pill
    /// mid-fade. A different segment resolves immediately, which is what chains a recap into the intro
    /// behind it, or one break into the next. Cleared 500ms after `player.seek` returns (absorbs
    /// post-seek jitter) and on episode change.
    var didSkipCurrentSegment: ActiveSkipSegment?

    // MARK: - Dependencies

    var item: MediaItem {
        didSet { applySubtitleOffsetReach() }
    }
    let player: AetherEngine
    /// Sodalite#175: the shared-output role every live load on this engine declares. A promoted tile flips it to `.primary`.
    var sharedOutputRole: SharedOutputRole
    /// Sodalite#175: true while this view model is a multiview tile, so its stop leaves process-wide caches alone.
    var isMultiviewTile = false
    /// Sodalite#175: the last direct-ingest and tuner-open failures of this attempt, read by the tile's failure branch.
    @ObservationIgnored var lastIngestError: HLSIngestError?
    @ObservationIgnored var lastTunerOpenError: Error?
    /// Sodalite#175: why this tile could not tune, when the failures above say so. Nil outside a failed tile load.
    var tileRefusal: LiveTuneRefusal?

    /// The picture's presented shape (.zero before load): the coded size with the source's pixel
    /// aspect applied, so an anamorphic title (720x576 at 16:9) lays its overlay and window out at
    /// 1024x576 instead of the 5:4 coded grid.
    var videoSize: CGSize {
        CGSize(width: CGFloat(player.sourceVideoWidth) * videoPixelAspect,
               height: CGFloat(player.sourceVideoHeight))
    }

    /// Display-width multiplier of the source's pixels (1 on square pixels and before load).
    var videoPixelAspect: CGFloat {
        let ratio = player.sourceVideoPixelAspectRatio
        return ratio.isFinite && ratio > 0 ? CGFloat(ratio) : 1
    }

    let playbackService: MediaPlaybackBackend
    /// The backend `playbackService` belongs to, for the chapter images and the player's artwork, so
    /// they come from the same address and token as the stream. The launcher hands in its session's
    /// backend. Only without one is it looked up by the playback service, which finds nothing once
    /// a Combine secondary was rebuilt. Held for the session, so a server that leaves Combine
    /// mid-session keeps its pictures. nil for a test double.
    let mediaBackend: (any MediaBackend)?
    /// Stats for Nerds names Plex's relay, but only for a session that runs on the live connection,
    /// the one the route pass measured; a Combine secondary has its own route.
    /// A reader, like `serverReachability`: the route pass may move to or off the relay mid-session.
    let plexRelayReader: () -> Bool
    var playsOverPlexRelay: Bool { plexRelayReader() }
    /// The server's "Preload Video" switch for the next-episode warm (Sodalite#277). A reader, so a
    /// change in Settings during a binge counts at the next episode.
    let preloadsStreams: () -> Bool
    /// Only the replaced-item lookup needs it, and only for movies (an episode resolves through the
    /// playback service's own season query). Nil where no caller passes one: live, previews.
    let itemService: ItemsBackend?
    let userID: String
    /// Name of the server this session runs against, for the error sentences that identify it.
    let serverName: String
    /// The app's measured verdict about that server (Sodalite#126). A reader rather than a value,
    /// because it is consulted when an error is painted, and an outage forty minutes into a session
    /// is exactly the case it exists for. A closure rather than an environment read, because the
    /// player is presented from a UIKit modal whose SwiftUI environment starts blank.
    let serverReachability: () -> ServerReachability
    var startFromBeginning: Bool
    /// Detail-screen prefetch, saving the first round trip. Bound to the id it was fetched for and
    /// consumed only through `matching(item.id)`. The offer supplies `MediaSourceId` while the
    /// path carries `item.id`, and Jellyfin answers a crossed pair HTTP 400 (Sodalite#71).
    var cachedPlaybackInfo: PrefetchedPlaybackInfo?
    let preferences: PlaybackPreferences
    /// Sodalite#46 per-title memory; nil in contexts that do not persist picks (live, previews).
    let trackMemory: TrackSelectionMemory?

    /// Sodalite#50. A snapshot taken at construction: neither player surface offers a reveal, so it
    /// never needs to change mid-session. Nothing under Player/ reads the SwiftUI environment.
    let spoilerPolicy: SpoilerPolicy
    /// False for a user whose policy forbids video transcoding: the server would copy the video under
    /// every rung, so the session stays on Original and the picker offers nothing else (Sodalite#202).
    let canTranscodeVideo: Bool
    /// False for a user whose policy forbids audio transcoding: the server copies the soundtrack under
    /// any TranscodingUrl, so a live channel only it could make audible is refused up front (#100).
    let canTranscodeAudio: Bool

    /// When set, `startPlayback()` selects the matching PlaybackInfo source instead of first.
    /// Nil keeps default-first. Set by the detail-view version picker.
    let preferredMediaSourceID: String?
    /// The item `preferredMediaSourceID` was picked for. The version id belongs to that item only, so
    /// `launchPinnedSourceID` drops it once the session plays another one (audit PCORE-204).
    let launchItemID: String

    /// The source id to pin in PlaybackInfo for the item on screen: the launch pick while the launch
    /// item plays, nothing for any item an episode switch or a replacement brought in.
    var launchPinnedSourceID: String? { item.id == launchItemID ? preferredMediaSourceID : nil }

    /// The tracks picked on the detail page (Sodalite#250). Bound to the launch item like the version.
    let launchTrackPick: LaunchTrackPick?
    /// Per LAUNCH, like `prerollsConsumed`: once applied, a retry or a rung switch keeps what the
    /// viewer has since chosen in the player instead of applying the page's pick again.
    private(set) var launchTrackPickConsumed = false

    /// The page's pick while it still applies: the launch item, its first resolved load.
    var pendingLaunchTrackPick: LaunchTrackPick? {
        guard !launchTrackPickConsumed, item.id == launchItemID,
              let launchTrackPick, launchTrackPick.itemID == item.id, !launchTrackPick.isEmpty else { return nil }
        return launchTrackPick
    }

    /// The page's pick has been applied: what of it landed is remembered the way an in-player pick
    /// is, and it never applies again. Recorded here rather than through `selectSubtitleTrack(userInitiated:)`,
    /// which would also rebuild an AirPlay receiver on every such start (#156).
    func recordAppliedLaunchPick(audioTrack: TrackInfo?, subtitle: RememberedSubtitle?) {
        if let key = memoryScopeKey, let pick = pendingLaunchTrackPick {
            if pick.audio != nil, let audioTrack {
                trackMemory?.recordAudio(TrackSelectionMatcher.audioSignature(audioTrack), for: key)
            }
            if pick.subtitle != nil, let subtitle {
                trackMemory?.recordSubtitle(subtitle, for: key)
            }
        }
        launchTrackPickConsumed = true
    }

    /// Sodalite#81: the downloaded file this session plays instead of asking the server. Changes on an
    /// auto-advance to another downloaded episode.
    var localDownload: DownloadedItem?
    /// Where a local session writes its progress; nil for sessions that never play a download.
    let downloadStore: DownloadStore?
    var isLocalSession: Bool { localDownload != nil }

    /// Scrub-preview thumbnail provider over the session FrameExtractor; configured in startPlayback,
    /// reset in stopPlayback.
    let scrubPreview: ScrubPreviewProvider

    // MARK: - Source outage

    /// Asks the Jellyfin server whether it is still there while the reader is stalled, and calls a
    /// terminal error when it is not. See `SourceOutageWatchdog` for why the host answers this and the
    /// engine cannot.
    @ObservationIgnored private var outageWatchdog: SourceOutageWatchdog?
    /// Latched by the watchdog's verdict. Read by the live recovery paths: retuning a channel on a server
    /// that does not answer only burns tuners.
    @ObservationIgnored var serverConfirmedUnreachable = false
    /// Position the outage interrupted, so "Try again" resumes there instead of at the item's last
    /// server-side progress report (which is up to 10s stale, and a dead server never received the last one).
    @ObservationIgnored var outageResumeSeconds: Double?
    /// Set by a retry; overrides the resume position `startPlayback()` would take from `item.userState`.
    @ObservationIgnored var resumeOverrideSeconds: Double?
    /// Stall time before the connection chip appears. Long enough that an ordinary segment-boundary
    /// hiccup never shows it.
    @ObservationIgnored static let connectionNoticeDelay: Double = 2
    @ObservationIgnored private var connectionNoticeTask: Task<Void, Never>?

    /// Session-scoped frame extractor (static stream URL); built in startPlayback, shut down in
    /// stopPlayback. Shared by `scrubPreview` and `chapterThumbnail(forIndex:)`.
    @ObservationIgnored private var frameExtractor: FrameExtractor?
    /// The extractor supersedes its in-flight decode on every new request, so the chapter rows that
    /// mount together take turns instead (see `SerialRequestQueue`).
    @ObservationIgnored private let chapterStillQueue = SerialRequestQueue()

    /// A chapter still. Prefers the Jellyfin-rendered chapter image (when `imageTag` is set, post
    /// "Chapter image extraction" task): pre-rendered, cheap, reliable. Falls back to decoding the
    /// still ourselves, which needs a deep random-access seek that flakes deeper into the file
    /// (root of issue #21). Nil if neither yields an image or index is invalid.
    func chapterThumbnail(forIndex index: Int) async -> CGImage? {
        guard chapters.indices.contains(index) else { return nil }
        let chapter = chapters[index]
        if let tag = chapter.image?.tag, !tag.isEmpty,
           let url = mediaBackend?.artworkURL(
               .chapter(itemID: item.id, index: chapterImageIndices[index], tag: tag),
               maxWidth: 320, maxHeight: nil
           ),
           let image = await Self.loadServerChapterImage(from: url) {
            return image
        }
        guard let frameExtractor else { return nil }
        let seconds = chapter.start.inSeconds
        return await chapterStillQueue.run {
            await frameExtractor.thumbnail(at: seconds, maxWidth: 320)
        }
    }

    /// Fetches + decodes a server chapter image via the shared `ImageCache` (memory-only). Auth rides
    /// the URL's `api_key` query so no header needed. `@concurrent` runs the decode off MainActor; a
    /// plain `nonisolated async` would run it on the calling actor (Sodalite#212).
    @concurrent nonisolated private static func loadServerChapterImage(from url: URL) async -> CGImage? {
        if let cached = ImageCache.shared.image(for: url) { return cached.cgImage }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        // Through ImageFetch: a payload that stops in the middle would be cached as an image and
        // drawn as one, and the HTTP entry it leaves behind would be read again on the next open
        // (Sodalite#123).
        guard case .whole(let data) = await ImageFetch.load(request),
              let image = PlatformImage(data: data) else { return nil }
        let prepared = image.preparedForDisplay() ?? image
        ImageCache.shared.store(prepared, for: url)
        return prepared.cgImage
    }

    /// Use server trickplay only when the user opted in AND the item actually has tiles.
    /// A disc folder takes the tiles regardless of the preference: it has no extractor (Sodalite#185).
    nonisolated static func shouldUseServerTrickplay(preferServer: Bool, tileSet: TrickplayTileSet?,
                                                     isDiscFolder: Bool = false) -> Bool {
        (preferServer || isDiscFolder) && tileSet != nil
    }

    /// Open-time routing-probe budget for the engine on remote direct-play / direct-stream sources (#68).
    /// Direct play and direct stream serve the original container, whose sparse HDMV PGS tracks and cover-art
    /// attachments otherwise drag the engine's `find_stream_info` to the full 50 MB / 60 s default, adding
    /// ~13-14 s before first frame over a slow connection. Video and HDR/DV signaling resolve from the first
    /// packets and every audio track interleaves early, so a 16 MB / 10 s cap keeps the audio picker complete
    /// (it reads `player.audioTracks`, which comes from this probe) while skipping the PGS tail. The subtitle
    /// picker is built from Jellyfin `MediaStreams`, and bitmap tracks select through the engine's own
    /// full-budget side-demuxer by absolute container index, so a routing probe that skips a PGS track loses
    /// nothing. Transcode sessions get a clean HLS stream with no sparse-track tail, so they keep the default.
    nonisolated static func remoteDirectPlayProbeBudget(method: PlayMethod, source: MediaVersion) -> (probesize: Int64?, maxAnalyzeDuration: Int64?) {
        switch method {
        case .transcode:
            return (nil, nil)
        case .directPlay, .directStream:
            // Live / infinite / external-URL sources (e.g. a remote .strm IPTV stream) have no fixed size and a
            // continuous, often Range-ignoring body; the sparse-tail cap starves find_stream_info and the source
            // fails or crashes the engine probe (issue #31). Only cap sized server-file remuxes (the sparse
            // PGS / cover-art tail case the cap was added for).
            let isStreaming = source.size == nil || (source.path?.hasPrefix("http") ?? false)
            return isStreaming ? (nil, nil) : (16 * 1024 * 1024, 10 * 1_000_000)
        }
    }

    // MARK: - Internal State

    var cancellables = Set<AnyCancellable>()
    /// `timelineGapSeek`, for the life of the player rather than one load (see `init`).
    @ObservationIgnored private var gapSeekSubscription: AnyCancellable?
    var progressTimer: Task<Void, Never>?
    var progressReportOnDemandTask: Task<Void, Never>?
    var controlsTimer: Task<Void, Never>?
    /// Sodalite#168: set by a play/pause press that resumed, consumed by the next `.playing`.
    var resumePressPending = false
    /// Sodalite#104: the idle a left/right press waits before it seeks, on its own field.
    ///
    /// It used to ride on `controlsTimer`, which is also the auto-hide, and every re-arm of the
    /// auto-hide therefore cancelled a scrub that had not committed yet. Pressing Up to reach the
    /// return-to-live chip does exactly that (`PlayerHostController` calls `scheduleControlsHide()`
    /// on the way), so the scrub never committed, `isScrubbing` stayed latched for the rest of the
    /// session, and the rail kept drawing the frozen `scrubProgress` instead of the playhead: the
    /// picture returned to live while the knob sat where the rewind had left it. A pending seek and
    /// an idle timer are two different things and cannot share one slot.
    var skipCommitTask: Task<Void, Never>?
    /// In-flight scan task; non-nil while a scan runs, held or latched, and advances scrubProgress
    /// until the scrub lands or is thrown away (see PlayerViewModel+Scrubbing).
    var continuousSeekTask: Task<Void, Never>?
    @ObservationIgnored var seekScan: SeekScan?
    /// In-flight initial-launch task (see `beginPlayback`), held so a back-press during the spinner
    /// can cancel it before `player.load()`; untracked it would resume after stopPlayback's
    /// player.stop() and restart playback behind a dismissed player (audio runs until app restart).
    var loadTask: Task<Void, Never>?
    /// Late fetch of the detail field level a slim launch item arrived without (Sodalite#94).
    @ObservationIgnored private var detailEnrichmentTask: Task<Void, Never>?
    /// Latched by `stopPlayback()`; startPlayback resets it at entry and re-checks after every await
    /// so a teardown racing an in-flight load (incl. next-episode / season-picker tasks, not loadTask
    /// and thus uncancellable) still bails before or stops right after `player.load()`.
    var isTearingDown = false
    /// Bumped by `startPlayback` and `stopPlayback`. A task that is not `loadTask` (cover fetch, segment
    /// fetch, subtitle search) captures it and drops its result when it moved, so a late answer never
    /// lands on the next session (audit PCORE-R204). `isTearingDown` cannot say this: `startPlayback`
    /// resets it at entry.
    @ObservationIgnored private(set) var sessionGeneration = 0
    func advanceSessionGeneration() { sessionGeneration += 1 }
    /// Once-per-session gate for `stopPlayback()`: a Back reaches it twice (dismissPlayer, then
    /// viewWillDisappear), and the second pass reads a playhead `player.stop()` already zeroed.
    /// Separate from `isTearingDown`, which other paths latch too. Reset by `startPlayback`.
    var didStopPlayback = false
    /// Sodalite#184: set while the app is suspended and until the way back has asked the server. A
    /// session that is not playing says nothing in that time, neither progress nor a stop report, nor
    /// a local download record, because what it would say may be older than what the server knows.
    @ObservationIgnored var progressReportsHeldForSuspension = false {
        didSet { playedWhileReportsHeld = false }
    }
    /// Set by the `$state` sink when the engine plays or ends while the hold above is up: a session that
    /// kept going in PiP or on background audio is the newest writer, so its stop report may go out
    /// (audit PHOST-201). Cleared whenever the hold changes.
    @ObservationIgnored var playedWhileReportsHeld = false
    /// Set when the return check closes the session without a stop report: the server's verdict wins
    /// over anything the engine did meanwhile, a Play press included (R-SESSION-CLOSE-1).
    @ObservationIgnored var stopReportVetoed = false

    /// Test seam for `player.playbackBackend`, which a test cannot set.
    @ObservationIgnored var pipelineRunningOverride: Bool?
    var pipelineRunning: Bool { pipelineRunningOverride ?? (player.playbackBackend != .none) }

    /// Raises the hold on the way into the background. A session already running in PiP (or on iOS
    /// background audio) is the newest writer from the start, and it emits no new `.playing` to say so
    /// (R-SESSION-CLOSE-2).
    func holdReportsForSuspension(pictureInPictureActive: Bool, backgroundAudioPlaying: Bool) {
        progressReportsHeldForSuspension = true
        if pictureInPictureActive || backgroundAudioPlaying { playedWhileReportsHeld = true }
    }

    /// The `$state` sink's side of the hold: latch a state only a real pipeline can produce.
    func noteEngineStateWhileHeld(_ state: PlaybackState) {
        guard state == .playing || state == .ended,
              SuspendedSessionReturn.latchesPlayed(
                  held: progressReportsHeldForSuspension,
                  backendRunning: player.playbackBackend != .none,
                  awaitingReload: isAwaitingBackgroundReload) else { return }
        playedWhileReportsHeld = true
    }
    var hasReportedStart = false
    /// What the server said when it ended this session (Silo: paused too long, or an administrator).
    /// Set once, right before the player stops; the host closes on it and shows it as a notice.
    var serverEndedNotice: String?
    /// The host's close for a session the server ended, with the notice to show where the player was
    /// opened from. The Mac player watches `serverEndedNotice` instead.
    @ObservationIgnored var onServerEndedPlayback: ((String) -> Void)?
    /// A reopen after the server lost the session is under way; if it fails, the player leaves.
    @ObservationIgnored var recoversLostSession = false
    /// The viewer was paused when the server lost the session: the reopened one pauses on its first frame.
    @ObservationIgnored var pausesAfterReopen = false
    /// Recoveries of a lost session for the item playing now, and for this player as a whole.
    @ObservationIgnored var lostRecoveriesThisItem = 0
    @ObservationIgnored var lostRecoveriesThisLaunch = 0
    /// The route's stream when its zero is not the item's (a copy remux started at a resume point).
    /// The clock, the reports and every seek go through it, so the rest of the player stays in item time.
    @ObservationIgnored var streamTimeline: StreamTimeline?
    /// `.transcode` while the route serves every subtitle as a sidecar without being a transcode
    /// (Silo's remux): the subtitle side then behaves as it does under a transcode.
    @ObservationIgnored var routeSubtitleMethod: PlayMethod?
    /// The subtitle the server burns into this item's stream (ruling R21): a pick with no sidecar URL
    /// under a transcode or a server-written playlist. Every same-item reload asks for it again; a
    /// route that is neither, an item switch, or the viewer turning it off drops it.
    @ObservationIgnored var burnedSubtitleIndex: Int?
    /// An automatic pick during the load asked for a burn; the load reopens with it once its tracks
    /// resolved (`reopenForAutomaticBurnIfPending`).
    @ObservationIgnored var burnReopenAfterLoad = false
    /// The newest session a route open started (Silo opens one per load), until a close takes it
    /// over. A reload that opens the next one releases this one, and so does a teardown that came
    /// while it was opening. nil on Jellyfin, whose routes open no session.
    @ObservationIgnored var openedRouteSession: PlaybackSession?
    /// The route the current load opened, so a refusal of its stream can be read for what it means
    /// on this backend (`MediaPlaybackBackend.notice(forRefusal:of:)`).
    @ObservationIgnored var openedRoute: PlaybackRoute? {
        didSet { if let openedRoute { lastRouteServesHLSPlaylist = openedRoute.servesHLSPlaylist } }
    }
    /// Kept like `activePlayMethod` while a reload has cleared `openedRoute`. Read off `openedRoute`,
    /// an audio pick that landed between the reopen and the new route went to the engine, which has
    /// one audio to offer, and the server was never asked for the pick. Kept across a same-item
    /// reload for that reason; an item switch clears it (`resetSessionState`).
    @ObservationIgnored var lastRouteServesHLSPlaylist = false
    /// The last play/pause state sent to Trakt, keyed by item so an auto-advance starts clean.
    var traktScrobbleState: (itemID: String, playing: Bool)?
    var hasStartedPlaying = false
    /// Resume position, used as minimum for progress reports so Jellyfin doesn't reset progress on early stop.
    var resumePosition: Duration = .zero
    var mediaSourceID: String = ""
    /// The media source this session is actually playing, exactly as PlaybackInfo returned it. The launch
    /// item is not a reliable description of it: episode rows arrive from a slim list query that carries no
    /// `MediaSources` and no `MediaStreams` at all (movies come from a detail fetch that does), so anything
    /// reading container metadata off `item` shows a full readout for a film and a half-empty one for an
    /// episode of the same library. Nil only on the remembered-URL live shortcut, which reaches the tuner
    /// without asking Jellyfin anything, and where the engine's own published source identity answers instead.
    var activePlaybackSource: OfferedSource? {
        didSet { activeVersion = activePlaybackSource?.version }
    }
    /// The file this session plays. That is the version of `activePlaybackSource`, or for a download,
    /// which asks the server nothing, the version its snapshot stored.
    private(set) var activeVersion: MediaVersion?
    var playSessionID: String?
    /// Backs `playbackSession`, which rebuilds it when the item, version or server session changes.
    @ObservationIgnored var currentPlaybackSession: PlaybackSession?
    var activePlayMethod: PlayMethod = .directPlay
    /// Sodalite#81: the route that decides which subtitle tracks are sidecars. The play method for a
    /// stream; for a download, the route the FILE came from (a transcoded file keeps its text tracks
    /// only as sidecars, while it is reported and loaded as direct play).
    var subtitlePlayMethod: PlayMethod { localSubtitleMethod ?? routeSubtitleMethod ?? activePlayMethod }
    /// Set only by a local session; every other session maps subtitles by its play method, as before.
    var localSubtitleMethod: PlayMethod?
    /// The rung this player session streams at (Sodalite#87). Resolved once, on the first
    /// startPlayback, and then kept across retries and auto-advance, so a network change mid-film
    /// does not move it and an in-player pick holds for the rest of the binge.
    var streamingQuality: StreamingQuality?
    var effectiveStreamingQuality: StreamingQuality { streamingQuality ?? .original }
    /// The Jellyfin audio stream the next PlaybackInfo names, set by a rung switch and consumed by
    /// the load it causes (Sodalite#87).
    @ObservationIgnored var pendingAudioStreamIndex: Int?
    /// The source a rung switch reopens, so the stream indexes above apply to it (Sodalite#87).
    @ObservationIgnored var pendingMediaSourceID: String?
    var subtitleStreams: [MediaTrack] = []
    /// Every stream of the played source, external ones included: what an embedded subtitle's
    /// Jellyfin index is converted against (`embeddedEngineTrackID`).
    @ObservationIgnored var sourceMediaStreams: [MediaTrack] = []
    /// Lowercased Jellyfin codec of the active subtitle ("ass"/"ssa"/"subrip"/...), nil when off.
    /// The overlay reads it to gate the raw-ASS-event-line stripper.
    var activeSubtitleCodec: String?
    /// The picked subtitle has been loading for longer than `SubtitleLoadingHint.delay`. Read through
    /// `overlayCues`, which then shows one line saying so.
    var subtitleLoadingHintVisible = false
    @ObservationIgnored var subtitleLoadingHintTask: Task<Void, Never>?
    @ObservationIgnored var subtitleLoadingHintDelay = SubtitleLoadingHint.delay
    /// Disc parity: forced captions render even while the user's subtitles are OFF. The engine
    /// silently decodes a forced source (`activeSubtitleIndex` stays nil, picker shows "Off"); the
    /// cue mirror filters to `isForced` when the source is a full bitmap track (AE#146). Resolved
    /// by `applyForcedSubtitleFallback`, decisions in `ForcedSubtitleFallback`.
    var forcedSubtitleFallback: ForcedSubtitleFallback.Mode = .none
    /// Styled ASS rendering bridge, active only while the selected embedded track is ASS/SSA
    /// (AetherEngine#30). Lazy to capture `player`; @ObservationIgnored, observable surface is `assRenderer`.
    @ObservationIgnored private lazy var assCoordinator: ASSRenderCoordinator = {
        let coordinator = ASSRenderCoordinator(player: player)
        coordinator.delaySeconds = { [weak self] in self?.effectiveSubtitleDelay ?? 0 }
        return coordinator
    }()
    /// Observable mirror of `assCoordinator.renderer` (coordinator isn't @Observable), updated at
    /// every activate/deactivate so the overlay swaps between styled ASS and cue path reactively.
    private(set) var assRenderer: AssSubtitlesRenderer?
    /// One-shot observation of `engine.sidecarASSHeader` for styled ASS on EXTERNAL .ass/.ssa sidecars
    /// (AetherEngine#48): sidecar headers publish asynchronously (unlike embedded TrackInfo), so
    /// activation waits for the first non-nil value. Cancelled on track change / deactivate.
    @ObservationIgnored private var sidecarASSHeaderCancellable: AnyCancellable?
    /// Live only: the automatic subtitle pick runs once per session, when the engine's track list
    /// first arrives. A latch rather than a time guard, so a republished list cannot override a pick
    /// the user has made since.
    @ObservationIgnored private var didAutoSelectLiveSubtitle = false
    /// Index signature of the last engine track list taken over on live. nil until the first publish
    /// of a session, so an empty first list still counts as a change and gets logged: a channel that
    /// carries no subtitle stream must not look like a sink that never fired.
    @ObservationIgnored private var lastLiveSubtitleIndices: [Int]?

    /// Arm the live subtitle sink for a session that is about to load. Every live load goes through
    /// here, the first one and every re-tune (#64), because a stale latch would make the sink treat
    /// the new session's track list as one it has already handled and skip the automatic pick.
    func resetLiveSubtitleAutoSelect() {
        didAutoSelectLiveSubtitle = false
        lastLiveSubtitleIndices = nil
        subtitleStreams = []
        sourceMediaStreams = []
    }

    /// Sodalite#63: playhead before the current burst of backward jumps, recorded on press and consumed
    /// by the commit. Nil means the next commit is not a skip back (a pan, a hold-seek, a forward jump).
    /// Internal, not private: the scrub commits live in extensions in other files.
    /// Sodalite#104: what the transport says about the seek in flight. Left and right already do two
    /// different things, a discrete step and an accelerating scan, and the bar drew them identically.
    var seekReadout: SeekReadout?

    @ObservationIgnored var pendingSkipBackOrigin: Double?
    /// The open skip-back window: the track it switched on and the position that ends it.
    @ObservationIgnored var skipBackSubtitleWindow: SkipBackSubtitleWindow.State?
    /// Sodalite#65: where the current burst of backward jumps started. Unlike `pendingSkipBackOrigin`
    /// it survives the commits inside the burst, so every press measures its distance against the
    /// place the user actually left; a pause longer than `SkipBackSubtitleWindow.burstGap`, a forward
    /// jump or any other commit starts over.
    @ObservationIgnored var skipBackBurstOrigin: Double?

    /// Sodalite#65: the open muted-playback window, opened by the system's own caption request and
    /// closed when the output is audible again.
    @ObservationIgnored var systemCaptionWindow: SystemCaptionWindow.State?
    /// When the last backward jump was committed, so a caption request the system made because of
    /// that jump is not mistaken for the muted-playback trigger.
    @ObservationIgnored var lastBackwardJumpAt: Date?
    /// A system caption request this long after a backward jump belongs to the jump. Generous
    /// against the seek and the system's own reaction time; the mute trigger is a separate user
    /// action and is never this close to one.
    static let systemCaptionSkipBackGrace: TimeInterval = 3

    /// AE#88: Jellyfin stream index -> engine external track id, rebuilt per load; late downloads
    /// register lazily on first select.
    @ObservationIgnored var externalEngineTrackIDs: [Int: Int] = [:]
    /// Coordinator reload pre-announcements; the overlay's frame view subscribes so reload-induced
    /// transient nil frames never blank a visible subtitle. Stable for the VM lifetime.
    var assReloadSignal: PassthroughSubject<ASSRenderCoordinator.ReloadPhase, Never> { assCoordinator.reloadSignal }

    // MARK: - Live TV

    /// True for a live channel (not VOD); gates DVR transport, disables resume / chapters / next-episode.
    private(set) var isLiveSession = false
    /// Tuner handle for the current live stream; captured on load, released on teardown. Nil for VOD.
    var activeLiveTuner: LiveTunerHandle?
    /// Sodalite#147: set when a backgrounding closed this session server-side. A session whose tuner
    /// is gone has nothing left to resume onto, so the foreground return has to be a tune whatever
    /// the engine's own bookkeeping says. Cleared by the host when it arms the next release.
    var liveTunerReleasedWhileSuspended = false
    /// Live-edge mirror fields, populated by PlayerViewModel+Live from the engine's live surfaces.
    var liveSeekableRange: ClosedRange<Double>?
    var isAtLiveEdge: Bool = true
    var behindLiveSeconds: Double = 0
    /// Channel for live sessions. Nil for VOD. `resetLiveSessionState` is its only writer.
    var liveChannel: Channel?
    /// Sodalite#173: the channels Up/Down steps through, fetched in the background per live session.
    var zapLineup: LiveChannelLineup?
    /// Net presses since the last tune; 0 when idle.
    var zapPendingOffset = 0
    var zapBanner: LiveZapBanner?
    @ObservationIgnored var zapSettleTask: Task<Void, Never>?
    @ObservationIgnored var zapLineupTask: Task<LiveChannelLineup?, Never>?
    /// Sodalite#175: channels a zap steps over, the ones other multiview tiles show. Nil outside a tile's full screen.
    @ObservationIgnored var zapSkipsChannelIDs: (() -> Set<String>)?
    @ObservationIgnored var zapBannerHideTask: Task<Void, Never>?
    /// The commit in flight; the next one waits for it so two never close the same tuner.
    @ObservationIgnored var zapCommitTask: Task<Void, Never>?
    @ObservationIgnored var zapCommitGeneration = 0
    /// The retune in flight (recovery, audio switch, foreground return). Zap commits and retunes wait
    /// for each other, so the two never close or open a tuner side by side.
    @ObservationIgnored var liveRetuneTask: Task<Void, Never>?
    /// Try Again's deferred reopen on a live session, waiting for the old tuner's close.
    @ObservationIgnored var liveRetryTask: Task<Void, Never>?
    /// Test seam: nil in production, which means `startPlayback()`.
    @ObservationIgnored var zapStartPlayback: (@MainActor () async -> Void)?
    /// How long a tuner open waits for our own unanswered closes. Test seam.
    @ObservationIgnored var liveTunerCloseSettle: TimeInterval = 6
    /// What is on air right now, as far as this session knows. Seeded with the programme that was on
    /// at tune time and kept current by `startFollowingLiveProgram` (#96), because `item` is built
    /// from it and the title above the picture reads `item`.
    var liveProgram: Program?
    /// Sodalite#104: the guide around the playhead, sorted by start, so the rail can frame the block
    /// the viewer is inside and name what follows it. A live session can sit an hour behind the edge,
    /// which is a different programme from the one on air.
    var liveProgramWindow: [Program] = []
    /// Wakes at the programme's end and asks what took its place. Nil for VOD.
    var liveProgramFollow: Task<Void, Never>?
    /// Live-TV service for tuner lifecycle (PlayerViewModel+Live). Nil for VOD.
    let liveTvService: LiveTVBackend?
    /// Opens and closes the live streams. It is the Live TV service unless a test hands in its own. Nil for VOD.
    let livePlayback: LivePlaybackServing?
    /// Latched by `observeLiveEdge()` so a retune (re-runs `loadLiveStream`) can't stack duplicate sinks.
    var hasLiveEdgeObservers = false
    /// Retune guard for `handleLiveSourceReset`: in-flight retune swallows further resets; per-session
    /// cap + min spacing stops a server replaying on EVERY reconnect from looping retunes forever.
    var liveRetuneInFlight = false
    var lastLiveRetuneAt: Date?
    var liveRetuneCount = 0
    /// AetherEngine#747: retries that keep the engine's cache and replay history after a verified
    /// replay ran out of in-engine reopens, spent before the full retune above.
    var liveReplayRetryCount = 0
    var liveReplayRetryTask: Task<Void, Never>?
    /// When live first reached .playing; gates startup-window spinner masking (cold transcodes stall
    /// once right after start while the server catches up to real time).
    var liveFirstPlayingAt: Date?
    /// True while this live session plays the tuner upstream directly (HLS ingest), Jellyfin out of the path.
    var usedDirectLivePath = false
    /// Latch: the once-per-session direct-to-Jellyfin fallback has been consumed.
    var didAttemptLiveFallback = false
    /// True while this live session reads the tuner's own buffered stream (`/LiveTv/LiveStreamFiles/...`)
    /// rather than the static route, keeping Jellyfin's redundant copy-remux out of the path (#70).
    var usedLiveTunerFilePath = false
    /// Latch: the once-per-session retreat from the tuner-file route to the static route is consumed.
    var didAbandonLiveTunerFile = false
    /// The server hands out one form per open (Silo), so leaving the channel's own stream means
    /// opening the channel again in the other one.
    var liveFormIsPerOpen = false
    /// Remembered upstream URLs, so a repeat tune of a direct channel skips Jellyfin entirely. Nil for VOD.
    let directStreamMemory: LiveDirectStreamMemory?
    /// The guide filter the zap lineup is built from; `.default` for a launch outside the guide (#173).
    let zapFilter: GuideFilter
    /// Which of the four live routes carried this tune, nil for VOD and until one is chosen. It mirrors the
    /// `[LiveDirect] route=` line, which lives in a ring buffer only a diagnostic build's in-player HUD can
    /// render; a reporter cannot reach it. In the stats panel the same fact is a screenshot (Sodalite#70,
    /// where the route was the missing witness for a whole round of testing).
    var liveRoute: LiveRoute?
    /// The audio stream the viewer picked on this live channel (#64), named at load on every
    /// subsequent tune of the session. It outlives the switch on purpose: a recovery retune re-runs
    /// the same load, and dropping it there would silently put the channel back on its default track. A channel zap clears
    /// it, since stream indices are per channel.
    var pendingLiveAudioStreamIndex: Int?

    init(
        item: MediaItem,
        startFromBeginning: Bool,
        playbackService: MediaPlaybackBackend,
        mediaBackend: (any MediaBackend)? = nil,
        userID: String,
        preferences: PlaybackPreferences,
        itemService: ItemsBackend? = nil,
        trackMemory: TrackSelectionMemory? = nil,
        spoilerPolicy: SpoilerPolicy = .disabled,
        canTranscodeVideo: Bool = true,
        canTranscodeAudio: Bool = true,
        cachedPlaybackInfo: PrefetchedPlaybackInfo? = nil,
        preferredMediaSourceID: String? = nil,
        launchTrackPick: LaunchTrackPick? = nil,
        playQueue: [MediaItem] = [],
        isLiveSession: Bool = false,
        liveChannel: Channel? = nil,
        liveProgram: Program? = nil,
        liveTvService: LiveTVBackend? = nil,
        livePlayback: LivePlaybackServing? = nil,
        directStreamMemory: LiveDirectStreamMemory? = nil,
        zapFilter: GuideFilter = .default,
        serverName: String = "",
        serverReachability: @escaping () -> ServerReachability = { .unknown },
        playsOverPlexRelay: (() -> Bool)? = nil,
        preloadsStreams: @escaping () -> Bool = { true },
        localDownload: DownloadedItem? = nil,
        downloadStore: DownloadStore? = nil,
        engine: AetherEngine? = nil,
        sharedOutputRole: SharedOutputRole = .primary,
        container: DependencyContainer = .shared
    ) {
        self.item = item
        self.player = engine ?? DependencyContainer.playerEngine
        self.sharedOutputRole = sharedOutputRole
        self.startFromBeginning = startFromBeginning
        self.playbackService = playbackService
        let resolvedBackend = mediaBackend ?? container.backend(serving: playbackService)
        self.mediaBackend = resolvedBackend
        self.plexRelayReader = playsOverPlexRelay ?? { [weak container] in
            guard let container, container.isOnPlexRelay, let resolvedBackend else { return false }
            return resolvedBackend.connection === container.liveConnection
        }
        self.preloadsStreams = preloadsStreams
        self.userID = userID
        self.preferences = preferences
        self.itemService = itemService
        self.trackMemory = trackMemory
        self.spoilerPolicy = spoilerPolicy
        self.canTranscodeVideo = canTranscodeVideo
        self.canTranscodeAudio = canTranscodeAudio
        self.scrubPreview = ScrubPreviewProvider()
        self.cachedPlaybackInfo = cachedPlaybackInfo
        self.preferredMediaSourceID = preferredMediaSourceID
        self.launchItemID = item.id
        self.launchTrackPick = launchTrackPick
        self.playQueue = playQueue
        self.queueIndex = 0
        self.isLiveSession = isLiveSession
        self.liveChannel = liveChannel
        self.liveProgram = liveProgram
        self.liveTvService = liveTvService
        self.livePlayback = livePlayback ?? liveTvService
        self.directStreamMemory = directStreamMemory
        self.zapFilter = zapFilter
        self.serverName = serverName
        self.serverReachability = serverReachability
        self.localDownload = localDownload
        self.downloadStore = downloadStore
        // A seek before a Silo remux's start, from the app or from AVKit, Control Center and the lock
        // screen: that part is not in the stream, so a new server session opens at the target. Armed
        // here, not with the per-load subscriptions, because the engine can report one while a load or
        // a reopen is still in flight, and AVPlayer then waits in the gap until someone acts.
        gapSeekSubscription = player.timelineGapSeek
            .receive(on: DispatchQueue.main)
            .sink { [weak self] target in self?.handleTimelineGapSeek(target) }
    }

    nonisolated static func clearsSharedFontCacheOnStop(isMultiviewTile: Bool) -> Bool { !isMultiviewTile }

    func classifyTileRefusalIfNeeded() {
        guard isMultiviewTile else { return }
        tileRefusal = LiveTuneRefusal.classify(tunerOpenError: lastTunerOpenError, ingestError: lastIngestError)
    }

    // MARK: - Lifecycle

    /// Initial-launch entry point (host VC, modal appear), via a tracked task so a back-press during
    /// the spinner cancels the in-flight startPlayback (engine throws CancellationError out of
    /// player.load()) before it touches the shared engine.
    func beginPlayback() {
        loadTask?.cancel()
        loadTask = Task { [weak self] in await self?.startPlayback() }
    }

    /// Chapters sorted by start position, each entry paired with its index in the server's original
    /// array (chapter image URLs address that array, not the sorted one). The API documents
    /// start-position order but some legacy taggers emit out of sequence.
    static func orderedChapters(from chapters: [Chapter]?) -> (chapters: [Chapter], imageIndices: [Int]) {
        let ordered = (chapters ?? [])
            .enumerated()
            .filter { !$0.element.isMarker }
            .sorted { $0.element.start < $1.element.start }
        return (ordered.map(\.element), ordered.map { $0.element.index ?? $0.offset })
    }

    /// Single owner for the chapter arrays: the load reads them off the launch item, a late detail
    /// fetch re-reads them off the enriched one, and both land here.
    private func applyChapterOrdering() {
        let ordered = Self.orderedChapters(from: item.chapters)
        chapters = ordered.chapters
        chapterImageIndices = ordered.imageIndices
    }

    /// Whether the item still owes us the fields only the detail field level requests.
    ///
    /// Chapters and the trickplay manifest ride on the item, and every route that starts an episode
    /// (the series Play button, an episode row, an auto-advance, the in-player season picker) hands
    /// over a list item fetched with `episodeListFields` or the row field level, neither of which names
    /// them. Movies looked immune only because their detail screen plays the item it fetched itself.
    ///
    /// `nil` is "never requested" and `[]` is the server answering "this file has none", so keeping
    /// them apart spares a chapterless file a round-trip on every launch (Sodalite#94).
    static func needsDetailEnrichment(item: MediaItem, isLive: Bool) -> Bool {
        // A live item is synthesised from the channel plus its EPG program; there is no library item
        // behind it, and the live load path shows no chapter UI at all.
        guard !isLive else { return false }
        return item.chapters == nil
    }

    /// Fetch the fields the caller did not ask for, rather than requiring every call site to hand over
    /// a fat item. Deliberately not awaited by the load: the chapter button, the scrub-bar ticks and
    /// the preview are all reactive, and blocking here would make the prefetched-PlaybackInfo route
    /// (Sodalite#71) trade its saved round-trip back for this one before the first frame.
    private func startDetailEnrichment() {
        detailEnrichmentTask?.cancel()
        detailEnrichmentTask = nil
        guard Self.needsDetailEnrichment(item: item, isLive: isLiveSession), !isLocalSession,
              let itemService else { return }
        let itemID = item.id
        detailEnrichmentTask = Task { [weak self] in
            guard let self,
                  let detail = try? await itemService.getItemDetail(userID: self.userID, itemID: itemID)
            else { return }
            // An auto-advance can swap the item while this is in flight; the enriched twin of the
            // episode we just left has nothing to say about the one now playing.
            guard !Task.isCancelled, !self.isTearingDown, self.item.id == itemID else { return }
            self.applyEnrichedDetail(detail)
        }
    }

    private func applyEnrichedDetail(_ detail: MediaItem) {
        let hadTrickplay = item.trickplay != nil
        item.applyDetailFields(from: detail)
        applyChapterOrdering()
        // The preview was wired to the local extractor because the launch item carried no manifest;
        // rewire it now the tiles are known instead of leaving the session on the expensive path.
        if !hadTrickplay, item.trickplay != nil, let source = activeVersion {
            configureScrubPreview(source: source)
        }
    }

    /// Server trickplay tiles when the item carries a manifest, the local extractor / cache stills
    /// otherwise. One owner, because a late detail fetch has to be able to re-run the same decision.
    private func configureScrubPreview(source: MediaVersion) {
        let trickplayTileSet = TrickplayTileSet(
            trickplay: item.trickplay, mediaSourceID: source.id, targetWidth: 320)
        if !isLocalSession, Self.shouldUseServerTrickplay(
            preferServer: preferences.preferServerTrickplay, tileSet: trickplayTileSet,
            isDiscFolder: source.isDiscFolder),
           let tileSet = trickplayTileSet {
            let itemID = item.id
            let service = playbackService
            let tiles = TrickplayTileStore(tileSet: tileSet) { index in
                service.trickplayTileURL(itemID: itemID, width: tileSet.width, tileIndex: index)
            }
            scrubPreview.configure(serverTiles: tiles, enabled: preferences.showScrubPreview)
            if preferences.showScrubPreview {
                tiles.prefetch { [weak self] in
                    guard let self else { return 0 }
                    return Double(self.progress) * self.scrubReferenceDuration
                }
            }
        } else {
            // Cache-first: resident loopback segments (native) or the packet spool (software)
            // decode with no second connection; the extractor is the fallback for non-resident
            // positions and for sources with no spool (local files). Disc titles keep the extractor: scrubThumbnail wants playlist/output
            // seconds while our value is the display axis, and a disc shift would return a wrong
            // (not nil) frame; the extractor is correct by construction there.
            let engine = player
            let cacheThumbnail: (Double, Int) async -> CGImage? = { [weak engine] seconds, maxWidth in
                guard let engine, engine.supportsCacheBackedStills, engine.discTitles.isEmpty else {
                    return nil
                }
                return await engine.scrubThumbnail(atSeconds: seconds, maxWidth: maxWidth)
            }
            // Once the knob rests: the frame at the position instead of the keyframe before it, from the
            // same resident bytes and on the same axis. A position the cache does not hold stays coarse.
            // Paused only: that decode runs up to a whole GOP, and beside a playing 4K title on an A10X a
            // second decoder is what failed the player's own frames (VT -12909, 3e063185).
            let refinedThumbnail: (Double, Int, @escaping @Sendable () -> Bool) async -> CGImage? = {
                [weak self, weak engine] seconds, maxWidth, isCancelled in
                guard let self, !self.isPlaying,
                      let engine, engine.supportsCacheBackedStills, engine.discTitles.isEmpty else {
                    return nil
                }
                return await engine.scrubPreviewFrame(atSeconds: seconds, refined: true, maxWidth: maxWidth,
                                                      isCancelled: isCancelled)?.image
            }
            // Dolby Vision Profile 5 / 10.0: no still of it can be coloured here, so the engine shows
            // the keyframe through the system compositor in a view instead. Same axis as above.
            let viewPreview: (Double, AetherScrubPreviewView) async -> Bool = { [weak engine] seconds, view in
                guard let engine, engine.scrubPreviewDrawsInView, engine.discTitles.isEmpty else { return false }
                return await engine.showScrubPreview(atSeconds: seconds, in: view) != nil
            }
            scrubPreview.configure(
                extractor: frameExtractor,
                cacheThumbnail: cacheThumbnail,
                refinedThumbnail: refinedThumbnail,
                viewPreview: viewPreview,
                releaseDecoders: { [weak engine] in await engine?.releaseScrubPreviewDecoders() },
                enabled: preferences.showScrubPreview
            )
        }
    }

    func startPlayback() async {
        // A launch cancelled before it ran (stop, remove or zap in the same turn) must not undo that stop.
        guard !Task.isCancelled else { return }
        sessionGeneration += 1
        let loadGeneration = sessionGeneration
        isTearingDown = false
        didStopPlayback = false
        // Music holds the same engine; it is told before the load, not left to infer it from a backend
        // that a failing load never reaches (audit LTM-202). Tiles run on engines of their own.
        if player === DependencyContainer.playerEngine {
            DependencyContainer.shared.musicPlaybackCoordinator.yieldToVideo()
        }
        applySubtitleOffsetReach()
        // Everything a previous attempt on this view model armed (a retry, an item recovery): its sinks
        // would double every handler, and a carried-over start flag would swallow this session's start.
        cancellables.removeAll()
        hasLiveEdgeObservers = false
        stopProgressReporting()
        hasReportedStart = false
        // An episode that auto-advances while the app sits in the background keeps the hold, or its
        // stop could overwrite what another client did meanwhile (R-SESSION-CLOSE-5).
        stopReportVetoed = false
        #if os(iOS) || os(tvOS)
        if UIApplication.shared.applicationState != .background { progressReportsHeldForSuspension = false }
        #else
        progressReportsHeldForSuspension = false
        #endif
        if streamingQuality == nil, !isLiveSession {
            streamingQuality = canTranscodeVideo ? preferences.defaultStreamingQuality() : .original
        }
        hostLoadActive = true
        clearError()
        lastIngestError = nil
        lastTunerOpenError = nil
        tileRefusal = nil
        // Cleared before the load, not after it: an auto-advance swaps `item` first, and a source left
        // standing from the previous episode would describe the new one until PlaybackInfo answers.
        activePlaybackSource = nil
        liveRoute = nil
        applyChapterOrdering()
        startDetailEnrichment()
        applySessionPictureChoice()
        applyPictureMode()
        #if DEBUG
        print("[PlayerVM] startPlayback: item=\(item.name), seriesId=\(item.seriesId ?? "nil"), type=\(item.kind), chapters=\(chapters.count)")
        #endif

        // Now Playing is driven by AVKit's internal session (auto-activates with showsPlaybackControls
        // + an assigned AVPlayer, reads AVPlayerItem.externalMetadata).

        do {
            // Live channels take a dedicated load path (open tuner, infinite live media source, isLive
            // + DVR window). VOD wiring below (resume, chapters, intro markers, episode picker) doesn't
            // apply; the shared post-load steps are duplicated here on purpose to keep the VOD path untouched.
            if isLiveSession {
                stageInitialNowPlayingMetadata()
                usedDirectLivePath = false
                didAttemptLiveFallback = false
                usedLiveTunerFilePath = false
                didAbandonLiveTunerFile = false
                liveFormIsPerOpen = false
                try await loadLiveStream()
                if Task.isCancelled || isTearingDown {
                    // A superseded load (channel zap) leaves the engine to its successor's in-place load;
                    // stopping here would drop the AVPlayer and Now Playing between channels (#15).
                    if isTearingDown { player.stop() }
                    // loadLiveStream() may have opened a tuner before cancel landed; release so server doesn't leak.
                    releaseLiveTunerIfNeeded()
                    hostLoadActive = false
                    return
                }
                // The engine picked the preferred-language audio on the first frame (#72), so there is
                // no live selectAudioTrack reload here (it used to misfire on single-track channels:
                // Das Erste, frozen frame).
                // The subtitle pick is NOT made here: live has no stream list yet at this point, so
                // the call that used to sit here resolved over an empty array and did nothing. The
                // $subtitleTracks sink in startObserving owns it, and re-arms per channel.
                resetLiveSubtitleAutoSelect()
                resetTemporarySubtitleWindows()
                startFollowingLiveProgram()
                hostLoadActive = false
                isPlaying = true
                startObserving()
                Task { [weak self] in await self?.refreshExternalMetadataWithArtwork() }
                await reportStart()
                startProgressReporting()
                #if os(tvOS)
                // A multiview tile is handed the grid's lineup, and loads its own on its first zap.
                if !isMultiviewTile { loadZapLineupIfNeeded() }
                #endif
                return
            }

            // Sodalite#244: the server's pre-rolls play first, on this engine; the movie load below
            // then reloads it in place.
            guard await playPrerollsIfDue() else {
                hostLoadActive = false
                return
            }

            let source: MediaVersion
            let url: URL
            // Sodalite#81: a downloaded file needs no PlaybackInfo. Its subtitles map by the route the
            // FILE came from: a transcode's text tracks exist only as sidecars, as when it streamed.
            var localStart: Duration?
            if let local = localDownload {
                guard let plan = LocalPlaybackPlan.make(local, startFromBeginning: startFromBeginning) else {
                    throw LocalPlaybackError.fileMissing
                }
                source = plan.source
                url = plan.url
                localStart = plan.startPosition
                localSubtitleMethod = plan.subtitleMethod
                playSessionID = nil
                mediaSourceID = source.id
                activePlaybackSource = nil
                activeVersion = source
                subtitleStreams = Self.dedupedSubtitleStreams(from: source.tracks)
                sourceMediaStreams = source.tracks ?? []
                activePlayMethod = .directPlay
                LogTap.shared.note("[Downloads] playing \(item.id) from the device (\(local.manifest.route.rawValue))")
            } else {
                let resolved = try await resolveServerSource()
                source = resolved.source.version
                url = resolved.url
                localSubtitleMethod = nil
            }

            // Scrub preview + chapter thumbnails decode stills from the original file (isStatic:true)
            // regardless of playback method, so transcode sessions still get a preview.
            let stillsURL: URL?
            if isLocalSession {
                // The engine's still extractor reads a file:// source like any other (Sodalite#81).
                stillsURL = url
            } else if source.isDiscFolder {
                // Sodalite#185: the server answers Static=true on a disc folder with an ffmpeg session.
                stillsURL = nil
            } else {
                stillsURL = playbackService.streamURL(
                    itemID: item.id, versionID: source.id,
                    container: source.container, isStatic: true)
            }
            // Session-coupled: elective thumbnail decodes yield while the engine's playback
            // pipeline is starved (startup, restarts), instead of competing for the link.
            frameExtractor = stillsURL.map { player.makeFrameExtractor(url: $0) }
            preparePictureArea(scanURL: stillsURL)
            configureScrubPreview(source: source)

            let startPos: Double?
            // A retry after a source outage resumes where the outage hit: the item's server-side progress
            // is up to a reporting interval stale, and the report that would have fixed that is exactly the
            // one the dead server never received.
            if let override = resumeOverrideSeconds, override > 0 {
                startPos = override
                resumePosition = .playhead(seconds: override)
                resumeOverrideSeconds = nil
            } else if isLocalSession {
                startPos = localStart?.inSeconds
                resumePosition = localStart ?? .zero
            } else if !startFromBeginning,
               let position = item.userState?.position, position > .zero {
                startPos = position.inSeconds
                resumePosition = position
            } else {
                startPos = nil
                resumePosition = .zero
            }

            // Stage title/description as externalMetadata BEFORE engine.load (applied pre-replaceCurrentItem);
            // cover follows async post-load via refreshExternalMetadataWithArtwork(); AVKit re-reads it.
            stageInitialNowPlayingMetadata()

            // Bail before touching the shared engine if torn down while awaiting playback info, else
            // this in-flight task calls player.load() AFTER stopPlayback's player.stop() and restarts
            // playback with no UI to dismiss it (audio runs until app restart).
            if Task.isCancelled || isTearingDown {
                hostLoadActive = false
                return
            }

            // Single load path: engine picks native AVPlayer or its sample-buffer fallback (VP9/AV1,
            // DV P7). Format detection, HDMI HDR handshake, layer ownership, refresh-rate matching all
            // inside engine.load now.
            LogTap.shared.note("[PlayerVM] engine.load url=\(url.absoluteString)")
            // The ENGINE is the sole criteria writer here: suppressDisplayCriteria false below,
            // appliesPreferredDisplayCriteriaAutomatically false on PlayerHostController. It writes the
            // criteria pre-flight, before the AVPlayerItem exists, which is the ordering DV P5 cold start
            // and the tvOS 26.5+ variant validator both need. The two flags must move together; see
            // PlayerHostController init for the full rationale.
            // matchContentEnabled (tvOS Match Content master toggle) feeds the engine's master-vs-media
            // playlist routing: panel-in-HDR makes master routing safe regardless of the match flag
            // (SUPPLEMENTAL-CODECS=dvh1 upgrade per AetherEngine#4), else HDR sources fall back to media
            // to avoid AVPlayer asset-open -11848 on an SDR panel. panelIsInHDRMode is the pre-load
            // snapshot the engine consults only on the suppressed path; ours reads live EDR headroom after
            // its own handshake instead, so we pass it for completeness, not because it is consumed.
            // Cap the engine's open-time probe on sized server-file direct-play/-stream remuxes so a sparse PGS
            // / cover-art tail doesn't drag find_stream_info to the 50 MB default before first frame (#68).
            // Live/infinite/external-URL sources (remote .strm IPTV) are exempt: the cap truncates their
            // continuous probe and crashes the load (#31). Safe: the subtitle picker selects via the engine's
            // full-budget side-demuxer.
            // A local file is read at disk speed; the remote cap would only hide tracks from the probe.
            let probeBudget: (probesize: Int64?, maxAnalyzeDuration: Int64?) = isLocalSession
                ? (nil, nil) : Self.remoteDirectPlayProbeBudget(method: activePlayMethod, source: source)
            // Hand the language preference to the engine so it picks the audio track on the first frame
            // from its single probe (#72), instead of us reloading via selectAudioTrack after load.
            // A remembered pick (Sodalite#46) outranks the global preference here. Where Jellyfin's
            // indices are the file's own, the remembered track itself goes in too, so a second track
            // of the same language opens on the first frame instead of reloading in resolveInitialTracks.
            // A pick from the detail page (Sodalite#250) outranks both on its first load.
            let rememberedEntry = initialTrackEntry()
            let rememberedAudioLanguage = rememberedEntry?.audio?.language
            let preferredAudio = rememberedAudioLanguage ?? effectivePreferredAudioLanguage()
            // subtitlePlayMethod, not activePlayMethod: a transcoded download loads as direct play
            // but its streams are renumbered, and only the subtitle route knows the file's origin.
            let isDirectPlay = subtitlePlayMethod == .directPlay
            let rememberedAudioIndex = pendingLaunchTrackPick?.preloadAudioIndex(
                    playedSourceID: launchPickSourceID, isDirectPlay: isDirectPlay, mediaStreams: sourceMediaStreams)
                ?? (isDirectPlay ? carriedAudioEngineID() : nil)
                ?? (isDirectPlay
                    ? TrackSelectionMatcher.preloadAudioStreamIndex(entry: rememberedEntry, mediaStreams: sourceMediaStreams)
                    : nil)
            // AE#88: declare external Jellyfin subs at load so they list in engine.subtitleTracks
            // and join the native WebVTT renditions (PiP / external display); the map routes UI selections to engine ids.
            let local = localDownload
            let externalSubs = Self.externalSubtitleDescriptors(
                streams: subtitleStreams, playMethod: subtitlePlayMethod) { stream in
                if let local { return local.subtitleURL(forStream: stream.index) }
                return playbackService.subtitleURL(
                    itemID: item.id, versionID: mediaSourceID,
                    track: stream, format: stream.codec ?? "srt")
            }
            externalEngineTrackIDs = externalSubs.mapping
            let upscaleScaler = await upscaleScalerForLoad()
            if Task.isCancelled || isTearingDown {
                hostLoadActive = false
                return
            }
            let loadOrigin = Self.loadTimelineOrigin(streamTimeline)
            try await player.load(
                url: url,
                startPosition: startPos,
                options: LoadOptions(
                    suppressDisplayCriteria: false,
                    forceDolbyVisionOnNonDVDisplay: preferences.forceDolbyVisionOnNonDVDisplay,
                    preferHDR10PlusOverForcedDolbyVision: preferences.preferHDR10PlusOverForcedDolbyVision,
                    upscalesLowResolutionVideo: effectiveEnhancedUpscaling,
                    upscaleScaler: upscaleScaler,
                    upscalesFullHDVideo: effectiveEnhancedUpscaling,
                    ewaLanczos: Self.ewaLanczos,
                    upscaleYieldsToAtmos: true,
                    lineArt: lineArtSettings,
                    convertsHDR10PlusToDolbyVision: preferences.convertsHDR10PlusToDolbyVision,
                    matchContentEnabled: Self.matchContentEnabled,
                    panelIsInHDRMode: Self.panelIsInHDRMode,
                    audioBridgeMode: preferences.audioBridgeMode,
                    objectAudioRendering: preferences.objectAudioRendering,
                    // A transcode is a Jellyfin HLS master (Sodalite#87): AVPlayer plays it directly,
                    // no probe of a playlist the demuxer would only hand back. So is any route the
                    // backend says is a server-written playlist (Plex copies into HLS as well).
                    nativeRemoteHLS: activePlayMethod == .transcode || loadOrigin != nil
                        || openedRoute?.servesHLSPlaylist == true,
                    // A Silo remux started mid-file: the engine presents it on the item's timeline, so
                    // AVPlayer, Now Playing and the engine-drawn sidecar cues read item time.
                    timelineOrigin: loadOrigin,
                    // Raw ASS event lines for the styled path; only affects ASS/SSA cue content.
                    preserveASSMarkup: true,
                    // Sodalite#32 / #34: serve a WebVTT rendition with eager readers so a real legible track
                    // exists for the moments the video leaves the app's view hierarchy (PiP, AirPlay, wired
                    // external display), where the on-frame overlay can't draw. The engine marks the rendition
                    // matching nativeSubtitlePreferredLanguages DEFAULT=YES (required for a host-selected legible
                    // track to render) and exposes it as nativeSubtitleDefaultOrdinal.
                    prepareNativeSubtitles: true,
                    eagerNativeSubtitleReaders: true,
                    nativeSubtitlePreferredLanguages: preferences.subtitleLanguageOrder,
                    probesize: probeBudget.probesize,
                    maxAnalyzeDuration: probeBudget.maxAnalyzeDuration,
                    preferredAudioLanguages: preferredAudio.map { [$0] } ?? [],
                    externalSubtitles: externalSubs.descriptors,
                    forwardBufferSegments: preferences.networkBufferDepth.forwardBufferSegments,
                    vodSegmentDuration: preferences.networkBufferDepth.vodSegmentDuration,
                    vodStartsPromptly: true,
                    // AE#1095: closing the player keeps what this session fetched, so leaving to the
                    // detail page and pressing Resume plays it from disk. The engine ignores it on a
                    // transcode (nativeRemoteHLS) and drops it on any other load.
                    retainsSessionCacheAfterStop: true,
                    audioDelaySeconds: preferences.audioDelaySeconds,
                    audioShaping: effectiveAudioShaping(),
                    deinterlaceDecomb: preferences.deinterlaceDecomb
                )
                .withBitstreamPassthrough(preferences.bitstreamPassthrough ? preferences.bitstreamFormats : nil)
                .sharingSourceBytes(memoryBytes: Self.sourceByteStoreMemoryBytes),
                audioSourceStreamIndex: rememberedAudioIndex.map { Int32($0) }
            )

            // Teardown can land between load() returning and observation wiring (back-press just as the
            // asset opened); stop the engine we just started so nothing plays behind a dismissed player.
            if Task.isCancelled || isTearingDown {
                player.stop()
                hostLoadActive = false
                return
            }

            totalTime = formatSeconds(effectiveDuration)
            // The engine resolved the preferred-language audio on the first frame (#72), so there is no
            // selectAudioTrack reload here; read what it picked to drive the matching subtitle.
            // Fullscreen uses the custom on-frame overlay for subtitles (the user's pick). The native WebVTT
            // rendition is served but stays UNSELECTED here; it is selected only when the video leaves the app
            // (PiP / external display, #32 / #34), so the two never double up. Fullscreen behaviour is identical to main.
            resetNativeSubtitleRenderingState()
            resetTemporarySubtitleWindows()
            refreshEngineSubtitleInventory()
            if let carry = pendingSessionCarry {
                pendingSessionCarry = nil
                applySessionCarry(carry)
                // A first load that failed before its tracks resolved (an outage retry) carries no
                // track of its own yet, so the page's pick still owns the start (Sodalite#250).
                if pendingLaunchTrackPick != nil {
                    resolveInitialTracks(audioLanguage: heardAudioLanguage)
                }
            } else {
                resolveInitialTracks(audioLanguage: heardAudioLanguage)
            }
            applyForcedSubtitleFallback()
            if reopenForAutomaticBurnIfPending() { return }

            hostLoadActive = false
            isPlaying = true
            if pausesAfterReopen {
                pausesAfterReopen = false
                player.pause()
                isPlaying = false
            }

            startObserving()
            // Cover fetch is async post-load; engine writes externalMetadata to the live item and the session republishes.
            Task { [weak self] in await self?.refreshExternalMetadataWithArtwork() }
            await reportStart()
            startProgressReporting()

            // Background fetch, doesn't block start; the next tick resolves the skip pill once the markers land.
            if !isLocalSession || serverReachability() == .reachable {
                Task { [weak self] in await self?.loadEpisodeSegments() }
            }
            // Sodalite#87: learn once per server which codec it transcodes in, so the quality picker's
            // estimate is right before the first real transcode. Fetches only an HLS master, which
            // costs no ffmpeg on the server (#191).
            if !isLocalSession {
                Task { [weak self] in await self?.probeTranscodeCodecIfNeeded() }
                // Powers the transport-bar episode picker; stays empty (picker hidden) for movies / single-episode.
                Task { [weak self] in await self?.loadSeasonEpisodes() }
            }

        } catch is CancellationError {
            // Engine signals a SUPERSEDED load this way (newer load/stop took the singleton mid-flight,
            // rapid channel zap / dismiss during spin-up). The successor owns the engine + UI; an error
            // here would clobber it. Still release any tuner THIS load opened.
            releaseLiveTunerIfNeeded()
        } catch RouteOpenError.refused(let message) {
            // A refusal for a load the viewer already left, or one a newer load or an item switch
            // replaced, belongs to nobody: closing now would end the session that replaced it.
            guard !Task.isCancelled, !isTearingDown, loadGeneration == sessionGeneration else { return }
            // The server will not deliver this source (Plex's decision answered an error code). No
            // retry or replaced-item lookup changes that, so the player closes with its words.
            recoversLostSession = false
            pausesAfterReopen = false
            hostLoadActive = false
            let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            leavePlayback(notice: trimmed.isEmpty
                ? String(localized: "player.error.generic.title", defaultValue: "Couldn't start playback")
                : trimmed,
                log: "[Session] the server refused to deliver the stream, leaving")
        } catch {
            // The one new attempt after the server lost the session could not open: leave, as for an end.
            if recoversLostSession, !isLiveSession {
                recoversLostSession = false
                pausesAfterReopen = false
                hostLoadActive = false
                leavePlayback(notice: Self.serverEndedDefaultNotice)
                return
            }
            // Release the tuner if a live load opened one before failing. No-op for VOD.
            releaseLiveTunerIfNeeded()
            // The engine classifies its own failures and assigns `errorInfo` before the state that carries
            // them, so a load that threw still has its classification sitting here. Read once: `load()`
            // clears it on the next attempt's `.loading`, so it can only ever describe THIS attempt.
            let engineInfo = player.errorInfo
            classifyTileRefusalIfNeeded()
            LogTap.shared.note(
                PlayerEngineErrorPresentation.logLine(for: engineInfo, engineMessage: error.localizedDescription)
            )
            if !isLiveSession, leavesForRefusedStream(status: Self.refusedStatus(engineInfo: engineInfo)) {
                hostLoadActive = false
                return
            }
            if isLiveSession, (error as? PlayerEngineError)?.isLiveAudioRefusal == true {
                // Refused before the engine was asked, so there is no classification to read and
                // "the channel's source may be offline" would be a lie: it is on the air and we
                // cannot decode it (#100).
                setError(from: error)
            } else if error is LiveTuneRefused {
                setError(from: error)
            } else if isLiveSession && !(error is APIError) {
                // Engine-level live open failure (probe fail-fast): friendly message, APIErrors keep their trio.
                setLiveChannelUnavailableError(info: engineInfo)
            } else if !isLocalSession,
                      ReplacedItemRecoveryTrigger.serverAnswered(hostError: error, engineError: engineInfo),
                      beginReplacedItemRecovery(
                        onGiveUp: { [weak self] in self?.setStartError(error, engineInfo: engineInfo) }) {
                // The server answered with a status, which a *arr upgrade earns whichever endpoint it hits.
                // The library is being asked whether this item still exists; the spinner stays up and the
                // recovery paints this error itself if nothing was replaced.
                return
            } else {
                setStartError(error, engineInfo: engineInfo)
            }
            hostLoadActive = false
        }
    }

    /// PlaybackInfo, the source pick and the stream URL for a session played from the server.
    /// A PlaybackInfo answer that lands after the session was torn down or replaced must not write its
    /// session ids or source over the state the teardown just cleared; a request already on the
    /// wire does not necessarily see the cancellation.
    private func throwIfSuperseded() throws {
        try Task.checkCancellation()
        if isTearingDown { throw CancellationError() }
    }

    private func resolveServerSource(allowingPrefetch: Bool = true) async throws -> (source: OfferedSource, url: URL) {
        var offer: PlaybackOffer
        // A refusal is read against the route this load opens, never one an earlier load left.
        openedRoute = nil
        // Only a source id the server gave out is pinned: a guessed one that matches no source makes
        // Jellyfin answer with none.
        let switchSourceID = pendingMediaSourceID
        let pinnedSourceID = switchSourceID ?? launchPinnedSourceID
        // A transcode carries only the audio PlaybackInfo names, so a track picked on the page goes
        // there too (Sodalite#250); the prefetch was asked without it and cannot stand in.
        let pickedAudioIndex = switchSourceID == nil
            ? pendingLaunchTrackPick?.playbackInfoAudioIndex(pinnedSourceID: pinnedSourceID) : nil
        let audioStreamIndex = pendingAudioStreamIndex ?? pickedAudioIndex
        pendingMediaSourceID = nil
        pendingAudioStreamIndex = nil
        let capabilities = PlaybackCapabilities.aetherEngine(
            maxStreamingBitrate: effectiveStreamingQuality.maxStreamingBitrate)
        func request(versionID: String?, audioTrack: Int?) -> PlaybackRequest {
            PlaybackRequest(itemID: item.id, userID: userID, capabilities: capabilities, purpose: .stream,
                            versionID: versionID, audioTrack: audioTrack)
        }
        // Only a prefetch that names THIS item: the play target can move between the prefetch and
        // the launch (Next Up rolling forward as the player exits, an auto-advance, a replaced item),
        // and an offer for the previous target would put its source id in MediaSourceId under this
        // item's path, which Jellyfin refuses with HTTP 400.
        var offerIsKept = false
        if allowingPrefetch,
           let cached = cachedPlaybackInfo?.matching(item.id, quality: effectiveStreamingQuality),
           !cached.sources.isEmpty, switchSourceID == nil, pickedAudioIndex == nil {
            offer = cached
            offerIsKept = true
        } else {
            offer = try await playbackService.offer(request(versionID: pinnedSourceID, audioTrack: audioStreamIndex))
            try throwIfSuperseded()
        }

        guard var source = offer.sources.first(where: { $0.id == launchPinnedSourceID })
            ?? offer.sources.first else {
            throw PlayerEngineError.noSource
        }
        // Sodalite#253: nobody named an audio, so a transcode carries the server's pick, and no later
        // switch can reach another track of it. The one the engine would have opened on direct play
        // goes into the request below.
        // Read off the offer, not the route. A route is nil while the address waits for its proof,
        // and that wait must not skip the re-ask.
        let startAudioIndex: Int? = audioStreamIndex == nil && source.recipe.method == .transcode
            ? Self.transcodeStartAudioIndex(entry: initialTrackEntry(),
                                            preferredLanguage: effectivePreferredAudioLanguage(), source: source)
            : nil
        // A subtitle the server picked itself is burned into a transcode, and Jellyfin prepares that
        // by extracting every subtitle from the whole file first: a minute on a 15 GB remux, past
        // AVPlayer's patience (Sodalite#87). Sodalite draws subtitles itself, so ask once more with
        // the source now known, which lets the request's "no subtitle" count.
        if source.burnsInSubtitle {
            LogTap.shared.note("[Quality] server burns in a subtitle; asking again pinned to \(source.id)")
            offer = try await playbackService.offer(request(versionID: source.id,
                                                            audioTrack: audioStreamIndex ?? startAudioIndex))
            try throwIfSuperseded()
            guard let pinned = offer.sources.first else { throw PlayerEngineError.noSource }
            source = pinned
            offerIsKept = false
        } else if let startAudioIndex {
            // Optional: an answer that fails or names no source keeps the first one, which plays.
            LogTap.shared.note("[Audio] transcode starts with audio \(startAudioIndex), asking again pinned to \(source.id)")
            do {
                let reasked = try await playbackService.offer(request(versionID: source.id, audioTrack: startAudioIndex))
                try throwIfSuperseded()
                if let pinned = reasked.sources.first {
                    offer = reasked
                    source = pinned
                    offerIsKept = false
                }
            } catch {
                try throwIfSuperseded()
                LogTap.shared.note("[Audio] start audio request failed, keeping the server's pick: \(error.localizedDescription)")
            }
        }
        playSessionID = offer.session?.rawValue
        mediaSourceID = source.id
        activePlaybackSource = source

        #if DEBUG
        print("[PlayerViewModel] Source: container=\(source.version.container ?? "nil"), route=\(source.recipe.method?.label ?? "none")")
        #endif

        // Keep all subtitle tracks: bitmap codecs (PGS/HDMV/DVB/DVD) now render as CGImage so they
        // belong in the picker, and forced tracks stay (many releases mark every track forced). Dedupe
        // keys on forced/signs/sdh descriptors so distinct same-language tracks don't collapse.
        subtitleStreams = Self.dedupedSubtitleStreams(from: source.tracks)
        sourceMediaStreams = source.tracks ?? []

        // Built here, from the address and token of this moment, never kept from when the offer
        // arrived. A prefetched offer can outlive the address it was asked on (audit NET-201). The
        // warm builds it the same way, so the URL this loads and the URL that was warmed for it are
        // the same string (AetherEngine#551 adopts by exact URL).
        let options = RouteOpenOptions(startPosition: plannedServerStart,
                                       audioTrack: audioStreamIndex ?? startAudioIndex,
                                       subtitleTrack: burnedSubtitleIndex, quality: effectiveStreamingQuality)
        guard let route = try await openServerRoute(for: source, options: options) else {
            // A kept offer that still builds no route after the proof gets one fresh answer, which
            // is what a launch without a prefetch would have started from.
            if offerIsKept, source.recipe.method != nil {
                LogTap.shared.note("[Quality] prefetched offer builds no route, asking the server again")
                pendingAudioStreamIndex = audioStreamIndex
                return try await resolveServerSource(allowingPrefetch: false)
            }
            throw PlayerEngineError.noURL
        }
        if let session = route.session { playSessionID = session.rawValue }
        openedRoute = route
        activePlayMethod = route.method
        streamTimeline = route.timeline
        // The recovery's new session is open; a load that fails from here is an ordinary failure.
        recoversLostSession = false
        routeSubtitleMethod = route.subtitlesAsSidecars && route.method != .transcode ? .transcode : nil
        // A direct play reads the subtitle out of the file itself.
        if route.method != .transcode && !route.servesHLSPlaylist { burnedSubtitleIndex = nil }
        #if DEBUG
        print("[PlayerViewModel] Using \(route.method.label)")
        #endif
        return (source, route.url)
    }

    /// The route the load plays, opened through the backend. The Jellyfin open waits for the
    /// address proof when the route is not there yet, see `MediaPlaybackBackend.openRoute`. nil when
    /// the source opens no route.
    private func openServerRoute(for source: OfferedSource, options: RouteOpenOptions) async throws -> PlaybackRoute? {
        do {
            let route = try await playbackService.openRoute(for: source, options: options)
            adoptOpenedRouteSession(route.session, versionID: source.id)
            do {
                try throwIfSuperseded()
            } catch {
                // Torn down while the start was on the wire: nobody will load or close this one.
                releaseOpenedRouteSession()
                throw error
            }
            return route
        } catch RouteOpenError.noRoute {
            try throwIfSuperseded()
            return nil
        }
    }

    /// Keeps the session a route open started, and releases the one it replaces: an outage retry,
    /// an item recovery and a failed load leave their session unclosed, and Silo would hold its
    /// stream slot (and a transcode) until its idle expiry. A session a close took over is no longer
    /// here, so a reload never ends one twice.
    private func adoptOpenedRouteSession(_ handle: PlaybackSessionHandle?, versionID: String) {
        guard let handle else { return }
        if let previous = openedRouteSession, previous.handle != handle {
            Task { try? await previous.stopTranscode() }
        }
        openedRouteSession = PlaybackSession(itemID: item.id, versionID: versionID, handle: handle) { [weak self] in
            self?.playbackService
        }.pinned(to: DependencyContainer.shared.sessionBoundReportService(for: playbackService))
    }

    private func releaseOpenedRouteSession() {
        guard let session = openedRouteSession else { return }
        openedRouteSession = nil
        Task { try? await session.stopTranscode() }
    }

    /// Where the server session starts, read the way `startPlayback` reads it after the resolve,
    /// without consuming the outage override. Only a backend that opens a session per load uses it.
    private var plannedServerStart: Duration? {
        if let override = resumeOverrideSeconds, override > 0 { return .playhead(seconds: override) }
        if !startFromBeginning, let position = item.userState?.position, position > .zero { return position }
        return nil
    }

    /// tvOS's single "Match Content" flag. It covers Match Dynamic Range AND Match Frame Rate with no
    /// way to tell them apart, which is exactly why it cannot answer whether the panel presents HDR
    /// (AE#459); it is passed to the engine as the criteria-matching input and nothing else.
    static var matchContentEnabled: Bool {
        #if os(tvOS)
        guard let win = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first
        else { return false }
        return win.avDisplayManager.isDisplayCriteriaMatchingEnabled
        #else
        return false
        #endif
    }

    /// Snapshot of whether the connected panel is currently presenting
    /// Whether the panel is presenting in HDR now (`UIScreen.currentEDRHeadroom` > 1.0). Feeds the
    /// engine's master-vs-media routing as the strong signal that master routing is safe even with
    /// Match Dynamic Range off (AetherEngine#4).
    static var panelIsInHDRMode: Bool {
        #if os(tvOS)
        guard let win = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first
        else { return false }
        // Headroom 1.0 = SDR, > 1.0 = HDR active; epsilon dodges a boundary float-comparison glitch.
        return win.screen.currentEDRHeadroom > 1.001
        #else
        return false
        #endif
    }

    /// Tear down the session. Local work (progress reporting, KVO, engine stop) finishes inline;
    /// the network reportStop is detached so a slow Jellyfin server can't stall the dismiss path
    /// (default 30s timeout would leave the player up on a slow CDN, DrHurt #12). Session endpoints
    /// opt into a 90s timeout so the position write survives a slow origin.
    func stopPlayback() {
        guard !didStopPlayback else { return }
        didStopPlayback = true
        sessionGeneration += 1
        // Latch teardown + cancel the in-flight launch (re-checked after every await in startPlayback;
        // cancel throws CancellationError out of player.load()) so a back-press-during-load can't resume
        // into player.load() after the player.stop() below.
        isTearingDown = true
        #if os(tvOS)
        cancelPendingPictureInPicture()
        #endif
        loadTask?.cancel()
        loadTask = nil
        finishPrerollWait(.tornDown)
        stopProgressReporting()
        progressReportOnDemandTask?.cancel()
        progressReportOnDemandTask = nil
        // External dismissals (deep link / TopShelf) don't cancel the next-episode countdown; left
        // running it fires playNextEpisode() behind a dismissed player (startPlayback resets isTearingDown
        // at entry, defeating the latch). Kill every UI timer with the session.
        nextEpisodeTimer?.cancel()
        nextEpisodeTimer = nil
        liveProgramFollow?.cancel()
        liveProgramFollow = nil
        // Not loadTask, so the cancel above never reached them (audit PHOST-204): a retune or zap still
        // in flight would otherwise load into the engine the next session owns.
        liveRetuneTask?.cancel()
        liveRetuneTask = nil
        liveRetryTask?.cancel()
        liveRetryTask = nil
        zapCommitTask?.cancel()
        zapCommitTask = nil
        cancelLiveReplayRetry()
        zapSettleTask?.cancel()
        zapSettleTask = nil
        zapLineupTask?.cancel()
        zapLineupTask = nil
        zapBannerHideTask?.cancel()
        zapBannerHideTask = nil
        controlsTimer?.cancel()
        controlsTimer = nil
        stopContinuousSeek()
        detailEnrichmentTask?.cancel()
        detailEnrichmentTask = nil
        scrubPreview.reset()
        let extractorToClose = frameExtractor
        frameExtractor = nil
        Task { await extractorToClose?.shutdown() }
        stopPictureAreaScan()
        deactivateASSRendering()
        if Self.clearsSharedFontCacheOnStop(isMultiviewTile: isMultiviewTile) {
            ASSFontCache.removeAll()
        }
        cancellables.removeAll()
        outageWatchdog?.cancel()
        outageWatchdog = nil
        // Capture position BEFORE stopping: player.stop() resets currentTime to 0. Completion-aware,
        // so leaving by hand during the credits files the episode as watched instead of parking it on
        // the Continue Watching shelf with a nearly full bar.
        let finalPosition = completionAwarePosition
        let closeServerSession = makeServerSessionClose(position: finalPosition,
                                                        reportsPosition: stopReportsPosition)
        // Engine does native teardown + HLS server shutdown + AVDisplayManager criteria reset in stopInternal().
        player.stop()
        // Tuner-release safety net: frees the server-side tuner even if the stop report fails to deliver. No-op for VOD.
        releaseLiveTunerIfNeeded()
        closeServerSession()
    }

    private var stopReportsPosition: Bool {
        !stopReportVetoed && SuspendedSessionReturn.stopMayReport(
            held: progressReportsHeldForSuspension,
            isPlaying: isPlaying,
            playedSinceHold: playedWhileReportsHeld,
            backendRunning: pipelineRunning)
    }

    /// The viewer is closing the player themselves. Far enough in that the stop report files the title as
    /// watched, this is its end for them, credits left or not. Goes out ahead of `stopPlayback`, which
    /// loses the position, and never from there: a deep link or the profile picker stops the player too.
    func announceEndIfWatched() {
        guard !didStopPlayback, hasStartedPlaying, !isLiveSession, stopReportsPosition,
              item.isFinished(byStopAt: completionAwarePosition) else { return }
        postPlaybackDidReachEnd()
    }

    private func postPlaybackDidReachEnd() {
        NotificationCenter.default.post(
            name: .playbackDidReachEnd, object: nil, userInfo: [PlaybackEndKey.itemID: item.id])
    }

    /// The server half of ending a session: the stop report (only if a start went out) and the
    /// explicit encode kill. Captures every value now and dispatches when called, because
    /// `player.stop()` and the tuner release in between clear what the report needs.
    func makeServerSessionClose(position finalPosition: Duration, reportsPosition: Bool = true,
                                refreshesShelf: Bool = true,
                                container: DependencyContainer = .shared) -> () -> Void {
        if hasStartedPlaying, reportsPosition {
            recordLocalProgress(position: finalPosition, played: hasReachedEndOfContent)
        }
        // Snapshot the payload + service and detach with a STRONG capture: a [weak self] task could be
        // deallocated by PlayerHostController's dismissal before the @MainActor hop ran, silently dropping
        // the position write.
        // The detached report builds its request later; a snapshot keeps it on this session when the
        // profile changes in between (audit LTM-R201).
        let session = playbackSession.pinned(to: container.sessionBoundReportService(for: playbackService))
        // This close ends the session a route open started; a later reload must not release it again.
        if let opened = openedRouteSession, opened.handle == session.handle { openedRouteSession = nil }
        let liveTuner = activeLiveTuner
        let method = activePlayMethod
        // Fire-and-forget so the caller can start the dismiss animation without waiting on PlaybackStopped.
        // Tracked by LiveTunerGate when it carries a live stream id, because Jellyfin closes that stream
        // on PlaybackStopped too: an untracked closer is one the next tune of the same channel can
        // overtake, and the id names the channel rather than this stream (#70).
        // No start went out (Back before PlaybackInfo answered, or a load that failed), so the server
        // has no session to close, and a stop here would write position 0 over the resume point.
        let sendsStopReport = hasReportedStart && reportsPosition
        if sendsStopReport { traktScrobble(.stop, position: finalPosition) }
        let seriesID = item.seriesId
        let serverID = item.serverID
        let reportWork: @Sendable () async -> Void = {
            if sendsStopReport {
                await Self.deliverStop(session, at: finalPosition, method: method, liveTuner: liveTuner,
                                       seriesID: seriesID, serverID: serverID, refreshesShelf: refreshesShelf)
            }
            // Explicit transcode kill independent of the stop report: orphaned live transcodes write an
            // endlessly growing stream.ts and fill the server disk (DELETE /Videos/ActiveEncodings, no-op when idle).
            try? await session.stopTranscode()
        }
        return {
            if liveTuner != nil {
                LiveTunerGate.shared.close(reportWork)
            } else {
                Task.detached { await reportWork() }
            }
        }
    }

    /// Single owner of `isLoading` at runtime (AetherEngine#85): ORs the host-load flag with the engine's
    /// `playbackPhase`. `.seeking` is left to the scrub UI. The live cold-transcode first `.playing` is
    /// premature (a stall follows ~700ms later), so a would-be clear inside that window is held and a
    /// delayed recompute settles it, preserving the old debounce without the former 15s heuristic.
    /// The engine holds the outgoing picture across an audio switch on both video paths (AetherEngine
    /// #711 follow-up, Dolby Vision included), so the spinner belongs on a scrim over it, not on black.
    private func markRebuildKeepsPicture() {
        guard player.playbackBackend == .native || player.playbackBackend == .software,
              player.activeAudioTrackIndex != nil else { return }
        rebuildKeepsPictureRequested = true
    }

    func recomputeLoadingIndicator() {
        let wantsSpinner = PlayerLoadingIndicator.showsSpinner(hostLoadActive: hostLoadActive,
                                                               phase: player.playbackPhase,
                                                               isBuffering: player.isBuffering)
        if !wantsSpinner, isLiveSession, let firstPlay = liveFirstPlayingAt,
           Date().timeIntervalSince(firstPlay) < 0.7 {
            if !scheduledLiveSpinnerRecheck {
                scheduledLiveSpinnerRecheck = true
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    guard let self else { return }
                    self.scheduledLiveSpinnerRecheck = false
                    self.recomputeLoadingIndicator()
                }
            }
            return
        }
        if hostLoadActive { rebuildKeepsPictureRequested = false }
        if wantsSpinner && !isLoading {
            spinnerKeepsPicture = rebuildKeepsPictureRequested
            rebuildKeepsPictureRequested = false
        }
        isLoading = wantsSpinner
    }

    // MARK: - State Observation (Combine)

    private func startObserving() {
        #if os(iOS)
        observeAirPlayPicture()
        #endif
        // Sodalite#87: a delivered transcode tells which codec this server encodes, which the quality
        // picker needs for its estimate and cannot read from the server's settings.
        player.$sourceVideoCodecName
            .receive(on: DispatchQueue.main)
            .sink { [weak self] codec in
                guard let self, let codec, self.activePlayMethod == .transcode,
                      self.player.videoRoute == .remoteBypass else { return }
                self.transcodeCodecMemory.record(server: self.playbackService.baseURL?.host(), deliveredCodec: codec)
            }
            .store(in: &cancellables)
        player.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                switch state {
                case .playing:
                    self.noteEngineStateWhileHeld(state)
                    let firstPlay = !self.hasStartedPlaying
                    self.hasStartedPlaying = true
                    self.isPlaying = true
                    // The presented size is known now, which a picked ratio needs.
                    if firstPlay { self.applyPictureMode() }
                    self.startPictureAreaScanIfNeeded()
                    if firstPlay {
                        // Resolve the successor once the pipeline delivers frames, NOT lazily at the
                        // end window: a jump straight to the end never passes through that window, so
                        // end-of-media routed as end-of-content and closed the player (Sodalite#67).
                        self.resolveNextEpisode()
                    }
                    #if os(iOS)
                    // Take over the native volume overlay only now that playback is up; during load the
                    // native overlay stays visible so hardware volume presses always show an indicator.
                    PlayerSystemVolume.activate()
                    #endif
                    if self.isLiveSession, firstPlay {
                        // Marks the cold-transcode window; recomputeLoadingIndicator() debounces the spinner
                        // clear against it (the first .playing flips ~1s before the start segment lands, stalls,
                        // then resumes, so clearing immediately would reveal a frozen frame).
                        self.liveFirstPlayingAt = Date()
                    }
                    let afterResumePress = self.resumePressPending
                    self.resumePressPending = false
                    if self.showControls {
                        self.scheduleControlsHide(after: TransportAutoHide.delay(afterResumePress: afterResumePress))
                    }
                case .paused:
                    self.isPlaying = false
                    self.resumePressPending = false
                    // Sodalite#93: this sink is the ONLY place that learns about every pause, including
                    // the ones raised from outside the app. See `TransportAutoHide` for why the two
                    // exceptions are the ones they are.
                    if TransportAutoHide.raisesTransport(errorVisible: self.errorMessage != nil,
                                                         inputLocked: self.isInputLocked) {
                        self.showControls = true
                    }
                case .ended:
                    // End-of-media on any backend: the engine surfaces .ended for native / software / audio
                    // alike (AetherEngine#63), so this fires uniformly without watching the AVPlayer directly.
                    self.isPlaying = false
                    self.noteEngineStateWhileHeld(state)
                    // PiP: with a next episode the auto-advance path swaps the item in place (native
                    // backend, 5.12.0); real end-of-content, a cancelled advance, or a SW-backend
                    // session (Phase A, no layer-stable reload yet) closes the window and ends the
                    // session, instead of parking a black frame in the corner.
                    switch NextEpisodePolicy.endOfPlaybackOutcome(
                        hasStartedPlaying: self.hasStartedPlaying,
                        pictureInPictureActive: self.player.pictureInPictureActive,
                        pictureInPictureCanAdvance: self.pipCanAdvanceCurrentBackend,
                        hasNextEpisode: self.nextEpisode != nil,
                        advanceCancelled: self.nextEpisodeCancelled,
                        overlayDismissed: self.nextEpisodeOverlayDismissed,
                        cardEnabled: self.preferences.showNextEpisodeCard,
                        autoplayEnabled: self.preferences.autoplayNextEpisode,
                        countdownEnabled: self.preferences.autoplayCountdown,
                        countdownRunning: self.nextEpisodeTimer != nil,
                        overlayVisible: self.showNextEpisodeOverlay
                    ) {
                    case .ignore:
                        break
                    case .endPictureInPicture:
                        self.onPiPContentEnded?()
                    case .advanceWithoutOverlay:
                        // Card dismissed, or countdown switched off: the episode was allowed to play
                        // out and the successor follows straight away (Sodalite#67).
                        LogTap.shared.note("[NextEp] end_of_media advance_without_overlay")
                        Task { @MainActor [weak self] in
                            await self?.playNextEpisode()
                        }
                    case .showOverlayAndAdvance:
                        // currentTime can stall a few seconds short of duration (demux's 15-20s
                        // look-ahead); cap the countdown at the configured length so the overlay copy
                        // stays readable. Reachable with the countdown off (autoplay off parks the card
                        // for a manual pick), hence the floor of 1 rather than the length as such.
                        let remaining = self.effectiveDuration - self.playbackTime
                        let length = max(1, self.preferences.nextEpisodeCountdownLength)
                        let seconds = min(length, max(1, Int(ceil(max(0, remaining)))))
                        self.showNextEpisodeOverlay = true
                        self.startNextEpisodeCountdown(from: seconds)
                    case .dismissPlayer:
                        // Real end-of-content (movie / last episode), or an advance the user rejected:
                        // `.ended` is terminal in the engine (seek and play are no-ops), so an open
                        // player here would be a dead screen.
                        self.postPlaybackDidReachEnd()
                        self.onPlaybackReachedEnd?()
                    }
                case .idle:
                    // Pure teardown (stop / new load); end-of-media is .ended now, so no next-episode trigger here.
                    self.isPlaying = false
                case .loading:
                    // Spinner is driven by playbackPhase (.loading / .rebuffering / .stalled) in
                    // recomputeLoadingIndicator(); nothing state-specific to do here now (AetherEngine#85).
                    break
                case .seeking:
                    break
                case .error(let msg):
                    // Read before anything branches: the engine assigns `errorInfo` ahead of `state`
                    // precisely so a `$state` sink can pick the classification up synchronously
                    // (AetherEngine#376), and the next state move clears it again.
                    let info = self.player.errorInfo
                    LogTap.shared.note(
                        PlayerEngineErrorPresentation.logLine(for: info, engineMessage: msg)
                    )
                    if self.isLiveSession, self.liveFirstPlayingAt == nil,
                       self.usedDirectLivePath, !self.didAttemptLiveFallback {
                        // Direct session died before first frame: consume the once-per-session fallback via
                        // the guarded retune path.
                        LogTap.shared.note("[LiveDirect] route=fallback reason=engine_error_pre_play(\(msg))")
                        self.handleLiveSourceReset()
                    } else if self.isLiveSession, self.liveFirstPlayingAt == nil,
                              self.usedLiveTunerFilePath, !self.didAbandonLiveTunerFile {
                        // Same, one route down (#70): the tuner-file read opened but never produced a
                        // frame, so spend the retreat to the static route rather than surfacing.
                        LogTap.shared.note("[LiveDirect] route=tunerfile abandoned reason=engine_error_pre_play(\(msg))")
                        self.handleLiveSourceReset()
                    } else if self.isLiveSession, self.liveFirstPlayingAt == nil {
                        // Live channel died before ever playing: friendly "unavailable" message ("Playback
                        // stopped" + raw text is for sessions that actually ran), unless the engine named
                        // something better.
                        self.setLiveChannelUnavailableError(info: info)
                    } else if self.isLiveSession {
                        // Mid-session live error: retune (recoverable like a source reset); the retune guard
                        // surfaces a friendly error once attempts are exhausted.
                        LogTap.shared.note("[Live] route=retune reason=engine_error_mid_session(\(msg))")
                        self.handleLiveSourceReset()
                    } else if self.leavesForRefusedStream(status: Self.refusedStatus(engineInfo: info)) {
                        // A refusal no retry changes (Plex's remote paywall): left with the backend's notice.
                    } else {
                        // Deliberately no replaced-item lookup here (tried and dropped, 2026-08-20): at the
                        // moment a *arr upgrade swaps the file, the library has removed the old item and not
                        // yet added the new one, so there is nothing to continue on, and a session that
                        // keeps trying is a session that never says anything. A dead source mid-playback
                        // gets the error screen; picking the title again is what recovers it.
                        self.setEnginePlaybackError(message: msg, info: info)
                    }
                }
            }
            .store(in: &cancellables)

        player.$playbackPhase
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase in
                guard let self else { return }
                self.recomputeLoadingIndicator()
                self.handlePhaseForOutage(phase)
            }
            .store(in: &cancellables)

        // Only .native: in the middle of a rebuild there is no host, and the limit reads 2x for that moment.
        player.$playbackBackend
            .receive(on: DispatchQueue.main)
            .sink { [weak self] backend in if backend == .native { self?.lowerSpeedToLimit() } }
            .store(in: &cancellables)

        // The spinner rule reads `isBuffering` now (a stall with the picture still running must not black
        // the screen out), so its changes have to reach the recompute the same way the phase does.
        player.$isBuffering
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.recomputeLoadingIndicator() }
            .store(in: &cancellables)

        player.clock.$sourceTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] t in self?.subtitleTime = t }
            .store(in: &cancellables)

        // Live source replay after a reconnect (Jellyfin transcode respawn re-served from the start);
        // engine parked the session and can't recover on the same URL, so re-negotiate at the live edge.
        player.liveSourceReset
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.handleLiveSourceReset() }
            .store(in: &cancellables)

        // AetherEngine#747: the same replay, but the engine still holds the DVR window and knows
        // which packets it already played, so a retry on that session comes before a retune.
        player.liveSourceReplayExhausted
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.handleLiveSourceReplayExhausted() }
            .store(in: &cancellables)

        // Sodalite#104: a pause longer than the DVR depth costs the viewer the stretch the sliding
        // window took while they were away, and the resume lands somewhere else. The engine's clamp
        // is right and was silent; this is the sentence that goes with it.
        player.liveResumeClamped
            .receive(on: DispatchQueue.main)
            .sink { [weak self] clamp in self?.noteLiveResumeClamped(clamp) }
            .store(in: &cancellables)

        // Sodalite#65: the system turned captions on by itself (muted playback and the other two
        // automatic-caption triggers). The engine deselected its own rendition and hands the request
        // over; the app answers the mute case with its own subtitles.
        player.systemCaptionRequest
            .receive(on: DispatchQueue.main)
            .sink { [weak self] request in self?.handleSystemCaptionRequest(request) }
            .store(in: &cancellables)

        player.clock.$currentTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] time in self?.applyClockTick(time: time) }
            .store(in: &cancellables)

        player.$duration
            .receive(on: DispatchQueue.main)
            .sink { [weak self] dur in
                guard let self else { return }
                // A growing remux reports only its produced part; the item's length is the total.
                let total = self.streamTimeline == nil ? dur : self.effectiveDuration
                self.totalTime = total > 0 ? self.formatSeconds(total) : "00:00"
                // remainingTime is gated on the whole-second change in the clock sink; force a refresh
                // on the next tick so a late-resolving duration updates the label without a ~1s lag.
                self.lastDisplayedSecond = -1
            }
            .store(in: &cancellables)

        player.clock.$bufferedPosition
            .receive(on: DispatchQueue.main)
            .sink { [weak self] pos in
                guard let self else { return }
                self.bufferedProgress = Self.bufferedProgressValue(
                    bufferedPosition: pos, duration: self.effectiveDuration, isLive: self.isLiveSession)
            }
            .store(in: &cancellables)

        player.$videoFormat
            .receive(on: DispatchQueue.main)
            .sink { [weak self] format in
                guard let self else { return }
                // Log videoFormat transitions for TestFlight diagnostics (engine sources it from the demuxer
                // probe + late-discovered HDR10+ T.35 SEI mid-stream).
                if format != self.videoFormat {
                    let line = "[PlayerVM] videoFormat changed: \(self.videoFormat) → \(format)"
                    print(line)
                    LogTap.shared.note(line)
                }
                if VideoFormatAnnouncement.announces(from: self.videoFormat, to: format) {
                    self.announceVideoFormat(format)
                }
                // AE#459: no second clamp here. The engine already publishes what the PANEL presents
                // (`presentedVideoFormat`), and this one asked the wrong question: tvOS reports Match
                // Dynamic Range and Match Frame Rate through one combined flag, so an Apple TV whose output
                // format is fixed to HDR with matching off was relabelled SDR while it was demonstrably
                // showing HDR, and it would have overridden the engine's late panel probe right back.
                self.videoFormat = format
            }
            .store(in: &cancellables)

        player.$activeUpscale
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in self?.upscaleStatus = status }
            .store(in: &cancellables)

        // Mirror engine cues into `subtitleCues` only when the engine is the source. The legacy HTTP path
        // (bitmap / transcode) writes subtitleCues directly with isSubtitleActive == false, so the guard
        // keeps the two paths from clobbering each other.
        player.$subtitleCues
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cues in
                guard let self else { return }
                guard self.player.isSubtitleActive else { return }
                self.subtitleCues = ForcedSubtitleFallback.filteredCues(cues, mode: self.forcedSubtitleFallback)
            }
            .store(in: &cancellables)

        // Secondary companion subtitle cues (issue #47); same mirror contract as the primary sink.
        player.$secondarySubtitleCues
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cues in
                guard let self else { return }
                guard self.player.isSecondarySubtitleActive else { return }
                self.secondarySubtitleCues = cues
            }
            .store(in: &cancellables)

        // No removeDuplicates: a track reset clears the hint locally, and the engine's next `true`
        // for the new track must still get through.
        player.$isLoadingSubtitles
            .receive(on: DispatchQueue.main)
            .sink { [weak self] loading in
                self?.subtitleLoadingDidChange(loading)
            }
            .store(in: &cancellables)

        // Engine is the source of truth for the active audio track; mirror it so the picker reflects what
        // the pipeline settled on (not the requested track mid-reload, which made early scrubs look broken).
        player.$activeAudioTrackIndex
            .receive(on: DispatchQueue.main)
            .sink { [weak self] index in
                guard let self else { return }
                // Under a transcode the menu speaks Jellyfin indexes, not the engine's one track.
                self.activeAudioIndex = self.servesOneAudioPerTranscode ? self.transcodedAudioStreamIndex : index
            }
            .store(in: &cancellables)

        // Live has no Jellyfin stream list (the live load returns before the VOD mapping), so the
        // engine's own table is the session's subtitle source. Reactive, not a read after load: a
        // broadcast stream can surface a subtitle track late, and a channel switch replaces the list.
        player.$subtitleTracks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tracks in
                guard let self else { return }
                guard self.isLiveSession else {
                    // A load in flight still shows the previous item's table; the load itself reads
                    // the fresh one before its automatic pick.
                    if !self.hostLoadActive { self.refreshEngineSubtitleInventory() }
                    return
                }
                let mapped = LiveSubtitleTracks.mediaStreams(from: tracks)
                let indices = mapped.map(\.index)
                guard indices != self.lastLiveSubtitleIndices else { return }
                self.lastLiveSubtitleIndices = indices
                self.subtitleStreams = mapped
                // The empty case is logged too. A channel delivered as a server transcode carries no
                // subtitle stream at all, which is a routing answer, not a failure, and a diagnostic
                // that stays silent there reads exactly like a sink that never fired.
                let detail = mapped.isEmpty ? "" : ": " + mapped
                    .map { "\($0.index):\($0.codec ?? "?")/\($0.language ?? "und")" }
                    .joined(separator: ", ")
                LogTap.shared.note("[LiveSubs] engine published \(mapped.count) subtitle track(s)\(detail)")
                // First real list of the session: apply the same automatic pick VOD gets. The audio
                // track is settled by now, so the foreign-audio rule works here; as a pre-load
                // LoadOptions language list it could not have been expressed at all.
                guard !mapped.isEmpty, !self.didAutoSelectLiveSubtitle else { return }
                self.didAutoSelectLiveSubtitle = true
                let audioLanguage = self.heardAudioLanguage
                self.applyPreferredSubtitle(forAudioLanguage: audioLanguage)
            }
            .store(in: &cancellables)
    }

    // MARK: - Controls

    /// True while a post-background pipeline reload is in flight. The reload auto-plays, then policy
    /// pauses ("don't auto-resume after a Home/sleep gap"); but if the user pressed Play during the
    /// slow reload that intent wins and the trailing pause must be skipped (else "play does nothing").
    private(set) var isAwaitingBackgroundReload = false
    private var userToggledDuringBackgroundReload = false

    /// Mark the start of the post-background reload window; call before awaiting `reloadAtCurrentPosition()`.
    func beginBackgroundReload() {
        isAwaitingBackgroundReload = true
        userToggledDuringBackgroundReload = false
    }

    /// Apply post-reload pause policy: hold paused on the resumed frame UNLESS the user toggled
    /// play/pause during the reload (their intent wins). Surfaces controls either way. A live retune
    /// passes `holdPaused: false` for a session that was playing (`liveRetuneHoldsPaused`).
    func finishBackgroundReload(holdPaused: Bool = true) {
        let userIntervened = userToggledDuringBackgroundReload
        isAwaitingBackgroundReload = false
        userToggledDuringBackgroundReload = false
        if !userIntervened && holdPaused { player.pause() }
        showControlsTemporarily()
    }

    func togglePlayPause() {
        if isAwaitingBackgroundReload { userToggledDuringBackgroundReload = true }
        let stateBeforePress = player.state
        player.togglePlayPause()
        // `play()` publishes `.playing` synchronously, so a delivery that consumes the flag is already
        // queued; a press the engine ignored (seeking, ended, error) cannot leave it behind.
        resumePressPending = stateBeforePress != .playing && player.state == .playing
        reportProgressIfNeeded()
        showControls = true
        scheduleControlsHide()
    }

    /// Seek by the user's configured interval; direction +1 (right) or -1 (left). Wraps the seconds
    /// variant so the press handler doesn't need a Preferences lookup.
    func seekJumpByConfiguredInterval(direction: Int) {
        let interval = preferences.skipSeconds(direction: direction)
        let signed = (direction < 0 ? -1 : 1) * interval
        seekJump(seconds: Double(signed))
    }

    /// Where a press-seek lands, given where it starts from and what it is allowed to reach.
    ///
    /// Sodalite#151 round 3: a press that cannot move the playhead is not a press the readout may
    /// count. Standing at 0:00, every further press left went on counting 5x, 6x, 7x, because the
    /// clamp that ate the jump ran after the count, and the comb had nothing left to draw between.
    /// The ceiling is the one every other scrub path uses, so on live a forward press stops at the
    /// live edge rather than at the right end of a rail that cannot be aimed at.
    nonisolated static func jumpTarget(from base: Float, seconds: Double,
                                       duration: Double, ceiling: Float) -> Float {
        guard duration > 0 else { return base }
        return max(0, min(ceiling, base + Float(seconds / duration)))
    }

    func seekJump(seconds: Double) {
        let dur = scrubReferenceDuration
        guard dur > 0 else { return }

        let base = isScrubbing ? scrubProgress : progress
        let target = Self.jumpTarget(from: base, seconds: seconds, duration: dur,
                                     ceiling: scrubCeiling)
        guard target != base else {
            // The press was made even though the playhead cannot answer it, so the bar stays up:
            // what it is saying is that the end is the end.
            showControlsTemporarily()
            return
        }

        // Sodalite#63: remember where a backward jump started so the commit can open the subtitle
        // window. A forward jump abandons a pending origin rather than extending it. Both jump gestures
        // pass through here (tvOS interval press, iOS double tap); pan and hold-to-seek do not.
        if seconds < 0 {
            // Sodalite#65: the burst's own origin, which outlives the commit that consumes the
            // per-commit one. Without it, press four of a burst would measure its 10 s against the
            // position press three landed on and reopen a window the burst had just outgrown.
            skipBackBurstOrigin = SkipBackSubtitleWindow.burstOrigin(
                previous: skipBackBurstOrigin,
                playhead: playbackTime,
                secondsSinceLastJump: lastBackwardJumpAt.map { Date().timeIntervalSince($0) })
            pendingSkipBackOrigin = skipBackBurstOrigin
            // iOS answers a skip back with a caption request of its own; stamp the jump so that
            // request is read as what it is instead of as muted playback.
            lastBackwardJumpAt = Date()
        } else {
            pendingSkipBackOrigin = nil
            skipBackBurstOrigin = nil
        }

        if !isScrubbing {
            isScrubbing = true
            scrubStartProgress = progress
            scrubProgress = progress
        }

        // Sodalite#104: a press is exact and countable, so the readout says the interval and how many
        // of them this burst has landed. A burst that changes direction starts counting again.
        let direction = seconds < 0 ? -1 : 1
        if case .press(let interval, let count, let previous) = seekReadout,
           previous == direction, interval == abs(Int(seconds.rounded())) {
            seekReadout = .press(seconds: interval, count: count + 1, direction: direction)
        } else {
            seekReadout = .press(seconds: abs(Int(seconds.rounded())), count: 1, direction: direction)
        }

        showControls = true
        controlsTimer?.cancel()

        scrubProgress = target
        // scrubTime is VOD-only (live bar renders its own behind-live label); preview is fed for live
        // via updateLiveScrubPreview (DVR-cache thumbnails).
        if !isLiveSession {
            scrubTime = formatSeconds(Double(scrubProgress) * dur)
            scrubPreview.update(fraction: scrubProgress, durationSeconds: dur)
        } else { updateLiveScrubPreview() }

        // Sodalite#114 (was the opt-in of #60): the press IS the seek and the transport rising is its
        // feedback, the way the system player behaves. The short idle is what makes three quick presses
        // one seek rather than three restarts, and it keeps a press landing mid-seek from computing its
        // target off a stale position.
        //
        // Sodalite#104: on its own task, not on `controlsTimer`. See `skipCommitTask`.
        skipCommitTask?.cancel()
        skipCommitTask = Task {
            try? await Task.sleep(for: .seconds(Self.skipCommitDelay))
            guard !Task.isCancelled else { return }
            commitScrub()
        }
    }

    /// Idle window a left/right press waits before it seeks, so a burst of presses coalesces into a
    /// single seek.
    static let skipCommitDelay: Double = 0.3

    /// Reset the error trio so a fresh `startPlayback` shows nothing stale while loading.
    func clearError() {
        errorMessage = nil
        errorIcon = nil
        errorTitle = nil
        canRetryAfterOutage = false
        errorFocus = .back
    }

    // MARK: - Error screen input (tvOS press machine)

    /// Horizontal step on the error screen.
    func moveErrorFocus(by direction: Int) {
        errorFocus = errorFocus.stepped(by: direction, hasRetry: canRetryAfterOutage)
    }

    /// What the Select press on the error screen resolved to. Retry is performed here; dismissing the
    /// player belongs to the host, which owns the modal.
    enum ErrorAction { case retried, dismiss }

    func commitErrorFocus() -> ErrorAction {
        guard errorFocus == .retry, canRetryAfterOutage else { return .dismiss }
        retryAfterOutage()
        return .retried
    }

    /// Categorise a playback-start error into an icon + title + body trio for the overlay; body stays
    /// the underlying localizedDescription so the user sees the real reason.
    func setError(from error: Error) {
        // Where the app already measured why the server does not answer, it says that instead of
        // guessing at "Connection problem". Narrow by construction: a failure that carries its own
        // reason is never touched, see `PlayerReachabilityFace`.
        if let trio = PlayerReachabilityFace.trio(
            for: error, verdict: serverReachability(), serverName: serverName
        ) {
            errorIcon = trio.icon
            errorTitle = trio.title
            errorMessage = trio.message
            return
        }
        let icon: String
        let title: String
        if let api = error as? APIError {
            switch api {
            case .serverUnreachable:
                icon = "wifi.exclamationmark"
                title = String(localized: "player.error.connection.title", defaultValue: "Connection problem")
            case .networkError:
                icon = "wifi.exclamationmark"
                title = String(localized: "player.error.connection.title", defaultValue: "Connection problem")
            case .timeout:
                icon = "clock.badge.exclamationmark"
                title = String(localized: "player.error.timeout.title", defaultValue: "Request timed out")
            case .unauthorized:
                icon = "lock.shield"
                title = String(localized: "player.error.unauthorized.title", defaultValue: "Sign-in required")
            case .httpError(let statusCode, _):
                if statusCode == 404 {
                    icon = "questionmark.folder"
                    title = String(localized: "player.error.notFound.title", defaultValue: "Item unavailable")
                } else if (500..<600).contains(statusCode) {
                    icon = "server.rack"
                    title = String(localized: "player.error.server.title", defaultValue: "Server error")
                } else {
                    icon = "exclamationmark.triangle"
                    title = String(localized: "player.error.generic.title", defaultValue: "Couldn't start playback")
                }
            case .certificateUntrusted:
                // Same reasoning as the local-network case below: the server answered, so a
                // connection face would describe the wrong thing. What is wrong is that we cannot
                // tell whether the answer came from the server.
                icon = "lock.trianglebadge.exclamationmark"
                title = String(
                    localized: "player.error.certificateRejected.title",
                    defaultValue: "Server identity not verified"
                )
            case .localNetworkDenied:
                // Named rather than folded into the connection face: the whole point of Sodalite#92
                // is that this failure is not a connection problem, and the overlay under this title
                // carries the sentence that says where the switch is.
                icon = "network.slash"
                title = String(localized: "localNetwork.denied.title", defaultValue: "Local Network access is off")
            case .invalidURL, .invalidResponse, .decodingError:
                icon = "exclamationmark.triangle"
                title = String(localized: "player.error.generic.title", defaultValue: "Couldn't start playback")
            }
        } else if let engine = error as? PlayerEngineError {
            switch engine {
            case .noSource, .noURL:
                icon = "questionmark.video"
                title = String(localized: "player.error.noVideo.title", defaultValue: "Couldn't open this video")
            case .liveAudioUnsupported, .liveAudioNeedsServerTranscoding:
                // Its own headline rather than "Channel unavailable": the advice is the opposite of
                // every other live error, since no retry and no server setting can decode AC-4 (#100).
                icon = "waveform.slash"
                title = String(
                    localized: "player.error.liveAudioUnsupported.title",
                    defaultValue: "Channel not supported"
                )
            }
        } else {
            icon = "exclamationmark.triangle"
            title = String(localized: "player.error.generic.title", defaultValue: "Couldn't start playback")
        }
        errorIcon = icon
        errorTitle = title
        errorMessage = ErrorText.user(for: error)
    }

    /// A start failure, painted from the engine's classification where it has one.
    ///
    /// `setError(from:)` can only read the thrown error, and what `player.load()` throws is opaque: its
    /// `localizedDescription` is the engine's own English sentence ("Origin answered HTTP 400 for the
    /// source"), which in a 26-language app is an untranslated string describing the plumbing. The typed
    /// `errorInfo` beside it is the part that classifies, and the host already has localized copy for
    /// every face it names. Where the classification has no face worth the swap, the start-failure trio
    /// stays exactly as it was.
    func setStartError(_ error: Error, engineInfo: PlaybackErrorInfo?) {
        let face = PlayerEngineErrorPresentation.face(for: engineInfo)
        guard face != .engineMessage else {
            setError(from: error)
            return
        }
        let trio = PlayerEngineErrorPresentation.trio(
            for: face,
            engineMessage: ErrorText.user(for: error),
            context: .start
        )
        errorIcon = trio.icon
        errorTitle = trio.title
        errorMessage = trio.message
    }

    /// Friendly trio for a live channel the server can't deliver (dead upstream); covers engine-level
    /// open failures where the raw message would be noise. Network/auth APIErrors keep setError(from:).
    ///
    /// "Unavailable" is the fallback, not the verdict: where the engine typed the failure, that naming wins
    /// (a refusal and an origin out of connection slots are not the channel being off the air).
    func setLiveChannelUnavailableError(info: PlaybackErrorInfo? = nil) {
        let trio = PlayerEngineErrorPresentation.trio(
            for: PlayerEngineErrorPresentation.liveFace(for: info),
            engineMessage: ""
        )
        errorIcon = trio.icon
        errorTitle = trio.title
        errorMessage = PlayerEngineErrorPresentation.appendingReportCode(to: trio.message, from: info)
    }

    /// Engine-side terminal error mid-playback (decoder/renderer death, network drop after handoff).
    ///
    /// With an `info` the host writes its own localized sentence for the failures it can name (a refused
    /// stream, a missing file, a metered origin, Dolby Vision this device cannot decode); without one, or
    /// for a kind this build does not recognise, the headline reads "stopped" and the engine's own text
    /// stays the body, which is also what the two live call sites want, since they pass a sentence they
    /// already localized themselves.
    func setEnginePlaybackError(message: String, info: PlaybackErrorInfo? = nil) {
        let trio = PlayerEngineErrorPresentation.trio(
            for: PlayerEngineErrorPresentation.face(for: info),
            engineMessage: message
        )
        errorIcon = trio.icon
        errorTitle = trio.title
        errorMessage = trio.message
    }

    // MARK: - Source outage

    /// Engine phase changed: drive the connection chip and arm / disarm the server probe.
    ///
    /// `.stalled` is the reader's network axis, so it is the only phase that says "the source is not
    /// delivering". Everything else means the reader is fine and whatever it was fighting is over.
    private func handlePhaseForOutage(_ phase: PlaybackPhase) {
        let stalled = PlayerLoadingIndicator.showsConnectionNotice(hostLoadActive: hostLoadActive, phase: phase)
        updateConnectionNotice(stalled: stalled)
        outageWatchdogIfNeeded()?.phaseChanged(to: phase)
    }

    private func updateConnectionNotice(stalled: Bool) {
        connectionNoticeTask?.cancel()
        connectionNoticeTask = nil
        guard stalled else {
            showsConnectionNotice = false
            return
        }
        guard !showsConnectionNotice else { return }
        connectionNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(PlayerViewModel.connectionNoticeDelay))
            guard !Task.isCancelled, let self else { return }
            self.showsConnectionNotice = true
        }
    }

    /// Built on first use because it needs nothing else from the session: a player that never stalls never
    /// creates one. Nil when the service has no base URL, which also means no probe can be trusted, so no
    /// outage is ever called.
    private func outageWatchdogIfNeeded() -> SourceOutageWatchdog? {
        if let outageWatchdog { return outageWatchdog }
        guard let base = playbackService.baseURL else { return nil }
        let backend = mediaBackend?.kind ?? .jellyfin
        let watchdog = SourceOutageWatchdog(
            probe: { await ServerProbe.ready(base, backend: backend) },
            onOutage: { [weak self] in self?.handleSourceOutage() }
        )
        outageWatchdog = watchdog
        return watchdog
    }

    /// The app left / returned to the foreground. iOS keeps playing audio in the background on purpose
    /// (AetherEngine#127 grace, PiP), so a session the user cannot see must not be torn down over a probe.
    func setAppActive(_ active: Bool) {
        outageWatchdog?.setActive(active)
    }

    /// The server stopped answering while the reader was stalled. The engine would reach the same verdict
    /// on its own, but only after its reconnect ladder and two revives, i.e. minutes of spinner.
    private func handleSourceOutage() {
        guard errorMessage == nil, !isTearingDown else { return }
        LogTap.shared.note("[Outage] server unreachable while stalled; pausing and surfacing terminal error")
        serverConfirmedUnreachable = true
        outageResumeSeconds = isLiveSession ? nil : playbackTime
        // Pause rather than stop: it silences the audio that was still draining out of the segment cache
        // while leaving the session intact for a retry, and it keeps the normal teardown path in charge of
        // the stop report.
        player.pause()
        isPlaying = false
        hostLoadActive = false
        updateConnectionNotice(stalled: false)
        setServerUnreachableError(host: playbackService.baseURL?.host ?? "")
    }

    /// Terminal trio for a confirmed server outage. Distinct from `setEnginePlaybackError` because this one
    /// names a cause the viewer can act on, and it is the only error that offers a retry.
    private func setServerUnreachableError(host: String) {
        errorIcon = "wifi.exclamationmark"
        errorTitle = String(
            localized: "player.error.serverLost.title",
            defaultValue: "Connection to the server lost"
        )
        errorMessage = String(
            format: String(
                localized: "player.error.serverLost.body",
                defaultValue: "Sodalite can no longer reach %@. Playback was paused, your position is kept."
            ),
            host
        )
        canRetryAfterOutage = true
        errorFocus = .initial(hasRetry: true)
    }

    /// "Try again" on the outage screen: re-runs the whole session against the server, resuming where the
    /// outage hit. The cached PlaybackInfo is dropped on purpose, a restarted server knows nothing about
    /// that play session.
    func retryAfterOutage() {
        guard canRetryAfterOutage else { return }
        LogTap.shared.note("[Outage] retry requested at \(String(format: "%.1f", outageResumeSeconds ?? 0))s")
        canRetryAfterOutage = false
        serverConfirmedUnreachable = false
        outageWatchdog?.reset()
        cachedPlaybackInfo = nil
        resumeOverrideSeconds = outageResumeSeconds
        outageResumeSeconds = nil
        // Live recovery counts its own attempts; a manual retry is not one of the automatic retunes.
        liveRetuneCount = 0
        lastLiveRetuneAt = nil
        cancelLiveReplayRetry()
        clearError()
        if !isLiveSession {
            // The new session starts with nothing picked; the viewer's picks come back through the carry.
            // Keep one that a failed load left pending: the picks are cleared by now, a second carry
            // would turn subtitles off (audit final review FR-PLR-2).
            pendingSessionCarry = pendingSessionCarry ?? SessionCarry(subtitleStreamIndex: activeSubtitleIndex,
                                                                      secondarySubtitleStreamIndex: activeSecondarySubtitleIndex,
                                                                      speedIndex: activeSpeedIndex,
                                                                      audioStreamIndex: playingJellyfinAudioStreamIndex)
            // A transcode carries only the audio PlaybackInfo names, and the index counts only with
            // the source pinned (Sodalite#253).
            if servesOneAudioPerTranscode, let audio = pendingSessionCarry?.audioStreamIndex {
                pendingMediaSourceID = mediaSourceID
                pendingAudioStreamIndex = audio
            }
        }
        resetSessionState(.sameItemReload)
        stopForRestart()
        guard isLiveSession else {
            beginPlayback()
            return
        }
        // The server never went away, so the old tuner and play session are still open there. They are
        // closed first, with the spinner up while that runs (audit PHOST-202, R-SESSION-CLOSE-4).
        // The reopen waits for the whole close, not for the gate's settle window: on a shaky network the
        // close could otherwise land on the new stream of the same channel id (#70, R2-SESSION-CLOSE-1).
        hostLoadActive = true
        let close = beginLiveSessionClose()
        // A zap made while the close runs opens its own channel; the reopen then belongs to nobody
        // (audit final review FR-PLR-1, the #70 shape).
        let channelID = liveChannel?.id
        let generation = sessionGeneration
        liveRetryTask?.cancel()
        liveRetryTask = Task { @MainActor [weak self] in
            await close?.finished.value
            guard let self, !Task.isCancelled, !self.isTearingDown,
                  self.liveChannel?.id == channelID, self.sessionGeneration == generation else { return }
            self.liveRetryTask = nil
            self.beginPlayback()
        }
    }

    /// Reload after the library answered a failed session: same shape as `retryAfterOutage`, different
    /// reason, so the two stay side by side. `seconds` carries the position a replaced item cannot carry
    /// itself (the new file is a new item, its own userData starts at zero).
    func restartAfterItemRecovery(resumeAt seconds: Double?) {
        canRetryAfterOutage = false
        serverConfirmedUnreachable = false
        outageWatchdog?.reset()
        cachedPlaybackInfo = nil
        resumeOverrideSeconds = seconds
        // The replacement is another file: the old file's subtitle index means nothing on it.
        pendingSessionCarry = nil
        clearError()
        resetSessionState(.sameItemReload)
        forgetPictureArea()
        stopForRestart()
        beginPlayback()
    }

    /// Stops the engine for a session that starts again at once. A final stop would clear
    /// `pictureInPictureActive` under an open software PiP window, and in the background the restarted
    /// session then plays its sound without a picture. Leaving the player still does the final stop.
    private func stopForRestart() {
        player.stop(finalTeardown: false)
    }

    /// Whether this session offers a rung choice: not on live, which has its own ladder, and not on a
    /// file every rung already fits (Sodalite#87).
    var supportsQualityChoice: Bool { !isLiveSession && !isLocalSession && pickerQualities.count > 1 }

    /// The rungs the player's picker offers for the file on screen: Original, and only the rungs that
    /// actually transcode it. A rung the file fits under plays the original, so choosing it changes
    /// nothing (Sodalite#87).
    var pickerQualities: [StreamingQuality] {
        Self.pickerQualities(sourceBitrate: activeVersion?.bitrate, canTranscodeVideo: canTranscodeVideo)
    }

    static func pickerQualities(sourceBitrate: Int?, canTranscodeVideo: Bool = true) -> [StreamingQuality] {
        StreamingQuality.allCases.filter {
            $0 == .original || (canTranscodeVideo && $0.bites(sourceBitrate: sourceBitrate))
        }
    }

    /// The row the picker marks: a rung that does not bite plays the original, so Original is what runs.
    var displayedStreamingQuality: StreamingQuality {
        Self.displayedQuality(effective: effectiveStreamingQuality, sourceBitrate: activeVersion?.bitrate)
    }

    static func displayedQuality(effective: StreamingQuality, sourceBitrate: Int?) -> StreamingQuality {
        effective.bites(sourceBitrate: sourceBitrate) ? effective : .original
    }

    /// In-player rung pick (Sodalite#87). A new rung is a new stream: close the server session so
    /// no ffmpeg outlives it, then run the session again from the same second. Same shape as
    /// `retryAfterOutage`; the prefetch is dropped because it was fetched at the old rung.
    func selectStreamingQuality(_ quality: StreamingQuality) {
        guard supportsQualityChoice, quality != effectiveStreamingQuality else { return }
        // Neither rung transcodes this file: both play the original, so there is nothing to reopen.
        if activePlayMethod != .transcode, let bitrate = activeVersion?.bitrate,
           !effectiveStreamingQuality.bites(sourceBitrate: bitrate), !quality.bites(sourceBitrate: bitrate) {
            streamingQuality = quality
            return
        }
        reopenServerSession(
            log: "[Quality] \(effectiveStreamingQuality.rawValue) -> \(quality.rawValue)",
            quality: quality, audioStreamIndex: playingJellyfinAudioStreamIndex)
    }

    /// The Jellyfin audio stream playing now, for a reopen to name again. Under a transcode that is
    /// the menu's own index; elsewhere the engine's track is matched back by what it is.
    var playingJellyfinAudioStreamIndex: Int? {
        if servesOneAudioPerTranscode { return activeAudioIndex }
        let activeAudio = player.audioTracks.first { $0.id == activeAudioIndex }
        return Self.jellyfinAudioStreamIndex(
            language: activeAudio?.language, channels: activeAudio?.channels, codec: activeAudio?.codec,
            in: activeVersion?.tracks)
    }

    /// A new stream of the same item from the same second: a rung pick (Sodalite#87) or an audio pick
    /// under a transcode (Sodalite#253). The server session closes so no ffmpeg outlives it, and the
    /// prefetch is dropped because it describes the old stream. Same shape as `retryAfterOutage`.
    func reopenServerSession(log: String, quality: StreamingQuality?, audioStreamIndex: Int?,
                             reappliesSubtitleRule: Bool = false) {
        // A reload that has not started yet still holds the second the viewer was at; the clock
        // reads zero until the new session plays.
        // From the outage error the clock may already read zero; the outage kept where it hit.
        let resumeAt = resumeOverrideSeconds ?? outageResumeSeconds ?? playbackTime
        LogTap.shared.note("\(log) at \(String(format: "%.1f", resumeAt))s")
        let closeServerSession = makeServerSessionClose(position: .playhead(seconds: resumeAt))
        // The engine stop below zeroes its clock; sinks left armed would copy that into the transport
        // bar. startPlayback arms them again for the new session.
        cancellables.removeAll()
        stopProgressReporting()
        // A countdown left running would advance while the reload is in flight.
        resetNextEpisodeOverlayState()
        hasWarmedSuccessor = false
        pendingMediaSourceID = mediaSourceID
        pendingAudioStreamIndex = audioStreamIndex
        // The next session reports its own start; the closed one must not be closed again by a
        // later stopPlayback.
        hasReportedStart = false
        playSessionID = nil
        if let quality { streamingQuality = quality }
        cachedPlaybackInfo = nil
        resumeOverrideSeconds = resumeAt > 0 ? resumeAt : nil
        pendingSessionCarry = pendingSessionCarry ?? SessionCarry(subtitleStreamIndex: activeSubtitleIndex,
                                                                  secondarySubtitleStreamIndex: activeSecondarySubtitleIndex,
                                                                  speedIndex: activeSpeedIndex)
        if reappliesSubtitleRule { pendingSessionCarry?.reappliesSubtitleRule = true }
        if let audioStreamIndex { pendingSessionCarry?.audioStreamIndex = audioStreamIndex }
        // A switch picked from the outage error is a new session: nothing of the outage carries.
        serverConfirmedUnreachable = false
        outageResumeSeconds = nil
        outageWatchdog?.reset()
        clearError()
        resetSessionState(.sameItemReload)
        stopForRestart()
        closeServerSession()
        beginPlayback()
    }

    /// The library file's facts the quality picker estimates from (Sodalite#87). Under a transcode
    /// Jellyfin's source still describes the file, which is what an estimate needs.
    var transcodeSourceFacts: TranscodeSourceFacts {
        let video = activeVersion?.tracks?.first { $0.kind == .video }
        return TranscodeSourceFacts(bitrate: activeVersion?.bitrate, width: video?.width,
                                    frameRate: video?.realFrameRate ?? video?.averageFrameRate)
    }

    @ObservationIgnored let transcodeCodecMemory = TranscodeCodecMemory(defaults: .standard)

    func probeTranscodeCodecIfNeeded() async {
        let service = playbackService
        await TranscodeCodecProbe.run(
            itemID: item.id, userID: userID, server: service.baseURL?.host(), mediaSourceID: mediaSourceID,
            service: service, memory: transcodeCodecMemory,
            fetch: TranscodeCodecProbe.fetchPlaylist)
    }

    func qualityPickerHint(_ quality: StreamingQuality) -> String? {
        quality.pickerHint(source: transcodeSourceFacts,
                           serverEncodesHEVC: transcodeCodecMemory.encodesHEVC(server: playbackService.baseURL?.host()))
    }

    /// The language being heard: the engine's, and under a transcode, where Jellyfin drops the stream
    /// metadata and the engine can name none, the language of the Jellyfin audio stream the transcode
    /// carries (Sodalite#87).
    var heardAudioLanguage: String? {
        if let language = player.audioTracks.first(where: { $0.id == player.activeAudioTrackIndex })?.language {
            return language
        }
        guard activePlayMethod == .transcode else { return nil }
        return Self.transcodeAudioLanguage(requestedAudioTrack: activePlaybackSource?.requestedAudioTrack,
                                           streams: activeVersion?.tracks)
    }

    /// The language of the audio stream a transcode carries (`servedAudioStreamIndex`).
    static func transcodeAudioLanguage(requestedAudioTrack: Int?, streams: [MediaTrack]?) -> String? {
        guard let index = servedAudioStreamIndex(requestedAudioTrack: requestedAudioTrack, streams: streams) else { return nil }
        return streams?.first { $0.kind == .audio && $0.index == index }?.language
    }

    /// The Jellyfin audio stream a transcode carries. That is the one the server named, else the one
    /// Jellyfin encodes without an index, its default-flagged stream or the first. The menu, the language being
    /// heard and the start pick all read this one rule (Sodalite#253).
    static func servedAudioStreamIndex(requestedAudioTrack: Int?, streams: [MediaTrack]?) -> Int? {
        if let requestedAudioTrack { return requestedAudioTrack }
        let audio = TrackSelectionMatcher.jellyfinAudioStreams(streams)
        return (audio.first { $0.isDefault == true } ?? audio.first)?.index
    }

    /// The audio a transcode should start with when nobody named one for this load (Sodalite#253). The
    /// engine picks the remembered track or the preferred language itself on direct play; a transcode
    /// carries only what PlaybackInfo named, so the same choice has to be made before the load. nil
    /// keeps the server's pick: nothing to apply, or the server already plays that language.
    static func transcodeStartAudioIndex(entry: TrackMemoryEntry?, preferredLanguage: String?,
                                         source: OfferedSource) -> Int? {
        let streams = source.tracks ?? []
        let audio = TrackSelectionMatcher.jellyfinAudioStreams(streams)
        guard audio.count > 1 else { return nil }
        let served = servedAudioStreamIndex(requestedAudioTrack: source.requestedAudioTrack, streams: streams)
        let wanted: Int?
        if let remembered = TrackSelectionMatcher.rememberedJellyfinAudioIndex(entry: entry, mediaStreams: streams) {
            wanted = remembered
        } else if let preferredLanguage {
            let speaks = { (stream: MediaTrack) in languagesMatch(stream.language, preferredLanguage) }
            if let served, audio.first(where: { $0.index == served }).map(speaks) == true { return nil }
            wanted = (audio.first { $0.isDefault == true && speaks($0) } ?? audio.first(where: speaks))?.index
        } else {
            wanted = nil
        }
        return wanted == served ? nil : wanted
    }

    /// The Jellyfin audio stream behind an engine audio track, matched by language, then channels,
    /// then codec. Engine ids are not Jellyfin indexes (on an HLS transcode they are renumbered), so
    /// the match goes by what the stream is. nil when the language is unknown or not in the source.
    static func jellyfinAudioStreamIndex(language: String?, channels: Int?, codec: String?,
                                         in streams: [MediaTrack]?) -> Int? {
        guard let language = language?.lowercased(), let streams else { return nil }
        let candidates = streams.filter {
            $0.kind == .audio && $0.isExternal != true && $0.language?.lowercased() == language
        }
        guard candidates.count > 1 else { return candidates.first?.index }
        let byChannels = candidates.filter { $0.channels == channels }
        let pool = byChannels.isEmpty ? candidates : byChannels
        return (pool.first { $0.codec?.lowercased() == codec?.lowercased() } ?? pool.first)?.index
    }

    /// The part of the picture Fill makes cover the screen (Sodalite#118) or Fit fits into it
    /// (Sodalite#271), nil for Original and while
    /// the picture is not on this screen (PiP window, external display, AirPlay).
    var effectivePictureArea: CGRect? {
        guard !pictureZoomSuppressed else { return nil }
        let size = videoSize
        let aspect = size.width > 0 && size.height > 0 ? Double(size.width / size.height) : 16.0 / 9.0
        return activePictureChoice.area(presentationAspect: aspect,
                                        detected: detectedPictureArea ?? provisionalPictureArea)
    }

    /// Apply the picture choice to whichever layer is on screen: the engine zooms its own layers
    /// (software path, the Mac's surface) and `onPictureGeometryChanged` lets the host zoom AVKit's
    /// layer, which renders the native path and which the engine never reaches. Fill is always
    /// aspect-fit plus a zoom; with the full frame as area that is exactly the old aspect fill.
    func applyPictureMode(animated: Bool = false) {
        player.videoGravity = .resizeAspect
        let area = effectivePictureArea
        player.setFillPictureArea(area, scaling: activePictureChoice.scaling, animated: animated)
        onPictureGeometryChanged?(area, animated)
    }

    /// Fired by `applyPictureMode`; PlayerHostController zooms AVKit's own layer with it.
    var onPictureGeometryChanged: ((CGRect?, Bool) -> Void)?

    /// Fired after every primary-subtitle selection (including "off"). Sodalite#98: the external-display
    /// subtitle window gates on a selection being active, so turning subtitles on mid-playback has to
    /// re-evaluate that decision; without this it only re-ran on route or serving-state changes.
    var onSubtitleSelectionChanged: (() -> Void)?

    /// In-player picker change; mutates session-local `pictureMode` / `fillRatio` and pushes to the
    /// engine. Not persisted.
    func selectPictureChoice(_ choice: PictureChoice) {
        pictureMode = choice.pictureMode
        if case .fill(let ratio) = choice { fillRatio = ratio }
        applyPictureMode(animated: true)
        startPictureAreaScanIfNeeded()
    }

    var activePictureChoice: PictureChoice {
        switch pictureMode {
        case .original: return .original
        case .fit: return .fit
        case .fill: return .fill(fillRatio)
        }
    }

    func isPictureChoiceEnabled(_ choice: PictureChoice) -> Bool {
        PictureChoice.isEnabled(choice, presentationSize: videoSize, surface: pictureSurfaceSize,
                                detected: detectedPictureArea, scanState: pictureAreaScanState)
    }

    func pictureChoiceTitle(_ choice: PictureChoice) -> String {
        switch choice {
        case .original:
            return String(localized: String.LocalizationValue(PlaybackPreferences.PictureMode.original.titleKey))
        case .fit:
            return PictureChoice.fitTitle(
                fit: String(localized: String.LocalizationValue(PlaybackPreferences.PictureMode.fit.titleKey)),
                detected: detectedPictureArea)
        case .fill:
            return choice.fillTitle(
                fill: String(localized: String.LocalizationValue(PlaybackPreferences.PictureMode.fill.titleKey)),
                auto: String(localized: "player.picture.auto"),
                detected: detectedPictureArea)
        }
    }

    /// The next enabled row from `index` in `offset`'s direction, or `index` when there is none.
    func pictureHighlight(from index: Int, moving offset: Int) -> Int {
        let rows = PictureChoice.all
        var i = index
        while true {
            let next = i + (offset < 0 ? -1 : 1)
            guard rows.indices.contains(next) else { return index }
            if isPictureChoiceEnabled(rows[next]) { return next }
            i = next
        }
    }

    /// One tick of the engine clock, in item seconds. A Silo remux started mid-file is item time too:
    /// the load hands the engine its origin (`loadTimelineOrigin`), so the bar, the labels, the
    /// next-episode window and every report read the clock as it comes.
    func applyClockTick(time: Double) {
        self.playbackTime = time
        self.closeSkipBackSubtitlesIfReached(time: time)
        // Backstop for the volume KVO, which needs an active audio session to fire and the
        // native path deliberately does not activate one. A float read per tick, and only
        // while the window is open.
        if self.systemCaptionWindow != nil, let volume = Self.systemOutputVolume {
            self.closeSystemCaptionWindowIfAudible(volume: volume)
        }
        // Intro/outro/recap markers are absolute source-timeline values; currentTime is the AVPlayer
        // clock (source - playlistShiftSeconds on native HLS), so compare against sourceTime.
        self.updateSkipSegmentVisibility(time: self.itemSourceTime)
        self.updateOutroAutoSkip(time: self.itemSourceTime)
        let dur = self.effectiveDuration
        let remaining = dur - time

        // Detect backward movement (scrub-back) and reset the next-episode overlay; > 1s tolerates
        // AVPlayer jitter. The forward-trigger below re-fires naturally on the next tick.
        let movedBackward = time + 1.0 < self.lastPlaybackTimeForNextEpisode
        self.lastPlaybackTimeForNextEpisode = time
        if movedBackward, self.showNextEpisodeOverlay {
            self.resetNextEpisodeOverlayState()
        }

        // outro.startSeconds is an absolute source-timeline marker, so the window reads
        // sourceTime; `remaining` is on the AVPlayer clock.
        let insideEndWindow = NextEpisodePolicy.isInsideTriggerWindow(
            outroStartSeconds: self.outroSegment?.startSeconds,
            sourceTime: self.itemSourceTime,
            remainingSeconds: remaining
        )
        // A dismissed overlay is cancelled for THIS pass through the end window, not for the
        // session: scrubbing back out of the window releases the latch, so playing forward
        // again re-shows the overlay and re-arms auto-advance. Without this the latch survived
        // until the next episode switch, i.e. never within the current one.
        if self.nextEpisodeCancelled, !insideEndWindow {
            self.nextEpisodeCancelled = false
        }
        // Same scope for the softer latch: the card comes back on the next pass through the
        // window, it just stays gone for this one.
        if self.nextEpisodeOverlayDismissed, !insideEndWindow {
            self.nextEpisodeOverlayDismissed = false
        }

        // AetherEngine#551: armed outside the overlay's own conditions on purpose. A viewer
        // who dismissed the card, or cancelled the countdown, can still press Play next, and
        // the warm is what makes that cheap.
        if dur > 0, remaining > 0 {
            self.warmSuccessorIfDue(remainingSeconds: remaining)
        }
        if self.nextEpisode != nil && !self.nextEpisodeCancelled && self.preferences.showNextEpisodeCard
            && !self.nextEpisodeOverlayDismissed && dur > 0 && remaining > 0 {
            // The card opens at the outro marker, or 30s from the end without one. WHERE the
            // countdown then sits is the user's call (Sodalite#133): anchored to the credits it
            // arms with the card and cuts whatever is left of them, anchored to the end it stays
            // unarmed, so the card sits ringless until the ring can reach zero on the last frame.
            if insideEndWindow, !self.showNextEpisodeOverlay {
                self.showNextEpisodeOverlay = true
            }
            if insideEndWindow, self.nextEpisodeTimer == nil, self.showNextEpisodeOverlay,
               let start = NextEpisodePolicy.countdownStart(
                anchor: NextEpisodePolicy.effectiveAnchor(
                    preferred: self.preferences.nextEpisodeCountdownAnchor,
                    hasOutroMarker: self.outroSegment != nil),
                lengthSeconds: self.preferences.nextEpisodeCountdownLength,
                remainingSeconds: remaining
               ) {
                self.startNextEpisodeCountdown(from: start)
            }
        }
        // Time labels track the live playhead even while scrubbing (playback keeps running); the
        // scrub target previews separately in the scrub bubble (`scrubTime`). Labels are second-
        // resolution, so only re-format/re-publish when the whole second changes (clock is 10 Hz).
        let whole = Int(max(0, time))
        if whole != self.lastDisplayedSecond {
            self.lastDisplayedSecond = whole
            self.currentTime = self.formatSeconds(time)
            let rem = dur - time
            self.remainingTime = rem > 0 ? "-\(self.formatSeconds(rem))" : "-00:00"
            self.remainingSampledAt = Date()
            self.remainingSeconds = max(0, rem)
        }
        // The progress bar must NOT follow the live clock during a scrub (would fight scrubProgress).
        guard !self.isScrubbing else { return }
        // Live owns `progress` via the DVR baseline in observeLiveEdge (live duration is 0). Leave VOD untouched.
        if !self.isLiveSession {
            self.progress = dur > 0 ? Float(time / dur) : 0
        }
        // No preview frame is warmed at the playhead during playback: without server trickplay
        // every warm is a second decode beside the player, and on an A10X that decoder failed
        // the player's own frames (VT -12909, frozen picture, a 4K title ending early). The
        // first scrub frame comes from scrub-start prewarm() and update(fraction:).
    }

    /// The engine's source clock. It reads item time on every route, so this is `player.sourceTime`; the
    /// name stays because the marker, chapter and credits readers ask for item time by it.
    var itemSourceTime: Double { player.sourceTime }

    /// The origin a load hands the engine: the item second a stream that starts mid-file shows first.
    /// nil for a stream that is the whole file, and for one that grows from zero.
    nonisolated static func loadTimelineOrigin(_ timeline: StreamTimeline?) -> Double? {
        guard let seconds = timeline?.origin.inSeconds, seconds > 0 else { return nil }
        return seconds
    }

    /// Every VOD seek, in item seconds. A target before a remux's start, or past what a growing one has
    /// produced, opens a new stream at the target, which is what Silo's protocol has a player do
    /// without a reanchor replan.
    func seekItem(to target: Double, exact: Bool = false) async {
        guard let timeline = streamTimeline else {
            await player.seek(to: target, exact: exact)
            return
        }
        switch timeline.plan(seekTo: target, producedSeconds: player.duration) {
        case .seek(let item):
            await player.seek(to: item, exact: exact)
        case .reopen(let item):
            reopenStream(atItemSeconds: item)
        }
    }

    /// The engine is shared by every player, so only the one playing a stream with an origin answers.
    func handleTimelineGapSeek(_ target: Double) {
        guard streamTimeline != nil, !isTearingDown else { return }
        reopenStream(atItemSeconds: target)
    }

    /// A new server session at `item` seconds: the target is outside the stream that plays, asked for
    /// by a seek here or reported by the engine (`timelineGapSeek`, a scrub in Control Center).
    func reopenStream(atItemSeconds item: Double) {
        // A target of zero is a restart; the reopen would otherwise fall back to the resume point.
        if item <= 0 { startFromBeginning = true }
        resumeOverrideSeconds = item
        reopenServerSession(log: "[Seek] \(String(format: "%.1f", item))s is outside the stream", quality: nil,
                            audioStreamIndex: playingJellyfinAudioStreamIndex)
    }

    /// AVKit's and the remote's skip by a fixed interval, through the item-time seek, so a skip past a
    /// remux's start or past what it has produced reopens like any other seek.
    func seekRelative(by seconds: Double) async {
        guard !isLiveSession else {
            await player.seek(to: max(0, player.currentTime + seconds))
            return
        }
        await seekItem(to: max(0, playbackTime + seconds))
    }

    /// Seek to a chapter start. Index is into the sorted `chapters`; out-of-range no-ops.
    func selectChapter(at index: Int) {
        guard chapters.indices.contains(index) else { return }
        let target = chapters[index].start.inSeconds
        Task { [weak self] in await self?.seekItem(to: target, exact: true) }
    }

    /// Jump to the start of the current item and play. Live is excluded: tvOS renders LiveTransportBar
    /// there and the iOS icon row hides the button, this guard is the second line of defence.
    func restartFromBeginning() {
        // A pre-roll is not the movie: its restart would reset the movie's resume point (Sodalite#244).
        guard !isLiveSession, !isPlayingPreroll else { return }
        // The session's resume point is 0 from here on. `currentPosition` falls back to it while the
        // clock reads 0, and a Back during the restart's rebuffer must not store the old one (audit PCORE-205).
        resumePosition = .zero
        playbackTime = 0
        Task { [weak self] in
            await self?.seekItem(to: 0)
            guard let self else { return }
            if !isPlaying { player.play() }
            // Move Jellyfin's resume point to 0 now: closing the player right after the restart
            // would otherwise restore the pre-restart position on the next open.
            progressReportOnDemandTask?.cancel()
            progressReportOnDemandTask = Task { @MainActor [weak self] in
                await self?.reportProgress(allowsZero: true)
            }
            scheduleControlsHide()
        }
    }

    func selectAudioTrack(id: Int, userInitiated: Bool = false) {
        if servesOneAudioPerTranscode {
            selectTranscodeAudio(streamIndex: id, userInitiated: userInitiated)
            return
        }
        let action = LiveAudioSwitch.action(requestedIndex: id,
                                            activeIndex: activeAudioIndex,
                                            isLive: isLiveSession,
                                            retuneInFlight: liveRetuneInFlight)
        guard action != .ignore else { return }
        if userInitiated, let key = memoryScopeKey,
           let track = player.audioTracks.first(where: { $0.id == id }) {
            trackMemory?.recordAudio(TrackSelectionMatcher.audioSignature(track), for: key)
        }
        if case .retune(let streamIndex) = action {
            switchLiveAudioTrack(streamIndex: streamIndex)
            return
        }
        // No optimistic `activeAudioIndex = id`: the $activeAudioTrackIndex sink updates the picker once
        // the engine settles, else it claims the switch happened while the pipeline is still mid-reload.
        markRebuildKeepsPicture()
        player.selectAudioTrack(index: id)
        // Re-run auto-subtitle resolution so a manual mid-playback language switch behaves like load-time
        // (else DE → EN kept subs off even though autoSubtitleForForeignAudio would have turned them on).
        let language = player.audioTracks.first(where: { $0.id == id })?.language
        applyPreferredSubtitle(forAudioLanguage: language)
        // The forced fallback is language-bound; re-resolve it for the new audio (a no-op when a
        // subtitle is actively selected). The engine hasn't settled the switch yet, so resolve
        // against the REQUESTED track's language, not activeAudioTrackIndex.
        applyForcedSubtitleFallback(audioLanguageOverride: language)
    }

    /// Sodalite#253: the engine cannot switch a transcode's audio, the stream has only one. The pick
    /// reopens the transcode at the same rung and second with that Jellyfin index.
    private func selectTranscodeAudio(streamIndex: Int, userInitiated: Bool) {
        guard streamIndex != activeAudioIndex,
              let stream = TrackSelectionMatcher.jellyfinAudioStreams(activeVersion?.tracks)
                .first(where: { $0.index == streamIndex }) else { return }
        if userInitiated, let key = memoryScopeKey {
            trackMemory?.recordAudio(TrackSelectionMatcher.audioSignature(stream, in: sourceMediaStreams), for: key)
        }
        reopenServerSession(
            log: "[Audio] transcode audio \(activeAudioIndex.map(String.init) ?? "?") -> \(streamIndex)",
            quality: nil, audioStreamIndex: streamIndex, reappliesSubtitleRule: true)
        // The reopen disarmed the sink that would say so, and a second press of the same track while
        // it loads must not reopen again.
        activeAudioIndex = streamIndex
    }

    /// Dedupes subtitle streams: one EMBEDDED track per (language, codec), but descriptor variants
    /// (SDH/Forced/commentary) keep their own slot. EXTERNAL subs (sidecars, downloads) are never
    /// collapsed (each is a distinct user-curated file). Shared by initial load + post-download refetch.
    static func dedupedSubtitleStreams(from mediaStreams: [MediaTrack]?) -> [MediaTrack] {
        let allSubStreams = mediaStreams?.filter { $0.kind == .subtitle } ?? []
        var seen = Set<String>()
        return allSubStreams.filter { stream in
            if stream.isExternal == true { return true }
            let lang = stream.language ?? "und"
            let hasDescriptor = stream.isForced == true
                || TrackDisplayFormatter.hasSubtitleDescriptor(stream.title)
            let codecKey = stream.codec?.lowercased() ?? ""
            let key = hasDescriptor
                ? "\(lang)_\(stream.title ?? "")_\(codecKey)"
                : "\(lang)_\(codecKey)"
            if seen.contains(key) { return false }
            seen.insert(key)
            return true
        }
    }

    /// The name the engine gives a sidecar's native rendition (AVKit's menu in PiP and AirPlay). Only
    /// the stream's own title: the engine falls back to the language, and Jellyfin's DisplayTitle
    /// ("English - SRT - External") would land in that menu verbatim. Without a language the
    /// DisplayTitle still says more than the engine's "Subtitle 2".
    static func sidecarName(_ stream: MediaTrack) -> String? {
        stream.title ?? (stream.language == nil ? stream.displayTitle : nil)
    }

    /// AE#88: external Jellyfin subtitle streams as engine load declarations plus the
    /// streamIndex -> engine-track-id map. Engine guarantee: LoadOptions.externalSubtitles[i]
    /// gets id externalSubtitleTrackIDBase + i.
    static func externalSubtitleDescriptors(
        streams: [MediaTrack],
        playMethod: PlayMethod?,
        urlBuilder: (MediaTrack) -> URL?
    ) -> (descriptors: [ExternalSubtitleTrack], mapping: [Int: Int]) {
        var descriptors: [ExternalSubtitleTrack] = []
        var mapping: [Int: Int] = [:]
        for stream in streams where servedAsSidecar(stream, playMethod: playMethod) {
            guard let url = urlBuilder(stream) else { continue }
            mapping[stream.index] = AetherEngine.externalSubtitleTrackIDBase + descriptors.count
            descriptors.append(ExternalSubtitleTrack(
                url: url,
                name: Self.sidecarName(stream),
                language: stream.language,
                isForced: stream.isForced == true,
                isHearingImpaired: stream.isHearingImpaired == true,
                formatHint: sidecarFormatHint(stream)))
        }
        return (descriptors, mapping)
    }

    /// Resolves which subtitle to surface for the active audio language:
    /// 1. Explicit `preferredSubtitleLanguage` always wins. Its fallback language takes over when the
    ///    preferred language has no full track (only forced or signs, or none at all), see
    ///    `SkipBackSubtitleWindow.bestTrack`. Neither found means nothing changes, rule 2 included.
    /// 2. Else if `autoSubtitleForForeignAudio` and audio isn't the preferred language, surface subs
    ///    in the preferred audio language (the "Netflix convention").
    /// 3. No match → leave the current selection alone (may be a manual user pick).
    ///
    /// Live has one exception, on the first rule only: a broadcast subtitle stream routinely states
    /// no language, so a configured language matches nothing on the channels that do carry subtitles.
    /// An unlabelled track is then taken to be the broadcast's own, the same reading the temporary
    /// windows use. It stays tied to the explicit setting, i.e. to someone having asked for subtitles
    /// in the first place: rule 2 fires on foreign audio, which an untagged track cannot establish,
    /// and switching subtitles on for a viewer who configured nothing would be an answer to a
    /// question nobody asked.
    func applyPreferredSubtitle(forAudioLanguage audioLanguage: String?) {
        if let explicit = preferences.preferredSubtitleLanguage {
            let preferredMatch = bestSubtitleMatch(forLanguage: explicit)
            LogTap.shared.note(SubtitleAutoPickLog.ruleLine(.preferredLanguage(explicit, picked: preferredMatch)))
            // On live an untagged track is read as the broadcast's own, which the viewer asked for
            // first, so it goes ahead of the fallback there.
            if isLiveSession, preferredMatch == nil,
               let unlabelled = SkipBackSubtitleWindow.bestUnlabelledSubtitle(streams: subtitleStreams) {
                LogTap.shared.note(
                    "[LiveSubs] no track in \(explicit), taking unlabelled stream \(unlabelled)")
                selectSubtitleTrack(id: unlabelled)
                return
            }
            let pick = SkipBackSubtitleWindow.bestTrack(
                streams: subtitleStreams, languages: preferences.subtitleLanguageOrder)
            if let fallback = preferences.activeFallbackSubtitleLanguage, pick?.language != explicit {
                LogTap.shared.note(SubtitleAutoPickLog.ruleLine(.fallbackLanguage(fallback, picked: pick?.track)))
            }
            if let pick { selectSubtitleTrack(id: pick.track.index) }
            return
        }
        guard preferences.autoSubtitleForForeignAudio else {
            LogTap.shared.note(SubtitleAutoPickLog.ruleLine(.foreignRuleOff))
            return
        }
        guard let preferredAudio = effectivePreferredAudioLanguage() else {
            LogTap.shared.note(SubtitleAutoPickLog.ruleLine(.noPreferredAudio))
            return
        }
        guard let audioLanguage,
              Self.audioCountsAsForeign(audioLanguage: audioLanguage, preferredAudio: preferredAudio) else {
            let heard = Self.isLanguageUnknown(audioLanguage) ? nil : audioLanguage
            LogTap.shared.note(SubtitleAutoPickLog.ruleLine(.audioNotForeign(audio: heard, preferred: preferredAudio)))
            return
        }
        let match = bestSubtitleMatch(forLanguage: preferredAudio)
        LogTap.shared.note(SubtitleAutoPickLog.ruleLine(
            .foreignAudio(audio: audioLanguage, preferred: preferredAudio, picked: match)))
        if let match {
            selectSubtitleTrack(id: match.index)
        }
    }

    /// nil when the memory is disabled or unavailable, which turns every read and write
    /// below into a no-op without a second flag to check.
    var memoryScopeKey: String? {
        guard preferences.rememberTrackSelections, trackMemory != nil, !isLiveSession else { return nil }
        return TrackSelectionMemory.scopeKey(userID: userID, itemID: item.id, seriesID: item.seriesId)
    }

    /// Sodalite#46: a remembered pick for this movie or series beats both
    /// `preferredSubtitleLanguage` and `autoSubtitleForForeignAudio`; anything the memory
    /// cannot resolve falls through to that automatic resolution unchanged. VOD only, the
    /// live path keeps calling `applyPreferredSubtitle` directly.
    /// The viewer's picks from before a same-item reload. The audio track already came back through
    /// the reload's AudioStreamIndex.
    func applySessionCarry(_ carry: SessionCarry) {
        selectSubtitleTrack(id: carriedSubtitleIndex(carry.subtitleStreamIndex))
        if let secondary = carriedSubtitleIndex(carry.secondarySubtitleStreamIndex) {
            selectSecondarySubtitleTrack(id: secondary)
        }
        if carry.reappliesSubtitleRule { applyPreferredSubtitle(forAudioLanguage: heardAudioLanguage) }
        activeSpeedIndex = carry.speedIndex
        if let rate = Self.rateToRestore(speedIndex: carry.speedIndex) { player.setRate(rate) }
        lowerSpeedToLimit()
    }

    /// A track only the engine listed exists only while the engine's table is the menu: a quality
    /// switch into a transcode has no such track, and Jellyfin would be asked for an index it never gave.
    private func carriedSubtitleIndex(_ index: Int?) -> Int? {
        guard let index, EngineSubtitleInventory.engineTrackID(forMenuIndex: index) != nil else { return index }
        return subtitleStreams.contains { $0.index == index } ? index : nil
    }

    /// The audio a same-item reload carries, as the engine id of this file's track: a pick made in the
    /// player (or under a transcode, Sodalite#253) comes back on the first frame of a direct play, track
    /// memory on or off. nil when the played source has no such audio stream.
    private func carriedAudioEngineID() -> Int? {
        guard let index = pendingSessionCarry?.audioStreamIndex,
              TrackSelectionMatcher.jellyfinAudioStreams(sourceMediaStreams).contains(where: { $0.index == index })
        else { return nil }
        return Self.embeddedEngineTrackID(forJellyfinIndex: index, in: sourceMediaStreams)
    }

    /// The remembered entry, with the detail page's pick laid over it while that pick is pending.
    private func initialTrackEntry() -> TrackMemoryEntry? {
        let remembered = memoryScopeKey.flatMap { trackMemory?.entry(for: $0) }
        return pendingLaunchTrackPick.map { $0.overriding(remembered) } ?? remembered
    }

    /// The source the page's pick indices may be read against. A download keeps its own numbering
    /// when it was transcoded, so a local session reads none of them and matches by signature.
    private var launchPickSourceID: String? { isLocalSession ? nil : mediaSourceID }

    func resolveInitialTracks(audioLanguage: String?) {
        let pick = pendingLaunchTrackPick
        var plan = TrackSelectionMatcher.plan(
            entry: initialTrackEntry(),
            subtitleStreams: subtitleStreams,
            audioTracks: player.audioTracks
        )
        if let pick {
            plan = pick.pinning(plan, playedSourceID: launchPickSourceID,
                                isDirectPlay: subtitlePlayMethod == .directPlay,
                                mediaStreams: sourceMediaStreams, subtitleStreams: subtitleStreams,
                                engineAudioIDs: Set(player.audioTracks.map(\.id)))
        }

        // AetherEngine#919: with nothing remembered, the system's Audio Descriptions setting swaps the
        // engine's pick for the described track of the same language. A track picked on the page
        // stands as picked.
        let audioTrackID = plan.audioTrackID ?? (pick?.audio == nil && AudioDescriptionPreference.isPreferred
            ? TrackSelectionMatcher.describedAudio(
                for: player.audioTracks.first { $0.id == player.activeAudioTrackIndex },
                in: player.audioTracks)?.id
            : nil)

        // Raw engine select, not selectAudioTrack: the wrapper re-runs the automatic
        // subtitle resolution, which would overwrite the remembered subtitle below.
        if let audioTrackID, audioTrackID != player.activeAudioTrackIndex {
            markRebuildKeepsPicture()
            player.selectAudioTrack(index: audioTrackID)
        }

        let rememberedSource: SubtitleAutoPickLog.RememberedSource =
            pick?.subtitle != nil ? .detailPage : .trackMemory
        switch plan.subtitle {
        case .off:
            LogTap.shared.note(SubtitleAutoPickLog.rememberedLine(
                streamIndex: nil, streams: subtitleStreams, source: rememberedSource))
            selectSubtitleTrack(id: nil)
        case .select(let streamIndex):
            LogTap.shared.note(SubtitleAutoPickLog.rememberedLine(
                streamIndex: streamIndex, streams: subtitleStreams, source: rememberedSource))
            selectSubtitleTrack(id: streamIndex)
        case .fallThrough:
            applyPreferredSubtitle(forAudioLanguage: audioLanguage)
        }

        // Only what of the pick was found here is remembered; without a match the automatic choice
        // plays, and that is not the viewer's.
        if let pick {
            recordAppliedLaunchPick(
                audioTrack: plan.audioTrackID.flatMap { id in player.audioTracks.first { $0.id == id } },
                subtitle: pick.appliedSubtitle(plan, subtitleStreams: subtitleStreams))
        }
    }

    /// Disc parity: with subtitles OFF, silently feed a forced source into the overlay so forced
    /// captions (signs, foreign dialogue) still show, like a disc player would. Engine-silent by
    /// design: `activeSubtitleIndex` stays nil (picker keeps "Off"), reporting is untouched, only
    /// `activeSubtitleCodec` is set so a forced ASS track still gets its markup stripped. Re-run
    /// after every subtitle/audio resolution; a no-op when a subtitle is user-selected. Under a
    /// transcode only a track served as a sidecar can be fed (Sodalite#87); the played stream's own
    /// indices are renumbered there.
    private func applyForcedSubtitleFallback(audioLanguageOverride: String? = nil) {
        let previous = forcedSubtitleFallback
        guard activeSubtitleIndex == nil else {
            forcedSubtitleFallback = .none
            return
        }
        let audioLanguage = audioLanguageOverride ?? heardAudioLanguage
        var mode = ForcedSubtitleFallback.resolve(
            streams: subtitleStreams,
            audioLanguage: audioLanguage,
            enabled: preferences.autoForcedSubtitles
        )

        if activePlayMethod == .transcode {
            switch mode {
            case .forcedTrack(let index):
                if let stream = subtitleStreams.first(where: { $0.index == index }),
                   Self.servedAsSidecar(stream, playMethod: subtitlePlayMethod) { break }
                mode = .none
            case .cueFilter:
                // Reads cues out of the played stream, which a transcode renumbers.
                mode = .none
            case .none:
                break
            }
        }

        switch mode {
        case .forcedTrack(let index):
            let stream = subtitleStreams.first(where: { $0.index == index })
            if let stream, Self.servedAsSidecar(stream, playMethod: subtitlePlayMethod) {
                if let engineID = engineTrackID(forExternalStream: stream, jellyfinIndex: index) {
                    player.selectSubtitleTrack(index: engineID)
                } else {
                    mode = .none
                }
            } else {
                player.selectSubtitleTrack(index: embeddedEngineTrackID(index))
            }
            activeSubtitleCodec = stream?.codec?.lowercased()
        case .cueFilter(let index):
            player.selectSubtitleTrack(index: embeddedEngineTrackID(index))
            activeSubtitleCodec = subtitleStreams.first(where: { $0.index == index })?.codec?.lowercased()
        case .none:
            if previous != .none {
                player.clearSubtitle()
                subtitleCues = []
                activeSubtitleCodec = nil
            }
        }
        forcedSubtitleFallback = mode
        if mode != previous {
            LogTap.shared.note(SubtitleAutoPickLog.forcedFallbackLine(
                mode, streams: subtitleStreams, audioLanguage: audioLanguage))
        }
    }

    /// #32 / #34: toggle the native subtitle rendition's VISIBILITY via textStyleRules instead of deselecting it.
    /// A deselect detaches AVKit's legible renderer and it does NOT re-attach on a later entry after a
    /// seek/producer-restart (device-confirmed). Keeping the rendition selected + rendering (transparent in
    /// fullscreen, where the on-frame overlay draws instead) keeps the renderer continuously attached, so it
    /// survives fullscreen<->PiP/external and seeks. `nil` = default AVKit legible styling (visible).
    ///
    /// Sodalite#65: the invisible rule was incomplete. Foreground and CharacterBackground only cover the
    /// glyphs and the fill behind them; the box AROUND them is `kCMTextMarkupAttribute_BackgroundColorARGB`
    /// ("the color applies to the geometry (e.g., a box) containing the text", CMTextMarkup.h), and it was
    /// left at the renderer's default. When iOS turned captions on by itself (automatic captions on mute)
    /// the result was an empty grey box over the frame: invisible text inside a box nobody had styled.
    func setNativeSubtitleRenditionVisible(_ visible: Bool) {
        guard let item = player.currentAVPlayer?.currentItem else { return }
        if Self.renditionShowsText(requested: visible, route: player.videoRoute) {
            item.textStyleRules = nil
        } else if let transparent = AVTextStyleRule(textMarkupAttributes: [
            kCMTextMarkupAttribute_ForegroundColorARGB as String: [0.0, 0.0, 0.0, 0.0],
            kCMTextMarkupAttribute_BackgroundColorARGB as String: [0.0, 0.0, 0.0, 0.0],
            kCMTextMarkupAttribute_CharacterBackgroundColorARGB as String: [0.0, 0.0, 0.0, 0.0]
        ]) {
            item.textStyleRules = [transparent]
        }
    }

    /// Whether the native rendition's text is drawn. On the remote-HLS bypass it always is: the engine
    /// hands subtitles to AVPlayer as injected renditions there and publishes no cues for an overlay
    /// (AE#316), so an invisible style left an empty caption box and no text (Sodalite#87).
    static func renditionShowsText(requested: Bool, route: VideoRoute) -> Bool {
        requested || route == .remoteBypass
    }

    /// #32: true once the native rendition has been selected this session. The select (deselect/reselect dance)
    /// must run ONCE to attach the renderer; re-running it on a later entry would detach it and not re-attach
    /// after a seek. Reset when the item is rebuilt (load) or the user changes subtitle.
    ///
    /// AE#227: also gates the on-frame overlay. While the rendition renders (PiP, AirPlay, external display),
    /// AVKit draws the same lines, and this device drew them a second time underneath: the sending iPhone
    /// showed subtitles over its AirPlay placeholder, and returning from the route double-drew them for a
    /// moment. The engine's own host guidance is to hide the overlay for exactly this window.
    private(set) var nativeSubtitleRenderingActive = false

    /// Video left the app's view hierarchy (a PiP window, an AirPlay receiver, or a wired external display):
    /// select the native rendition matching the user's active subtitle so AVKit renders it itself, and make it
    /// visible (default styling).
    func enterNativeSubtitleRendering() {
        setNativeSubtitleRenditionVisible(true)
        player.setNativeSubtitleRendering(true)
        nativeSubtitleRenderingActive = true
    }

    /// Video returned to fullscreen inside the app: deselect the native rendition so it does not render; the
    /// on-frame overlay owns subtitles again.
    func exitNativeSubtitleRendering() {
        player.setNativeSubtitleRendering(false)
        nativeSubtitleRenderingActive = false
    }

    /// Sodalite#156: set by `selectSubtitleTrack` when a user pick has to reach a receiver, consumed
    /// once the engine select has landed. A flag rather than an inline call because the rebuild has to
    /// follow the selection, not race it: the reload reads the session's own active track to decide
    /// what the rebuilt item carries.
    private var subtitleReloadForReceiver = false

    /// Rebuild the session so the picked rendition is selected at MOUNT, the one arrangement measured
    /// to render on a receiver. No-op unless `selectSubtitleTrack` asked for it.
    private func rebuildForReceiverSubtitleIfNeeded() {
        guard subtitleReloadForReceiver else { return }
        subtitleReloadForReceiver = false
        LogTap.shared.note("[Subtitles] #156 rebuilding the session so the pick is selected at mount")
        Task { [player] in try? await player.reloadAtCurrentPosition() }
    }

    /// Drop the native rendering selection state so the next entry re-selects (item rebuilt, or subtitle changed).
    func resetNativeSubtitleRenderingState() {
        nativeSubtitleRenderingActive = false
    }

    /// Picks the most useful subtitle in a language for following dialog: full > SDH/CC > forced;
    /// signs/songs/commentary excluded. `min(by:)` is stable so ties keep source order.
    private func bestSubtitleMatch(forLanguage language: String) -> MediaTrack? {
        let candidates = subtitleStreams.filter {
            Self.languagesMatch($0.language, language)
        }
        guard !candidates.isEmpty else { return nil }
        return candidates.min(by: {
            Self.subtitleAutoPickRank($0) < Self.subtitleAutoPickRank($1)
        })
    }

    /// Lower rank wins (see `bestSubtitleMatch`). `descriptorRank * 2 + bitmapPenalty` keeps the
    /// descriptor axis (full > SDH > forced > signs/songs) dominant, codec (text < bitmap) a tiebreaker:
    /// full bitmap beats forced text (coverage > styling), full text beats full bitmap (user styling
    /// only applies to text cues).
    static func subtitleAutoPickRank(_ stream: MediaTrack) -> Int {
        let title = stream.title?.lowercased() ?? ""
        let descriptorRank: Int = {
            let isSpecialPurpose = TrackDisplayFormatter.title(
                title, hasAnyWordOf: ["signs", "songs", "music", "musik", "commentary"])
            if isSpecialPurpose { return 3 }
            let isForced = stream.isForced == true || title.contains("forced")
            if isForced { return 2 }
            let isSDH = TrackDisplayFormatter.title(title, hasAnyWordOf: ["sdh", "cc", "hearing"])
            if isSDH { return 1 }
            return 0
        }()
        return descriptorRank * 2 + (isBitmapSubtitle(stream) ? 1 : 0)
    }

    /// Effective preferred audio language for foreign-audio detection. Settings' "Auto" stores nil; we
    /// substitute the device's primary language code so "Auto" still gives auto-subs (else the guard
    /// has nothing to compare against).
    // Not private: the +Live extension (separate file) reads it to seed LoadOptions.preferredAudioLanguages.
    func effectivePreferredAudioLanguage() -> String? {
        if let explicit = preferences.preferredAudioLanguage {
            return explicit
        }
        return Locale.current.language.languageCode?.identifier
    }

    /// Whether the audio should count as foreign for the automatic-subtitle rule.
    ///
    /// Unknown is NOT foreign. `languagesMatch` answers false for a missing tag, so an untagged track
    /// satisfied "the audio is not in your language" and pulled subtitles up on any stream that
    /// carries no language at all. Live HLS audio renditions never carry one, so every channel came up
    /// with subtitles on for a viewer who had merely left everything on automatic.
    static func audioCountsAsForeign(audioLanguage: String?, preferredAudio: String?) -> Bool {
        guard let preferredAudio,
              let audioLanguage,
              !audioLanguage.isEmpty,
              audioLanguage.lowercased() != "und"
        else { return false }
        return !languagesMatch(audioLanguage, preferredAudio)
    }

    /// Loose language-tag comparison so settings ("ger"), container metadata ("deu"), and BCP-47 ("de")
    /// line up; without it auto-subtitles silently failed when codes differed in format.
    /// Whether a track states no language at all: nil, empty, or `und`, the ISO code for undetermined
    /// (the container saying it does not know). Broadcasters tag live streams that way routinely, so
    /// the answer decides real behaviour rather than only a label. One description, because three
    /// call sites had grown their own identical copy of it.
    static func isLanguageUnknown(_ language: String?) -> Bool {
        guard let language, !language.isEmpty else { return true }
        return language.lowercased() == "und"
    }

    static func languagesMatch(_ a: String?, _ b: String?) -> Bool {
        guard let a = a?.lowercased(), let b = b?.lowercased() else { return false }
        if a == b { return true }
        return languageSynonyms.contains { $0.contains(a) && $0.contains(b) }
    }

    /// ISO 639-1 / 639-2/T / 639-2/B equivalence classes; anything outside falls back to strict equality.
    private static let languageSynonyms: [Set<String>] = [
        ["de", "deu", "ger"], ["en", "eng"], ["fr", "fra", "fre"],
        ["es", "spa"], ["it", "ita"], ["ja", "jpn"], ["ko", "kor"],
        ["zh", "zho", "chi"], ["pt", "por"], ["ru", "rus"],
        ["nl", "nld", "dut"], ["sv", "swe"], ["da", "dan"],
        ["no", "nor"], ["nb", "nob"], ["nn", "nno"],
        ["fi", "fin"], ["pl", "pol"], ["cs", "ces", "cze"],
        ["hu", "hun"], ["tr", "tur"], ["el", "ell", "gre"],
        ["ar", "ara"], ["he", "heb"], ["hi", "hin"], ["id", "ind"],
        ["th", "tha"], ["vi", "vie"], ["uk", "ukr"], ["ro", "ron", "rum"],
        ["sk", "slk", "slo"], ["hr", "hrv"], ["bg", "bul"],
        ["sr", "srp"], ["pt-br", "por"], ["pt-pt", "por"],
    ]

    // MARK: - Segment Skip

    /// Resolves the currently skippable segment from the playback-time sink so the UI shows or hides
    /// the skip pill, and fires the opt-in auto-skips.
    func updateSkipSegmentVisibility(time: Double) {
        let resolved = SkipSegmentResolver.active(
            intro: introSegment, recap: recapSegment, commercials: commercialSegments, time: time
        )

        // Skip-lockout: a stale pre-seek tick still inside the segment we just skipped must not revive
        // the pill. A different segment falls through, so a recap chains into its intro at once.
        if let locked = didSkipCurrentSegment, resolved == locked {
            if activeSkipSegment != nil { setActiveSkipSegment(nil) }
            return
        }

        // Auto-skip on the first tick inside the segment (opt-in), guarded to fire once per segment.
        if let resolved, shouldAutoSkip(resolved) {
            markAutoSkipped(resolved)
            skip(resolved)
            return
        }

        if resolved != activeSkipSegment {
            setActiveSkipSegment(resolved)
        }
    }

    private func shouldAutoSkip(_ segment: ActiveSkipSegment) -> Bool {
        switch segment.kind {
        case .intro: preferences.autoSkipIntro && !didAutoSkipCurrentIntro
        case .recap: preferences.autoSkipRecap && !didAutoSkipCurrentRecap
        case .commercial: preferences.autoSkipCommercials && !autoSkippedCommercialStarts.contains(segment.startSeconds)
        case .preroll: false
        }
    }

    private func markAutoSkipped(_ segment: ActiveSkipSegment) {
        switch segment.kind {
        case .intro: didAutoSkipCurrentIntro = true
        case .recap: didAutoSkipCurrentRecap = true
        case .commercial: autoSkippedCommercialStarts.insert(segment.startSeconds)
        case .preroll: break
        }
    }

    /// Update the state and move focus off the skip button if it just vanished, else the user is stuck on it.
    func setActiveSkipSegment(_ newValue: ActiveSkipSegment?) {
        activeSkipSegment = newValue
        if newValue == nil && controlsFocus == .skipSegmentButton {
            // Read off the rendered order: the viewer may have hidden any fixed fallback (Sodalite#194).
            controlsFocus = Self.upLanding(in: transportFocusOrder) ?? .progressBar
        }
    }

    /// Jump past the segment currently on offer. Triggered by the skip button and the Select gate.
    func skipActiveSegment() {
        guard let segment = activeSkipSegment else { return }
        skip(segment)
    }

    private func skip(_ segment: ActiveSkipSegment) {
        // A pre-roll is its own file: skipping it ends it, there is nothing to seek to.
        if segment.kind == .preroll {
            skipCurrentPreroll()
            return
        }
        setActiveSkipSegment(nil)
        didSkipCurrentSegment = segment
        Task { [weak self] in
            // endSeconds is absolute source time; seek(to:) is source-PTS based and applies the clock shift itself. Exact,
            // because a keyframe landing on the AV1 software route would replay the intro tail or cut the first line.
            await self?.seekItem(to: segment.endSeconds, exact: true)
            // Clear the lockout after a 500ms settle (absorbs post-seek jitter) so a deliberate
            // backward scrub re-offers the pill; without it the lockout persists the whole episode.
            try? await Task.sleep(for: .milliseconds(500))
            if self?.didSkipCurrentSegment == segment { self?.didSkipCurrentSegment = nil }
        }
    }

    /// Outro auto-skip (no Skip Outro button), fires once per episode at the outro boundary:
    /// - autoSkipOutro + autoplayNextEpisode + next ready → jump straight to the next episode.
    /// - else → seek to outro.endSeconds and let the regular next-episode flow take over.
    func updateOutroAutoSkip(time: Double) {
        guard let seg = outroSegment,
              preferences.autoSkipOutro,
              !didAutoSkipCurrentOutro else { return }
        guard time >= seg.startSeconds else { return }
        didAutoSkipCurrentOutro = true

        if preferences.autoplayNextEpisode, nextEpisode != nil {
            Task { @MainActor [weak self] in
                await self?.playNextEpisode()
            }
        } else {
            Task { [weak self] in await self?.seekItem(to: seg.endSeconds, exact: true) }
        }
    }

    /// Fetch intro + outro + recap markers and commercial breaks once on startup. Safe if the server lacks the endpoint
    /// (empty struct, features stay off).
    func loadEpisodeSegments() async {
        let generation = sessionGeneration
        didAutoSkipCurrentIntro = false
        didAutoSkipCurrentRecap = false
        didAutoSkipCurrentOutro = false
        autoSkippedCommercialStarts = []
        didSkipCurrentSegment = nil
        do {
            let segments = try await playbackService.getEpisodeSegments(itemID: item.id)
            // A late answer for the episode the player just left (audit PCORE-206).
            guard generation == sessionGeneration else { return }
            introSegment = segments.intro
            outroSegment = NextEpisodePolicy.endCredits(segments.credits, runtime: item.runtime)
            if let marker = segments.credits, outroSegment == nil {
                LogTap.shared.note("[NextEp] outro marker at \(Int(marker.startSeconds))s ignored, too far from the end")
            }
            recapSegment = segments.recap
            commercialSegments = segments.commercials
        } catch {
            #if DEBUG
            print("[MediaSegments] Fetch failed: \(error)")
            #endif
            guard generation == sessionGeneration else { return }
            introSegment = nil
            outroSegment = nil
            recapSegment = nil
            commercialSegments = []
        }
    }

    /// Apply the playback speed at the given index in `speedOptions`.
    func selectSpeed(index: Int) {
        // Picked again while the session is rebuilt, the engine would take it down to 2x for good.
        if index == activeSpeedIndex, index > Self.highestSpeedIndex(upTo: player.maxSupportedRate) { return }
        let clamped = max(0, min(Self.highestSpeedIndex(upTo: player.maxSupportedRate), index))
        activeSpeedIndex = clamped
        player.setRate(Self.speedOptions[clamped])
    }

    /// `transient` marks the short-lived automatic windows (skip back, system captions), which
    /// never start or end a server burn.
    func selectSubtitleTrack(id: Int?, userInitiated: Bool = false, transient: Bool = false) {
        // The rebuild rides the same defer as the change hook so it runs on every exit of this
        // function, including the early ones, and always AFTER the engine select it depends on.
        defer { onSubtitleSelectionChanged?(); rebuildForReceiverSubtitleIfNeeded() }
        if handleBurnedSubtitlePick(id: id, userInitiated: userInitiated, transient: transient) { return }
        // Sodalite#156: while the picture is on a receiver, a pick is applied by REBUILDING the
        // session rather than by moving the selection under a running one.
        //
        // The measurement that decided this: the receiver fetched 22 populated .vtt segments after an
        // in-place re-select and drew an empty caption box anyway (device log 2026-09-20). Nothing was
        // served empty, no 404, and the cue times matched the windows their playlist declares, so the
        // delivery was correct and AVKit simply did not render it. The one arrangement that does work
        // on the device is the one where the selection already exists when the item mounts, which is
        // why starting AirPlay with subtitles on has always been fine. So put the pick into that
        // arrangement instead of fighting the other one, which #15, #32, #38, #65, #93, #170 and #227
        // have all already fought in their own way.
        //
        // The cost, stated rather than hidden: a subtitle change during AirPlay now costs a rebuild,
        // about a second. Fullscreen is untouched. Only a USER pick pays it, never the silent forced
        // fallback below, which fires on every subtitles-off and would otherwise make turning them off
        // cost a rebuild for nothing.
        if userInitiated, id != nil, externalPlaybackDestination != nil,
           id != activeSubtitleIndex, player.playbackBackend == .native {
            subtitleReloadForReceiver = true
        }
        // Sodalite#63 / #65: the user's own pick ends the temporary windows; their selection stands
        // and is never switched off behind their back.
        if userInitiated {
            skipBackSubtitleWindow = nil
            endSystemCaptionWindow(restoringSubtitles: false)
        }
        // #32: the active subtitle changed, so the native rendition selection is stale; re-select on the next
        // PiP/external-display entry (also hides any currently-shown native track so it can't linger from a
        // prior pick).
        resetNativeSubtitleRenderingState()
        setNativeSubtitleRenditionVisible(false)
        // Sodalite#46: only the user's own pick is remembered. Recording an automatic one
        // would bake it in and make later changes to the language settings ineffective.
        if userInitiated, let key = memoryScopeKey {
            // An id we cannot resolve to a stream records nothing: silently storing .off
            // there would remember the opposite of what the user picked.
            if let id {
                if let stream = subtitleStreams.first(where: { $0.index == id }) {
                    trackMemory?.recordSubtitle(.track(TrackSelectionMatcher.subtitleSignature(stream)), for: key)
                }
            } else {
                trackMemory?.recordSubtitle(.off, for: key)
            }
        }
        guard let id else {
            activeSubtitleIndex = nil
            activeSubtitleCodec = nil
            subtitleCues = []
            deactivateASSRendering()
            player.clearSubtitle()
            // "Off" is when disc-parity forced captions kick in: silently re-feed a forced source.
            applyForcedSubtitleFallback()
            return
        }
        // A user pick supersedes any silent forced fallback; the engine select below overrides it.
        forcedSubtitleFallback = .none
        activeSubtitleIndex = id
        // Drop the secondary if it equals the new primary (a track can't be both lines).
        if activeSecondarySubtitleIndex == id {
            selectSecondarySubtitleTrack(id: nil)
        }
        let stream = subtitleStreams.first(where: { $0.index == id })
        activeSubtitleCodec = stream?.codec?.lowercased()
        let isExternal = stream.map { Self.servedAsSidecar($0, playMethod: subtitlePlayMethod) } ?? false

        if isExternal {
            deactivateASSRendering()
            // AE#88: external streams are engine-registered tracks; the unified select lists them,
            // publishes activeSubtitleTrackIndex, and (load-declared) maps them into the native
            // rendition. Cues land on engine.subtitleCues and the mirror sink picks them up.
            if let stream, let engineID = engineTrackID(forExternalStream: stream, jellyfinIndex: id) {
                player.selectSubtitleTrack(index: engineID)
                subtitleCues = []
                // Styled ASS for external .ass/.ssa: wait for the async engine.sidecarASSHeader, then
                // activate the coordinator like the embedded path (AetherEngine#48).
                if (activeSubtitleCodec == "ass" || activeSubtitleCodec == "ssa"),
                   preferences.styledASSSubtitles {
                    activateSidecarASSWhenHeaderArrives()
                }
            } else {
                player.clearSubtitle()
                subtitleCues = []
            }
        } else if activePlayMethod != .transcode {
            // Embedded stream on direct play/stream: engine streams cues from the main demux loop (text
            // and bitmap codecs alike), no second connection or server extraction.
            let engineID = embeddedEngineTrackID(id)
            player.selectSubtitleTrack(index: engineID)
            subtitleCues = player.subtitleCues
            // ASS/SSA gets the styled libass path on top (coordinator reassembles raw event cues for
            // swift-ass-renderer); falls back to the stripped-text overlay when the header is missing.
            if (activeSubtitleCodec == "ass" || activeSubtitleCodec == "ssa"),
               preferences.styledASSSubtitles {
                let engineTrack = player.subtitleTracks.first(where: { $0.id == engineID })
                // Renderer can arrive async when embedded font attachments need writing; the callback
                // mirrors it then, the direct read below covers the synchronous warm path.
                assCoordinator.onRendererChanged = { [weak self] renderer in
                    self?.assRenderer = renderer
                }
                assCoordinator.activate(header: engineTrack?.assHeader, itemID: item.id)
                assRenderer = assCoordinator.renderer
            } else {
                deactivateASSRendering()
            }
        } else {
            // Under a transcode every listed track is a sidecar, so only an index the menu does not
            // list lands here, and there is nothing to show for it.
            deactivateASSRendering()
            player.clearSubtitle()
            subtitleCues = []
        }

        // Subtitle picked while the video lives in the PiP window (next-episode auto-advance runs the
        // new session's auto-pick through here): the load's deselect pin cleared the native rendition,
        // re-select the one matching this track so the window keeps rendering subtitles (#32, AE#158).
        // The software path has no rendition: the engine draws the cues into the window's frames itself, and
        // the overlay, once hidden here, would stay hidden back in fullscreen.
        if Self.subtitlePickNeedsNativeRendition(pictureInPictureActive: player.pictureInPictureActive,
                                                 backend: player.playbackBackend) {
            enterNativeSubtitleRendering()
        }
    }

    nonisolated static func subtitlePickNeedsNativeRendition(
        pictureInPictureActive: Bool, backend: PlaybackBackend
    ) -> Bool {
        pictureInPictureActive && backend == .native
    }

    /// Sodalite#63: open the temporary subtitle window for a committed backward jump. Consumes the
    /// pending origin either way, so an abandoned or forward commit cannot open one later. A window
    /// that is already open is extended rather than restarted, which is what makes a burst of presses
    /// one window ending where the user actually left.
    func openSkipBackSubtitlesIfNeeded(targetTime: Double) {
        let pendingOrigin = pendingSkipBackOrigin
        pendingSkipBackOrigin = nil

        guard let pendingOrigin else {
            // A commit that is not a backward jump (pan, hold-seek, forward jump) voids the catch-up
            // contract, so it ends an open window here. Leaving it open would hand the closing
            // condition to a playhead that may not reach the origin again for half an hour.
            skipBackBurstOrigin = nil
            endSkipBackSubtitleWindow()
            return
        }
        if var open = skipBackSubtitleWindow {
            let origin = SkipBackSubtitleWindow.mergedOrigin(open.origin, pendingOrigin)
            // Sodalite#65: a burst that walks past the promised 30 s is a rewind, not a catch-up.
            // Switching the subtitles off is the honest answer to "up to 30 seconds"; the burst
            // origin outlives this, so the presses that follow cannot open a fresh window either.
            guard SkipBackSubtitleWindow.withinPromise(origin: origin, landing: targetTime) else {
                endSkipBackSubtitleWindow()
                return
            }
            open.origin = origin
            open.landing = targetTime
            open.lingerUntil = nil
            skipBackSubtitleWindow = open
            return
        }
        guard SkipBackSubtitleWindow.shouldOpen(
            pendingOrigin: pendingOrigin,
            targetTime: targetTime,
            subtitlesActive: activeSubtitleIndex != nil,
            enabled: preferences.subtitlesOnSkipBack
        ) else { return }

        let audioLanguage = heardAudioLanguage
        guard let streamIndex = SkipBackSubtitleWindow.resolveTrack(
            streams: subtitleStreams,
            preferredSubtitleLanguage: preferences.preferredSubtitleLanguage,
            fallbackSubtitleLanguage: preferences.activeFallbackSubtitleLanguage,
            audioLanguage: audioLanguage,
            unlabelledCountsAsHeard: isLiveSession
        ) else {
            LogTap.shared.note("[SkipBackSubs] no track for audio=\(audioLanguage ?? "nil") preferred=\(preferences.preferredSubtitleLanguage ?? "nil") fallback=\(preferences.activeFallbackSubtitleLanguage ?? "nil")")
            return
        }
        LogTap.shared.note("[SkipBackSubs] open stream=\(streamIndex) from \(String(format: "%.1f", pendingOrigin))s to \(String(format: "%.1f", targetTime))s audio=\(audioLanguage ?? "nil")")

        // userInitiated stays false: this is an automatic pick, and recording it would bake a
        // temporary track into the remembered selection (Sodalite#46).
        selectSubtitleTrack(id: streamIndex, transient: true)
        guard activeSubtitleIndex == streamIndex else { return }
        skipBackSubtitleWindow = SkipBackSubtitleWindow.State(
            origin: pendingOrigin, landing: targetTime, streamIndex: streamIndex)
    }

    /// Close the window once playback has caught up with where the jump started, letting the line on
    /// screen at that point finish first (Sodalite#178). Driven by the clock sink rather than a timer,
    /// so playback speed and pauses need no handling of their own.
    func closeSkipBackSubtitlesIfReached(time: Double) {
        guard var window = skipBackSubtitleWindow else { return }
        if let lingerUntil = window.lingerUntil {
            if subtitleTime >= lingerUntil { endSkipBackSubtitleWindow() }
            return
        }
        guard SkipBackSubtitleWindow.shouldClose(state: window, playhead: time) else { return }
        guard let lingerUntil = SkipBackSubtitleWindow.lingerEnd(
            cues: subtitleCues, subtitleTime: subtitleTime, delay: effectiveSubtitleDelay
        ) else {
            endSkipBackSubtitleWindow()
            return
        }
        window.lingerUntil = lingerUntil
        skipBackSubtitleWindow = window
    }

    /// Sodalite#65: the system asked for captions on its own. The engine already took its own
    /// rendition back out, so nothing is on screen; answer the muted-playback case with the app's
    /// own subtitles in the language the system picked. The other two triggers arrive here as well
    /// and are left alone: skip back is `SkipBackSubtitleWindow`, a language mismatch at load is the
    /// preferred-subtitle settings, and both would otherwise switch a second track on top.
    /// System output volume, where there is an audio session that reports one.
    ///
    /// macOS has none: output volume there belongs to the device rather than to the app, and there
    /// is no muted-playback signal to answer, so the caption window below never opens.
    private static var systemOutputVolume: Float? {
        #if os(tvOS) || os(iOS)
        AVAudioSession.sharedInstance().outputVolume
        #else
        nil
        #endif
    }

    private func handleSystemCaptionRequest(_ request: SystemCaptionRequest) {
        guard systemCaptionWindow == nil else { return }
        // The skip-back trigger fires the same signal, and at a very low volume it would otherwise
        // open a window here that only a volume change can close, i.e. subtitles long past the 30 s
        // the skip-back behaviour promises. That trigger belongs to SkipBackSubtitleWindow.
        if let jump = lastBackwardJumpAt,
           Date().timeIntervalSince(jump) < Self.systemCaptionSkipBackGrace { return }
        guard let volume = Self.systemOutputVolume else { return }
        openSystemCaptionWindow(for: request, volume: volume)
    }

    func openSystemCaptionWindow(for request: SystemCaptionRequest, volume: Float) {
        guard SystemCaptionWindow.shouldOpen(
            subtitlesActive: activeSubtitleIndex != nil,
            volume: volume
        ) else { return }

        let audioLanguage = heardAudioLanguage
        guard let streamIndex = SystemCaptionWindow.resolveTrack(
            streams: subtitleStreams,
            requestedLanguage: request.language,
            preferredSubtitleLanguage: preferences.preferredSubtitleLanguage,
            fallbackSubtitleLanguage: preferences.activeFallbackSubtitleLanguage,
            preferredLanguage: effectivePreferredAudioLanguage(),
            audioLanguage: audioLanguage,
            unlabelledCountsAsHeard: isLiveSession
        ) else { return }

        // userInitiated stays false: an automatic pick, and recording it would bake a temporary
        // track into the remembered selection (Sodalite#46).
        selectSubtitleTrack(id: streamIndex, transient: true)
        guard activeSubtitleIndex == streamIndex else { return }
        systemCaptionWindow = SystemCaptionWindow.State(streamIndex: streamIndex)
        LogTap.shared.note(
            "[PlayerVM] system caption request (lang=\(request.language ?? "none"), volume="
            + String(format: "%.2f", volume) + ") -> subtitle stream \(streamIndex)")
    }

    /// The volume is the only signal that the mute is over: the engine deselected the system's own
    /// option when the request arrived, so there is no selection left for the system to change back.
    /// Driven by the player's volume KVO on iOS and by the clock sink everywhere.
    func closeSystemCaptionWindowIfAudible(volume: Float) {
        guard SystemCaptionWindow.shouldClose(state: systemCaptionWindow, volume: volume) else { return }
        endSystemCaptionWindow(restoringSubtitles: true)
    }

    /// `restoringSubtitles` false drops the window without touching the selection, for the callers
    /// that are already changing it (a new session, the user's own pick).
    func endSystemCaptionWindow(restoringSubtitles: Bool) {
        guard let window = systemCaptionWindow else { return }
        systemCaptionWindow = nil
        guard restoringSubtitles else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Only ever switch off the track this window switched on; anything else belongs to
            // someone else, and selecting nil would drop their pick with it.
            guard self.activeSubtitleIndex == window.streamIndex else { return }
            self.selectSubtitleTrack(id: nil, transient: true)
        }
    }

    /// Sodalite#63 / #65: drop the temporary subtitle windows for a session that is about to start.
    /// Both load paths run it, and that is the point: the live branch returns before the shared block
    /// below, so a window opened before a channel zap used to survive into the next channel. It then
    /// measures a landing on a clock that restarted, fails the 30 s promise on the first skip back
    /// there, and switches the new channel's subtitles off out of nowhere (engine stream indices are
    /// small and repeat across channels, so the "only switch off my own track" guard does not catch
    /// it). Nothing is deselected here: the incoming session resolves its own tracks right after.
    func resetTemporarySubtitleWindows() {
        pendingSkipBackOrigin = nil
        skipBackBurstOrigin = nil
        skipBackSubtitleWindow = nil
        lastBackwardJumpAt = nil
        endSystemCaptionWindow(restoringSubtitles: false)
    }

    private func endSkipBackSubtitleWindow() {
        guard let window = skipBackSubtitleWindow else { return }
        // Drop the window synchronously so the next clock tick cannot queue a second teardown,
        // then do the work itself one main-actor turn later. The identical teardown does not stutter
        // when a manual pick triggers it; inside the 10 Hz tick it shares a block with
        // scrubPreview.warm, which spins up its own demuxer while this one closes a side demuxer.
        skipBackSubtitleWindow = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Only ever switch off the track this window switched on; anything else belongs to
            // someone else, and selecting nil would drop their pick with it.
            guard self.activeSubtitleIndex == window.streamIndex else { return }
            self.selectSubtitleTrack(id: nil, transient: true)
        }
    }

    /// Select the SECONDARY companion subtitle track (issue #47). Text-only, session-only: no styled-ASS,
    /// no transcode fallback (only direct play / sidecar offer a secondary), no persistence.
    func selectSecondarySubtitleTrack(id: Int?) {
        guard let id else {
            activeSecondarySubtitleIndex = nil
            secondarySubtitleCues = []
            player.clearSecondarySubtitle()
            return
        }
        activeSecondarySubtitleIndex = id
        let stream = subtitleStreams.first(where: { $0.index == id })
        let isExternal = stream.map { Self.servedAsSidecar($0, playMethod: subtitlePlayMethod) } ?? false

        if isExternal {
            if let stream, let engineID = engineTrackID(forExternalStream: stream, jellyfinIndex: id) {
                player.selectSecondarySubtitleTrack(index: engineID)
                secondarySubtitleCues = []
            } else {
                player.clearSecondarySubtitle()
                secondarySubtitleCues = []
                activeSecondarySubtitleIndex = nil
            }
        } else if activePlayMethod != .transcode {
            player.selectSecondarySubtitleTrack(index: embeddedEngineTrackID(id))
            secondarySubtitleCues = player.secondarySubtitleCues
        } else {
            // Transcoded session: no secondary path in v1.
            player.clearSecondarySubtitle()
            secondarySubtitleCues = []
            activeSecondarySubtitleIndex = nil
        }
    }

    /// AE#88: engine track id for an external Jellyfin stream: the load-time map, else register now
    /// (post-download tracks from the subtitle search; overlay-only until the next load, matching
    /// the engine's hybrid rule).
    private func engineTrackID(forExternalStream track: MediaTrack, jellyfinIndex id: Int) -> Int? {
        if let mapped = externalEngineTrackIDs[id] { return mapped }
        guard let url = playbackService.subtitleURL(
            itemID: item.id, versionID: mediaSourceID,
            track: track, format: track.codec ?? "srt") else { return nil }
        let info = player.addExternalSubtitleTrack(ExternalSubtitleTrack(
            url: url, name: Self.sidecarName(track),
            language: track.language, isForced: track.isForced == true,
            isHearingImpaired: track.isHearingImpaired == true,
            formatHint: Self.sidecarFormatHint(track)))
        externalEngineTrackIDs[id] = info.id
        return info.id
    }

    /// Activate styled ASS for an external sidecar once the engine publishes its (async) header:
    /// subscribe to `engine.$sidecarASSHeader` and activate on the first non-nil value (AetherEngine#48).
    /// No header → coordinator never activates and the overlay's stripper handles the raw lines.
    private func activateSidecarASSWhenHeaderArrives() {
        sidecarASSHeaderCancellable?.cancel()
        assCoordinator.onRendererChanged = { [weak self] renderer in
            self?.assRenderer = renderer
        }
        sidecarASSHeaderCancellable = player.$sidecarASSHeader
            .receive(on: DispatchQueue.main)
            .compactMap { $0 }
            .first()
            .sink { [weak self] header in
                guard let self else { return }
                self.assCoordinator.activate(header: header, itemID: self.item.id)
                self.assRenderer = self.assCoordinator.renderer
            }
    }

    /// Tear down the styled ASS bridge and clear its observable mirror; safe when already inactive.
    /// Internal so the cross-file NextEpisode extension can call it on bypass-teardown transitions.
    func deactivateASSRendering() {
        sidecarASSHeaderCancellable?.cancel()
        sidecarASSHeaderCancellable = nil
        assCoordinator.deactivate()
        assRenderer = nil
    }

    // MARK: - Helpers

    func showControlsTemporarily() {
        showControls = true
        scheduleControlsHide()
    }

    /// Sodalite#104: a sentence the player shows for a few seconds and then forgets.
    ///
    /// Not an error, and deliberately not on the error surface: nothing failed, the session simply
    /// could not resume where it was paused. Cleared on the next tune so a notice cannot outlive the
    /// channel it belongs to.
    var transientNotice: String?

    @ObservationIgnored var transientNoticeTask: Task<Void, Never>?

    /// How long a notice stays up. Long enough to read a sentence at arm's length on a phone and
    /// across a room on a television, short enough not to sit over the picture.
    static let transientNoticeSeconds: Double = 6

    /// Open the format badge's window (Sodalite#152). Restarting it on a mid-stream change is the
    /// point: a late HDR10+ T.35 SEI or a Dolby Vision rewrite is a correction to something the
    /// viewer was already told.
    func announceVideoFormat(_ format: VideoFormat) {
        announcedVideoFormat = format
        videoFormatAnnouncementTask?.cancel()
        videoFormatAnnouncementTask = Task { [weak self] in
            try? await Task.sleep(for: VideoFormatAnnouncement.window)
            guard !Task.isCancelled else { return }
            self?.announcedVideoFormat = nil
        }
    }

    /// Close it early, so a badge cannot outlive the title it describes across an episode seam.
    func clearVideoFormatAnnouncement() {
        videoFormatAnnouncementTask?.cancel()
        videoFormatAnnouncementTask = nil
        announcedVideoFormat = nil
    }

    func showTransientNotice(_ text: String) {
        transientNotice = text
        showControls = true
        scheduleControlsHide()
        transientNoticeTask?.cancel()
        transientNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.transientNoticeSeconds))
            guard !Task.isCancelled else { return }
            self?.transientNotice = nil
        }
    }

    #if os(iOS)
    // MARK: - AirPlay without a picture (AetherEngine#1070)

    /// AirPlay is carrying the sound, but this title's picture stays on the device: it plays on the
    /// engine's software path, whose layer no receiver picks up. The overlay says so.
    private(set) var airPlayPictureStaysLocal = false
    /// The engine can move the picture to the receiver once the viewer says it is a TV.
    private(set) var airPlayPictureCanMoveToReceiver = false

    /// The viewer says the AirPlay device shows video. The engine reloads onto the native route at the
    /// playhead, and the receiver gets the picture.
    func showPictureOnAirPlayReceiver() {
        player.setAirPlayReceiverShowsVideo(true)
    }

    /// The viewer's word holds for this AirPlay device only: once no AirPlay output is left, the next
    /// one (a HomePod, say) starts out unknown again.
    private func observeAirPlayPicture() {
        player.$airPlayPictureStaysLocal
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.airPlayPictureStaysLocal = $0 }
            .store(in: &cancellables)
        player.$airPlayPictureCanMoveToReceiver
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.airPlayPictureCanMoveToReceiver = $0 }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
                if !outputs.contains(where: { $0.portType == .airPlay }) {
                    self?.player.setAirPlayReceiverShowsVideo(false)
                }
            }
            .store(in: &cancellables)
    }

    /// The two skip cases carry their length, because the glyph is the length (Sodalite#144):
    /// once the two directions can differ, a fixed `goforward.10` would be telling the viewer
    /// about a jump that did not happen.
    enum PlayerHUDKind: Equatable {
        case brightness, volume
        case skipForward(seconds: Int)
        case skipBackward(seconds: Int)
    }

    /// Transient touch HUD (brightness/volume swipe, skip ripple); the overlay observes hudKind.
    var hudKind: PlayerHUDKind?
    var hudLevel: Double = 0
    /// The last shown kind, kept while the HUD is hidden. The overlay is permanently mounted and falls
    /// back to this when hudKind is nil, so it fades out on the same glyph it showed and never reveals
    /// an unrelated icon (the skip symbol) on the way in or out.
    var lastHudKind: PlayerHUDKind = .volume
    @ObservationIgnored private var hudHideTask: Task<Void, Never>?

    func flashHUD(_ kind: PlayerHUDKind, level: Double = 0) {
        hudKind = kind
        lastHudKind = kind
        hudLevel = level
        hudHideTask?.cancel()
        hudHideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.hudKind = nil
        }
    }

    /// Touch skip (double-tap sides). seekJump sets the scrub target and arms a short coalescing idle;
    /// on touch we commit right there, since a tap has no burst to wait for.
    func skip(by seconds: Double) {
        seekJump(seconds: seconds)
        commitScrub()
        let magnitude = Int(abs(seconds).rounded())
        flashHUD(seconds >= 0 ? .skipForward(seconds: magnitude) : .skipBackward(seconds: magnitude))
    }

    /// Same commit-immediately rule for the iPad keyboard's arrow tap, at the configured interval.
    /// The HUD it flashes is also the only feedback there is, since the AVKit chrome is hidden.
    func skipByConfiguredInterval(direction: Int) {
        skip(by: Double((direction < 0 ? -1 : 1) * preferences.skipSeconds(direction: direction)))
    }

    func setBrightness(_ value: CGFloat) {
        let clamped = min(max(value, 0), 1)
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first?.screen.brightness = clamped
        flashHUD(.brightness, level: Double(clamped))
    }

    func setVolume(_ value: Float) {
        let clamped = min(max(value, 0), 1)
        PlayerSystemVolume.set(clamped)
        flashHUD(.volume, level: Double(clamped))
    }

    @ObservationIgnored private var volumeObservation: NSKeyValueObservation?

    /// Mirror the system volume overlay with our own HUD on hardware volume-button presses, but only once
    /// we have taken over the native overlay (PlayerSystemVolume.isActive, i.e. the hidden MPVolumeView is
    /// parked, which happens at first `.playing` or on a volume swipe). While the video is still loading,
    /// or anywhere outside the player, the host is not parked, so the native iOS overlay shows and this
    /// stays silent. Gating on isActive also swallows the activation-time settle callback without a timer.
    func startVolumeObservation() {
        volumeObservation?.invalidate()
        // @Sendable so the KVO callback is nonisolated (KVO fires off the main actor); it hops back via Task.
        let handler: @Sendable (AVAudioSession, NSKeyValueObservedChange<Float>) -> Void = { [weak self] _, change in
            guard let newValue = change.newValue else { return }
            Task { @MainActor in
                guard let self else { return }
                // Sodalite#65: the volume coming back up is what ends muted-playback subtitles, and
                // it must not depend on whether our own volume HUD has taken over yet.
                self.closeSystemCaptionWindowIfAudible(volume: newValue)
                guard PlayerSystemVolume.isActive else { return }
                self.flashHUD(.volume, level: Double(newValue))
            }
        }
        volumeObservation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new], changeHandler: handler)
    }

    func stopVolumeObservation() {
        volumeObservation?.invalidate()
        volumeObservation = nil
        // Restore the native volume overlay for the rest of the app now that the player is gone.
        PlayerSystemVolume.deactivate()
    }
    #endif

    func hideControls() {
        // A scrub the viewer walked away from goes with the bar it was drawn on. Left open, the next click
        // on the bare picture jumped to it. A press-skip about to commit and a running scan keep theirs.
        if isScrubbing, skipCommitTask == nil, continuousSeekTask == nil {
            noteScrubDiscarded("the controls closed")
            isScrubbing = false
            scrubPreview.clear()
        }
        showControls = false
        controlsFocus = .progressBar
        trackDropdown = .none
    }

    /// Engage the iOS child lock: disable input, tear down any open chrome, cancel the auto-hide.
    func lockInput() {
        isInputLocked = true
        cancelControlsHide()
        showControls = false
        controlsFocus = .progressBar
        trackDropdown = .none
    }

    /// Release the iOS child lock.
    func unlockInput() {
        isInputLocked = false
    }

    func scheduleControlsHide(after delay: Duration = TransportAutoHide.idleDelay) {
        controlsTimer?.cancel()
        guard isPlaying else { return }
        // Sodalite#156: hiding the transport over the remote view would reveal nothing, because there
        // is no picture on this screen to look at.
        guard ExternalPlaybackPresentation.autoHideApplies(destination: externalPlaybackDestination) else { return }
        controlsTimer = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            hideControlsIfPlaying()
        }
    }

    /// The auto-hide's liveness check, asked at FIRE time (see `TransportAutoHide`). Explicit
    /// dismissals (Menu, PiP handoff, child lock) keep calling `hideControls()` directly.
    private func hideControlsIfPlaying() {
        guard TransportAutoHide.hides(isPlaying: isPlaying), continuousSeekTask == nil else { return }
        hideControls()
    }

    /// Pause the controls auto-hide while the user is actively in a touch menu; re-arm via scheduleControlsHide().
    func cancelControlsHide() {
        controlsTimer?.cancel()
    }

    // MARK: - Transport control activation (shared by the tvOS press dispatch and iOS taps)

    /// Runs the action for a focused/tapped transport control. tvOS calls this from selectPressed;
    /// iOS calls it directly from the SwiftUI track buttons.
    func activateControl(_ focus: ControlsFocus) {
        switch focus {
        case .restartButton: restartFromBeginning()
        case .skipSegmentButton: skipActiveSegment()
        case .nextEpisodeButton: Task { await playNextEpisode() }
        case .chapterButton: openChapterDropdown()
        case .episodeButton: openEpisodeDropdown()
        case .audioButton: openAudioDropdown()
        case .subtitleButton: openSubtitleDropdown()
        case .qualityButton: openQualityDropdown()
        case .speedButton: openSpeedDropdown()
        case .pictureButton: openPictureDropdown()
        case .upscaleButton: toggleUpscaling()
        case .pipButton: requestPictureInPicture()
        case .multiviewButton: onMultiviewRequested?()
        case .infoButton:
            showStatsOverlay.toggle()
            scheduleControlsHide()
        case .returnToLiveButton:
            returnToLiveEdge()
            controlsFocus = .progressBar
            scheduleControlsHide()
        default:
            break
        }
    }

    func openAudioDropdown() {
        guard !displayAudioTracks.isEmpty else { return }
        controlsTimer?.cancel()
        let currentIdx = activeAudioIndex.flatMap { audioMenuRows.firstIndex(of: .track(id: $0)) } ?? 0
        trackDropdown = .audio(highlighted: currentIdx)
    }

    func openSubtitleDropdown() {
        controlsTimer?.cancel()
        // Latched first, so the highlight below is computed against the rows the menu will keep.
        subtitleMenuSecondaryLatch = subtitleMenuOffersSecondary
        trackDropdown = .subtitle(
            highlighted: SubtitleMenuLayout.highlightIndex(forActive: activeSubtitleIndex,
                                                           in: subtitleMenuRows)
        )
    }

    func openSpeedDropdown() {
        controlsTimer?.cancel()
        trackDropdown = .speed(highlighted: activeSpeedIndex)
    }

    func openQualityDropdown() {
        guard supportsQualityChoice else { return }
        controlsTimer?.cancel()
        let idx = pickerQualities.firstIndex(of: displayedStreamingQuality) ?? 0
        trackDropdown = .quality(highlighted: idx)
    }

    func openPictureDropdown() {
        controlsTimer?.cancel()
        let currentIdx = PictureChoice.all.firstIndex(of: activePictureChoice) ?? 0
        trackDropdown = .picture(highlighted: currentIdx)
    }

    func openEpisodeDropdown() {
        guard seasonEpisodes.count > 1 else { return }
        controlsTimer?.cancel()
        let currentIdx = seasonEpisodes.firstIndex(where: { $0.id == item.id }) ?? 0
        trackDropdown = .episode(highlighted: currentIdx)
    }

    /// Index into `chapters` of the chapter containing the frame on screen: the last one starting at
    /// or before it. nil only when there are no chapters. Both pickers open on it and iOS marks it.
    ///
    /// sourceTime, not currentTime: chapter marks sit on the absolute source timeline, and during a
    /// seek `sourceTime` still names the frame the viewer is looking at.
    var activeChapterIndex: Int? {
        guard !chapters.isEmpty else { return nil }
        let nowSeconds = itemSourceTime
        var idx = 0
        for (i, chapter) in chapters.enumerated() {
            if chapter.start.inSeconds <= nowSeconds + 0.001 { idx = i } else { break }
        }
        return idx
    }

    func openChapterDropdown() {
        guard chapters.count > 1 else { return }
        controlsTimer?.cancel()
        trackDropdown = .chapter(highlighted: activeChapterIndex ?? 0)
    }

    func confirmDropdownSelection() {
        switch trackDropdown {
        case .chapter(let idx):
            selectChapter(at: idx)
            trackDropdown = .none
            scheduleControlsHide()
        case .episode(let idx):
            trackDropdown = .none
            Task { await selectEpisode(at: idx) }
        case .audio(let idx):
            let rows = audioMenuRows
            guard rows.indices.contains(idx) else { return }
            switch rows[idx] {
            case .track(let id):
                selectAudioTrack(id: id, userInitiated: true)
                trackDropdown = .none
                scheduleControlsHide()
            case let row:
                // A setting row keeps the menu open, like the subtitle timing row.
                cycleAudioSetting(row)
            }
        case .subtitle(let idx):
            let rows = subtitleMenuRows
            guard idx >= 0, idx < rows.count else { return }
            switch rows[idx] {
            case .secondaryHeader:
                trackDropdown = .secondarySubtitle(highlighted: 0)
            case .off:
                selectSubtitleTrack(id: nil, userInitiated: true)
                trackDropdown = .none
                scheduleControlsHide()
            case .track(let streamIndex):
                selectSubtitleTrack(id: streamIndex, userInitiated: true)
                trackDropdown = .none
                scheduleControlsHide()
            case .offset:
                // Left/right step the value; Select resets it and keeps the menu open.
                setSubtitleOffset(0)
            case .searchOnline:
                trackDropdown = .none
                presentSubtitleSearch()
            }
        case .secondarySubtitle(let idx):
            let candidates = secondarySubtitleCandidates
            if idx == 0 {
                trackDropdown = .subtitle(highlighted: 0)
            } else if idx == 1 {
                selectSecondarySubtitleTrack(id: nil)
                trackDropdown = .none
                scheduleControlsHide()
            } else {
                let candidateIdx = idx - 2
                if candidateIdx < candidates.count { selectSecondarySubtitleTrack(id: candidates[candidateIdx].index) }
                trackDropdown = .none
                scheduleControlsHide()
            }
        case .speed(let idx):
            selectSpeed(index: idx)
            trackDropdown = .none
            scheduleControlsHide()
        case .quality(let idx):
            trackDropdown = .none
            let qualities = pickerQualities
            if qualities.indices.contains(idx) {
                selectStreamingQuality(qualities[idx])
            }
            scheduleControlsHide()
        case .picture(let idx):
            let choices = PictureChoice.all
            if choices.indices.contains(idx), isPictureChoiceEnabled(choices[idx]) {
                selectPictureChoice(choices[idx])
            }
            trackDropdown = .none
            scheduleControlsHide()
        case .none:
            break
        }
    }

    /// iOS: a tapped dropdown row re-points the open dropdown's highlight, then confirms.
    func selectDropdownItem(at index: Int) {
        switch trackDropdown {
        case .audio: trackDropdown = .audio(highlighted: index)
        case .subtitle: trackDropdown = .subtitle(highlighted: index)
        case .secondarySubtitle: trackDropdown = .secondarySubtitle(highlighted: index)
        case .speed: trackDropdown = .speed(highlighted: index)
        case .quality: trackDropdown = .quality(highlighted: index)
        case .picture: trackDropdown = .picture(highlighted: index)
        case .episode: trackDropdown = .episode(highlighted: index)
        case .chapter: trackDropdown = .chapter(highlighted: index)
        case .none: return
        }
        confirmDropdownSelection()
    }

    static func bufferedProgressValue(bufferedPosition: Double, duration: Double, isLive: Bool) -> Float {
        guard !isLive, duration > 0 else { return 0 }
        return Float(min(max(bufferedPosition / duration, 0), 1))
    }

    func formatSeconds(_ seconds: Double) -> String {
        seconds.clockDisplay(padMinutes: true)
    }
}

enum PlayerEngineError: LocalizedError {
    case noSource
    case noURL
    /// A live channel refused before the engine was asked, because every audio track the server named
    /// is a format nothing on this device decodes (#100). The payload is the format's display name.
    case liveAudioUnsupported(codec: String)
    /// The same channel for a user whose policy forbids audio transcoding: the server could rebuild
    /// the sound but would copy it instead, so the only fix is the permission (#100).
    case liveAudioNeedsServerTranscoding(codec: String)

    var isLiveAudioRefusal: Bool {
        switch self {
        case .liveAudioUnsupported, .liveAudioNeedsServerTranscoding: true
        case .noSource, .noURL: false
        }
    }

    var errorDescription: String? {
        switch self {
        case .noSource:
            String(
                localized: "player.error.noSource",
                defaultValue: "The server didn't return any media source for this item."
            )
        case .noURL:
            String(
                localized: "player.error.noURL",
                defaultValue: "Couldn't build a stream URL for this item."
            )
        case .liveAudioUnsupported(let codec):
            String(
                format: String(
                    localized: "player.error.liveAudioUnsupported.body",
                    defaultValue: "This channel's audio is %@, which no decoder on this device supports. Trying again will not help."
                ),
                codec
            )
        case .liveAudioNeedsServerTranscoding(let codec):
            String(
                format: String(
                    localized: "player.error.liveAudioNeedsServerTranscoding.body",
                    defaultValue: "This channel's audio is %@, which only the server can convert, and this Jellyfin account is not allowed to transcode audio. An administrator can allow it in the account's playback settings."
                ),
                codec
            )
        }
    }
}

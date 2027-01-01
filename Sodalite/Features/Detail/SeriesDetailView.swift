import SwiftUI

struct SeriesDetailView: View {
    @Environment(\.appState) private var appState
    @Environment(\.dependencies) private var dependencies
    @Environment(\.serverSession) private var serverSessionOverride
    /// The item's own server in a combined Home, the active one otherwise (Sodalite#85).
    private var session: ServerSession { .forDetail(serverSessionOverride, dependencies) }
    private var sessionUserID: String? { session.detailUserID(appState: appState) }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @Environment(\.verticalSizeClass) private var vSizeClass
    @State private var popAfterSheetDismiss = false
    @State private var viewModel: DetailViewModel?
    @State private var selectedEpisode: MediaItem?
    /// Episode IDs whose enrichedEpisode fetch settled; gates the episode-mode synopsis placeholder so an overview-less episode collapses the box instead of reserving it forever.
    @State private var settledEpisodeDetailIDs: Set<String> = []
    @State private var navigateToItem: MediaItem?
    @State private var navigateToPerson: PersonRoute?
    @State private var navigateToSeerrRequest: SeerrMedia?
    /// The request panel's state. A fresh draft per opening, so a submitted selection never comes
    /// back ticked; the Sonarr options are kept for the page so they load once.
    @State private var seerrRequestDraft: SeerrRequestDraft?
    @State private var seerrRequestOptions: (tmdbID: Int, options: SeerrRequestOptions)?
    @State private var showSeerrRequestSheet = false
    @State private var backdropURL: URL?
    @State private var tallBackdropURL: URL?
    @State private var showPlayer = false
    @State private var playQueue: [MediaItem] = []
    @State private var playItem: MediaItem?
    /// Sodalite#195: the remote trailer playing, embedded on iOS and macOS, in the YouTube app on tvOS.
    @State private var youTubeTrailer: YouTubeTrailer?
    @State private var playFromBeginning = false
    /// Sodalite#81: the episode or season whose download rung is being asked for.
    @State private var downloadTarget: DownloadTarget?
    /// Sodalite#81: one launch that streams a downloaded episode instead of playing the file.
    @State private var streamFromServer = false
    @State private var versionChoice: VersionPickerChoice?
    /// Which version the play target runs; keyed to that target, so tapping the next episode drops it (Sodalite#139).
    @State private var versionPick = VersionSelection()
    /// The pick under the profile's version order, read fresh so a changed setting applies at once.
    private var versionSelection: VersionSelection {
        versionPick.ordered(dependencies.playbackPreferences.versionOrder)
    }
    /// Audio and subtitles picked for the play target (Sodalite#250), keyed to it like the version.
    @State private var trackPick = TrackPickSelection()
    @State private var trackChoice: TrackPickerChoice?
    /// The play target's full detail on the show page, where the target comes from the slim episode
    /// list and carries no files. Read for versions and tracks only: its user data is as old as the
    /// fetch, so progress and resume still come from the list entry.
    @State private var playTargetDetail: MediaItem?
    /// Play launched from the glass-panel Play button vs an episode card; player-dismiss restores focus to the right control (else Down jumped past the seasons row to cast).
    @State private var playOriginatedFromPlayButton = false
    @State private var isShuffleLoading = false
    /// Outer vertical ScrollView proxy; player-dismiss scrolls back to the episode row else the nil-flicker focus restore leaves the page stuck at the top.
    @State private var episodeRowScrollProxy: ScrollViewProxy?
    /// Whole-page scroll proxy, iOS only (see PageScrollProxyCapture). Captured outside DetailContentOverlay so it can reach the glass panel, which sits above the content block episodeRowScrollProxy covers.
    @State private var pageScrollProxy: ScrollViewProxy?
    /// Scroll target on the glass panel; "Show Details" brings the episode panel into view with it.
    private static let pageTopAnchor = "detailPageTop"
    @FocusState private var focusedSeasonID: String?
    @FocusState private var focusedEpisodeID: String?
    @FocusState private var focusBridgeActive: Bool
    /// Play button enters the hierarchy only after isLoading flips false, so the focus engine has nothing to auto-land on at first paint; pushed explicitly via .onChange below.
    @FocusState private var playButtonFocused: Bool
    /// Which control in the action row holds focus, nil while focus is anywhere else on the page.
    /// The secondaries leave the focus engine for that time, so an up-move out of the content can
    /// only land on Play (Sodalite#53, and #146 once the overview box that used to answer this went
    /// away). See `DetailAction`.
    @FocusState private var focusedAction: DetailAction?
    @State private var isPresentingDeleteSheet: Bool = false
    @State private var metadataEditorTarget: MetadataEditorTarget?
    @State private var isPresentingMoreDetails = false
    /// Sodalite#146 round 3: Watched on a SERIES is the one control on the page that cannot be
    /// undone by pressing it again. The server cascades the mark to every episode and drops the
    /// show out of Resume, and pressing it a second time marks the whole show UNWATCHED rather than
    /// restoring what it replaced, so a mis-press costs per-episode progress a viewer may be three
    /// seasons into. Single episodes stay a plain toggle; they act on one asset and reverse cleanly.
    @State private var isConfirmingPlayedChange = false
    /// The series' own rating or one episode's, told apart by the prompt's item id (Sodalite#48).
    @State private var ratingPrompt: RatingPrompt?
    /// The season synopsis open in the reader, from a press on the selected season's tab.
    @State private var seasonSynopsisText: String?
    @State private var morePanel = DetailMorePanel()
    /// Set on episode "Show Details": the context menu restores focus to its anchor card on dismiss, so the focusedEpisodeID observer bounces focus up to the play button.
    @State private var pendingPlayFocusAfterMenu = false

    /// Seerr service for the catalog similar row, nil while the Catalog tab is hidden: switching it off is a parental measure (Sodalite#62), so the catalog has to be gone here as well, exactly as in Search and on person pages.
    private var catalogSimilarService: SeerrMediaServiceProtocol? {
        dependencies.appearancePreferences.isTabHidden(.catalog) ? nil : dependencies.seerrMediaService
    }

    /// See `MovieDetailView.canDelete(_:)`: the item's own `CanDelete` decides wherever the server
    /// sent it, the user policy is the fallback for a response without it (Sodalite#146).
    private func canDelete(_ item: MediaItem) -> Bool {
        guard session.allowsDelete else { return false }
        if let serverAnswer = item.canDelete { return serverAnswer }
        return appState.activeUser?.canDeleteContent == true
    }

    /// Seerr service for the TMDB / IMDb / RT scores, nil without a Seerr connection or with both rating switches off.
    private var ratingsService: SeerrMediaServiceProtocol? {
        let prefs = dependencies.appearancePreferences
        guard appState.isSeerrConnected, prefs.showCommunityRating || prefs.showCriticRating else { return nil }
        return dependencies.seerrMediaService
    }

    private var metrics: LayoutMetrics { LayoutMetrics.current(hSizeClass) }
    /// iPhone portrait: full-width primary action over a centered secondary row.
    private var isPhonePortrait: Bool {
        #if os(iOS)
        hSizeClass == .compact && vSizeClass != .compact
        #else
        false
        #endif
    }

    private func deletionSeasonOptions(from seasons: [MediaItem]) -> [MediaDeletionSheet.SeasonOption] {
        seasons.map { season in
            MediaDeletionSheet.SeasonOption(
                id: season.id,
                seasonNumber: season.indexNumber ?? 0,
                title: season.name
            )
        }
    }

    /// Whether Menu has a series state to go back to, or has to leave the page. See the type.
    @State private var episodeOrigin = EpisodeStateOrigin()
    @State private var episodeRedirectDone = false
    /// Sticky: set when the episode row had focus so the season bar's onChange distinguishes "scrolled up from episodes" from "tabbing between tabs" and snaps focus back to the playing season (else tvOS lands on whichever tab is geographically above the last episode).
    @State private var episodesHadFocus = false
    /// Last focused region in the season+episode block; the focus bridge reads it to tell which direction a cross-row jump came from without inspecting @FocusState (already nil mid-transition).
    @State private var lastFocusedArea: FocusArea = .none
    private enum FocusArea { case none, season, episode }
    /// Bridge season→episode writes the target episode id here; the episode-row ScrollViewReader scrolls it into the LazyHStack then writes focusedEpisodeID, since a focusedEpisodeID write for an unrendered card is a silent no-op (right-side-takes-two-clicks case).
    @State private var pendingEpisodeFocus: String?
    /// The player return sets this alongside pendingEpisodeFocus: the row jumps instead of animating, because the focus write lands mid-animation and the focus engine's own scroll then stops it short of the card.
    @State private var pendingEpisodeFocusIsReturn = false
    /// Sodalite#230: the finished episode and the one the page moved on to. The player return and the
    /// advance arrive in either order, and whichever comes second aims the row at the successor.
    @State private var episodeAdvance: (from: String, to: String)?
    /// The card the last player return aimed focus at, so an advance that lands after it knows the
    /// viewer came back through the row and not through Play.
    @State private var returnFocusEpisodeID: String?
    /// Bridge episode→season synopsis. Plain @State for the same reason as pendingEpisodeFocus: the box owns its own @FocusState and defers the write itself.
    /// Which card the episode row aims at, so a return from above lands there instead of scrolling the row back to the start. Fed by the way OUT of the row and by the player's in-session item switches; see EpisodeRowAim for why it is never fed on the way in.
    @State private var episodeAim = EpisodeRowAim()
    /// The episode the player session is on while it sits in front of the page. The row scrolls to it once the page's handlers run again, which is when the player closes.
    @State private var episodeRowFollowID: String?
    /// Which cast card holds focus, for the row's entry aim (Sodalite#146 round 2). Same rule as the
    /// movie page: the first entry lands on the first card, after that the row remembers.
    @FocusState private var focusedCastID: String?
    @State private var castEntryAimed = false
    /// Horizontal offset of the episode row, so a season switch can return it to the row's real start (its inset included) instead of to the first card's leading edge.
    @State private var episodeRowPosition = ScrollPosition()
    /// Gates the isLoading crossfade so it stays inert during the cover's present transition (the viewModel is built lazily in onAppear, so isLoading flips while the fullScreenCover dissolves in and animating those flips reads as an ugly top-left fly-in). Same fix as MovieDetailView.
    @State private var didSettleIn = false

    let item: MediaItem
    /// Seeds the preselected episode for an episode-route open (DetailRouterView .episode) so the panel paints from snapshot and the VM lands on the right season. nil for a normal series open.
    var initialEpisode: MediaItem? = nil
    /// TopShelf playAction: fire the primary play action once, as soon as a play target exists.
    var autoPlay: Bool = false
    var autoPlayFromBeginning: Bool = false
    @State private var didAutoPlay = false
    /// Play was pressed while the target was still resolving; the target-keyed task honours it on arrival.
    @State private var pendingPlayRequest = false

    /// Re-keys the autoplay task whenever the resolved play target changes, so it also runs for
    /// whatever target already exists at first render. `autoPlay` is part of the key because the
    /// flag can arrive after the target does, and that late arrival has to re-run the check.
    private var autoPlayTargetKey: String {
        guard let vm = viewModel else { return "\(autoPlay)-no-vm" }
        return "\(autoPlay)-\(playTarget(vm: vm)?.id ?? "no-target")"
    }

    /// Gated on playTarget rather than hasFullDetail: the latter describes the series, not whether a playable episode has been resolved yet.
    private func maybeAutoPlay() {
        guard autoPlay, !didAutoPlay, let vm = viewModel,
              let target = playTarget(vm: vm) else { return }
        didAutoPlay = true
        requestPlay(target, fromBeginning: autoPlayFromBeginning, fromPlayButton: true)
    }

    /// Honour a Play press that arrived while the target was still resolving. Same key as autoplay, so it runs the moment getNextUp lands.
    private func maybePendingPlay() {
        guard pendingPlayRequest, !showPlayer, versionChoice == nil,
              let vm = viewModel, let target = playTarget(vm: vm) else { return }
        pendingPlayRequest = false
        requestPlay(target, fromBeginning: false, fromPlayButton: true)
    }

    /// `fromPlayButton` preserves the focus-restoration origin flag the trigger sites set. Play starts
    /// the version the page shows; the picker is the version button's job now (Sodalite#139).
    private func requestPlay(_ episode: MediaItem, fromBeginning: Bool, fromPlayButton: Bool) {
        // Ordinary play is never a shuffle queue; drop any queue a prior
        // shuffle launch left behind so the launcher reuses single-item play.
        playQueue = []
        episodeAdvance = nil
        returnFocusEpisodeID = nil
        playItem = viewModel?.resolvedForPlayback(episode) ?? episode
        // A page in episode state still names the episode an earlier session left it on. A card
        // starts another one, and the page follows it as it follows the player's own switches, or
        // Play, the ring and the move on after a finish keep naming the old one (measured on the
        // Apple TV on 2026-12-11, with the ring on S2E2, focus on S2E3 and no advance after S2E3).
        if !fromPlayButton, let shown = selectedEpisode, shown.id != episode.id {
            selectedEpisode = episode
        }
        playFromBeginning = fromBeginning
        playOriginatedFromPlayButton = fromPlayButton
        showPlayer = true
    }

    private var displayItem: MediaItem {
        selectedEpisode ?? viewModel?.item ?? item
    }

    private var isShowingEpisode: Bool {
        selectedEpisode != nil
    }

    /// Synopsis overview. Slim-sourced episodes (Home/search) lack Overview until the detail fetch backfills it (seconds late on slow CDNs), so fall back to the matching episode-list entry (carries Overview) and the synopsis paints with the episode row (Sodalite#15).
    private var displayOverview: String? {
        if let overview = displayItem.overview, !overview.isEmpty {
            return overview
        }
        if let id = selectedEpisode?.id,
           let match = viewModel?.episodes.first(where: { $0.id == id }),
           let overview = match.overview, !overview.isEmpty {
            return overview
        }
        return nil
    }

    /// Whether a synopsis can still arrive for whatever the page is showing. The hero teaser and the
    /// box below the fold reserve their space on exactly this value, so the two cannot drift apart
    /// and reserve for different states.
    private var overviewMayStillLand: Bool {
        guard let vm = viewModel else { return true }
        guard isShowingEpisode else { return !vm.hasFullDetail }
        guard let episode = selectedEpisode else { return false }
        // Mirrors the enrichment trigger: an episode already carrying streams is fully detailed, so
        // a missing overview is final (Sodalite#15).
        return episode.awaitsMediaDetail
            && !settledEpisodeDetailIDs.contains(episode.id)
    }

    var body: some View {
        ZStack {
            // Solid black behind the spinner; backdrop held back until content is ready to crossfade over it.
            Color.black.ignoresSafeArea()

            if let vm = viewModel, !vm.isLoading {
                DetailBackdrop(
                    imageURL: backdropURL,
                    posterFallbackURL: vm.heroPosterURL(for: vm.item)
                )
                    .id(backdropURL?.absoluteString ?? "empty")
                    .ignoresSafeArea()
                    .transition(.opacity)
            }

            if let vm = viewModel, !vm.isLoading {
                contentOverlay(vm: vm)
                    .refreshesPage("series", isUncovered: !showPlayer && metadataEditorTarget == nil && !isPresentingDeleteSheet) { _ in
                        await vm.refreshInPlace()
                        refreshSelectedEpisodeState(from: vm)
                    }
            } else {
                // Centred spinner; gating on isLoading avoids the field-fill repaint storm (play title + subtitle + progress all change in a 300ms window) and lands the user on one finished render.
                ZStack {
                    ProgressView()
                    // Invisible focus anchor, else Menu on the loading screen propagates past the nav stack and quits the app instead of popping back.
                    Button("") { dismiss() }
                        .opacity(0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            }
        }
        .animation(didSettleIn ? .easeInOut(duration: 0.25) : nil, value: viewModel?.isLoading)
        // Menu returns to the series state rather than dismissing the page (Sodalite#146). The page
        // swaps its header for an episode rather than pushing a screen, so tvOS had nothing to pop
        // and Menu went straight past it to the detail cover: opening an episode cost the whole show
        // page to get back out of.
        //
        // Only when a series state is actually BEHIND this one. An episode opened from Continue
        // Watching arrives with the page already in the episode state, and intercepting there put a
        // series page the viewer never asked for between them and Home, which is one press more than
        // before (Vincent, device, 2026-09-14).
        //
        // Via the nil-passing helper, because an empty closure would swallow the press that has to
        // reach the cover or the navigation stack behind it (Sodalite#140).
        .onExitCommandIfEnabled(isShowingEpisode && episodeOrigin.hasSeriesStateBehind, perform: closeEpisodeState)
        // iPhone portrait respects the safe area so detail content is not clipped under the status
        // bar; the backdrop keeps its own .ignoresSafeArea() to stay full-bleed. tvOS/iPad full-bleed.
        .ignoresSafeArea(when: !isPhonePortrait)
        .hidesToolbarBackground()
        .downloadRungDialog(target: $downloadTarget)
        .onChange(of: showPlayer) { _, isShowing in
            guard !isShowing else { return }
            streamFromServer = false
            // The pick was for that start. What the viewer chose then lives in track memory, and a
            // Resume must not override a change made in the player since (Sodalite#250).
            trackPick = TrackPickSelection()
        }
        .overlay {
            if let userID = sessionUserID {
                PlayerLauncher(
                    isPresented: $showPlayer,
                    item: playItem,
                    startFromBeginning: playFromBeginning || (playItem.flatMap { viewModel?.wasMarkedPlayedInSession($0) } ?? false),
                    playbackService: session.backend.playback,
                    backend: session.backend,
                    itemService: session.backend.items,
                    userID: userID,
                    preferences: dependencies.playbackPreferences,
                    trackMemory: dependencies.trackSelectionMemory,
                    spoilerPolicy: dependencies.spoilerPolicy(userID: appState.activeUser?.id),
                    cachedPlaybackInfo: viewModel?.cachedPlaybackInfo,
                    preferredMediaSourceID: versionSelection.preferredSourceID(for: playItemMedia),
                    launchTrackPick: playOriginatedFromPlayButton ? playItemMedia.flatMap {
                        trackPick.resolved(for: $0, source: versionSelection.resolvedSource(for: $0))
                    } : nil,
                    playQueue: playQueue,
                    localDownload: streamFromServer ? nil : playItem.flatMap { dependencies.downloadStore.completedItem($0.id) },
                    downloadStore: dependencies.downloadStore
                )
                .allowsHitTesting(false)
            }
        }
        // task(id:), NOT onChange: onChange only sees transitions, and on a cold launch the play
        // target can already be resolved when this view first renders (the deep-link resolver
        // waits for the session and fetches ahead of it), leaving nothing to transition to.
        .task(id: autoPlayTargetKey) {
            maybeAutoPlay()
            maybePendingPlay()
        }
        // Sodalite#250: the show page's Play target is a slim list entry, so Version and Audio &
        // Subtitles had nothing to offer there until its detail arrives. The view model caches it,
        // so the episode panel opening on the same episode does not fetch it again.
        .task(id: viewModel.flatMap { playTarget(vm: $0)?.id }) {
            guard let vm = viewModel, let target = playTarget(vm: vm), target.awaitsMediaDetail,
                  playTargetDetail?.id != target.id else { return }
            let detail = await vm.enrichedEpisode(for: target)
            if playTarget(vm: vm)?.id == detail.id, !detail.awaitsMediaDetail {
                playTargetDetail = detail
            }
        }
        // AE#579, see hdr10PlusProbeKey: asked for the episode on screen, once per version.
        .task(id: hdr10PlusProbeKey) {
            guard isShowingEpisode else { return }
            let episode = displayItem
            await dependencies.hdr10PlusProbeStore.probeIfNeeded(
                item: episode,
                sourceID: versionSelection.preferredSourceID(for: episode))
        }
        .youTubeTrailerPresentation($youTubeTrailer)
        .detailMorePanel(morePanel)
        .onChange(of: focusedAction) { _, action in
            morePanel.rowFocusChanged(inRow: action != nil)
        }
        .menuPresentation(item: $ratingPrompt) { prompt in
            RatingPickerSheet(
                rating: currentRating(for: prompt),
                tintColor: dependencies.appearancePreferences.effectiveTint(
                    isSupporter: dependencies.storeKitService.isSupporter
                )
            ) { value in
                ratingPrompt = nil
                guard let vm = viewModel else { return }
                if prompt.itemID == vm.item.id {
                    Task { await vm.setRating(value) }
                } else if let episode = ratedEpisode(for: prompt, vm: vm) {
                    Task { await vm.setEpisodeRating(episode, rating: value) }
                }
            }
        }
        .menuPresentation(item: $trackChoice) { choice in
            TrackPickerSheet(
                choice: choice,
                tintColor: dependencies.appearancePreferences.effectiveTint(
                    isSupporter: dependencies.storeKitService.isSupporter
                )
            ) { trackPick = $0 }
        }
        .menuPresentation(item: $versionChoice) { choice in
            VersionPickerSheet(
                sources: choice.sources,
                tintColor: dependencies.appearancePreferences.effectiveTint(
                    isSupporter: dependencies.storeKitService.isSupporter
                ),
                selectedID: choice.selectedID,
                order: dependencies.playbackPreferences.versionOrder
            ) { source in
                versionPick.choose(source, for: choice.item)
                versionChoice = nil
            }
        }
        .onChange(of: showPlayer) { _, isPlaying in
            if !isPlaying {
                // Restore focus to the control the user used (Play button vs episode card). Two-step write (nil then target) forces a real transition (same-value write is a no-op); DispatchQueue.main.async batches the second write into the same render cycle so no intermediate no-focus flash.
                if playOriginatedFromPlayButton {
                    playButtonFocused = false
                    DispatchQueue.main.async {
                        playButtonFocused = true
                    }
                } else if let ep = playItem {
                    // Sodalite#230: the stop already moved the page past this episode, so the card
                    // to come back to is the successor, the one Play now starts.
                    let targetID = episodeAdvance.flatMap { $0.from == ep.id ? $0.to : nil } ?? ep.id
                    // Scroll back to the episode row first, else modal-dismiss restoration + the nil-flicker transition leave the outer ScrollView pinned at the top.
                    if let proxy = episodeRowScrollProxy {
                        withAnimation(.easeInOut(duration: 0.3)) {
                            proxy.scrollTo("episodeRow", anchor: .top)
                        }
                    }
                    // The session may have walked several episodes past the card it was started
                    // from, and that card is the one the row is still parked on, so the target is
                    // off-row and unrendered. A focusedEpisodeID write for an unrendered card is a
                    // silent no-op, hence the same scroll-then-focus route the season bridge takes.
                    // The nil write first is the two-step that forces a real transition; its own
                    // effect on the aim is overwritten on the line below on purpose.
                    focusedEpisodeID = nil
                    episodeAim.sessionMoved(to: targetID)
                    returnFocusEpisodeID = targetID
                    pendingEpisodeFocusIsReturn = true
                    pendingEpisodeFocus = targetID
                    let target = targetID
                    deferOnMain(by: 0.6) {
                        LogTap.shared.note("[EpisodeRow] player_return target=\(target) focused=\(focusedEpisodeID ?? "nil")")
                    }
                }
                episodeRowFollowID = nil
                playItem = nil
                playOriginatedFromPlayButton = false
            }
        }
        // AppRouter bumps this on every deep-link arrival so a TopShelf tap on a different item tears down the active player session and surfaces the new detail sheet cleanly.
        .onChange(of: appState.requestPlayerDismissal) { _, _ in
            if showPlayer { showPlayer = false }
        }
        // The session switched episodes behind the modal (auto-advance, queue, season picker). Follow
        // it, else leaving the player drops the user back on the episode they STARTED three episodes
        // ago. Foreign series (a shuffle queue crossing shows) are not ours to display.
        .onReceive(NotificationCenter.default.publisher(for: .playerDidSwitchItem)) { note in
            guard let episode = note.userInfo?[PlayerItemSwitchKey.item] as? MediaItem,
                  episode.seriesId == item.id else { return }
            playItem = episode
            episodeOrigin.playerAdvanced(fromSeriesState: selectedEpisode == nil)
            selectedEpisode = episode
            // The row's memory still names the card the player was started from, ten auto-advances
            // ago. Move it along with the session, else every entry into the row (the return from
            // the player included) aims at the episode that was started rather than the one watched.
            episodeAim.sessionMoved(to: episode.id)
            // Meant to scroll the row along while nobody looks at it, but the page's onChange handlers
            // do not run under the player: on the Apple TV this scroll, the ring and the new Next Up
            // all landed in the same pass as the return (measured 2026-12-11). The return's own
            // scroll-then-focus is what lands on the card; this only repeats it.
            episodeRowFollowID = episode.id
            // Rolled into the next season: its episode row has to be loaded or the focus restore on
            // dismiss has no card to land on.
            if let seasonID = EpisodeSuccession.seasonID(of: episode, in: viewModel?.seasons ?? []),
               viewModel?.selectedSeasonID != seasonID {
                Task { await viewModel?.loadEpisodes(seasonID: seasonID) }
            }
        }
        // The player continued on the item that replaced the one it was asked to play (a *arr upgrade
        // rewrote the file, so the library minted a new id). Swap the corpse out of the lists here, else
        // the next tap on that episode fails exactly the same way.
        .onReceive(NotificationCenter.default.publisher(for: .libraryItemDidReplace)) { note in
            guard let staleID = note.userInfo?[LibraryItemReplacementKey.staleID] as? String,
                  let replacement = note.userInfo?[LibraryItemReplacementKey.item] as? MediaItem,
                  replacement.seriesId == item.id else { return }
            viewModel?.applyItemReplacement(staleID: staleID, newItem: replacement)
            if playItem?.id == staleID { playItem = replacement }
            if selectedEpisode?.id == staleID { selectedEpisode = replacement }
        }
        // Posted once Jellyfin confirms the stop position. Patch resume position in place from the payload (race-free) across every in-memory holder including view-side selectedEpisode (issue #24). refreshResumePosition only reconciles played/next-up; the patch is re-applied after so a stale cached re-fetch can't regress the just-played position.
        .onReceive(NotificationCenter.default.publisher(for: .playbackProgressDidChange)) { note in
            let itemID = note.userInfo?[PlaybackProgressKey.itemID] as? String
            let position = note.userInfo?[PlaybackProgressKey.position] as? Duration
            let seriesID = note.userInfo?[PlaybackProgressKey.seriesID] as? String
            Task { @MainActor in
                guard let vm = viewModel else { return }
                // Read before the patch, which turns a finish into "watched, no position", a state a
                // page opened on a watched episode is also in.
                let finished = finishedSelectedEpisode(itemID: itemID, position: position)
                let successor = await vm.handlePlaybackStop(
                    itemID: itemID, position: position, seriesID: seriesID,
                    patchView: { patchSelectedEpisodePosition(itemID: itemID, position: position) },
                    beforeRefresh: { await advancePastFinishedEpisode(finished) }
                )
                // After the refresh, which re-fetches the season it started on and would put that
                // list back over the one loaded here.
                if let successor, let seasonID = EpisodeSuccession.seasonID(of: successor, in: viewModel?.seasons ?? []),
                   viewModel?.selectedSeasonID != seasonID {
                    await viewModel?.loadEpisodes(seasonID: seasonID)
                }
                if let finished, let successor {
                    focusSuccessorCard(finished: finished, successor: successor)
                }
            }
        }
        .navigationDestination(item: $navigateToItem) { item in
            DetailRouterView(item: item)
                .detailCoverPush()
        }
        .navigationDestination(item: $navigateToPerson) { route in
            PersonDetailView(
                personID: route.tmdbID,
                jellyfinPersonID: route.jellyfinPersonID,
                personName: route.name,
                sourceTMDBID: route.sourceTMDBID
            )
                .detailCoverPush()
        }
        .menuPresentation(isPresented: $showSeerrRequestSheet, panel: .plain) {
            if let draft = seerrRequestDraft, let vm = viewModel {
                SeerrRequestSheet(
                    draft: draft,
                    title: vm.item.name,
                    subtitle: vm.item.productionYear.map(String.init),
                    status: { vm.seerrSeasonStatus($0) },
                    onSubmitted: {
                        showSeerrRequestSheet = false
                        NotificationCenter.default.post(name: .seerrRequestsDidChange, object: nil)
                        Task { await vm.refreshSeerrDetail() }
                    },
                    onCancel: { showSeerrRequestSheet = false }
                )
            }
        }
        .navigationDestination(item: $navigateToSeerrRequest) { media in
            CatalogDetailView(media: media)
                .detailCoverPush()
        }
        .onAppear {
            if viewModel == nil, let userID = sessionUserID {
                selectedEpisode = initialEpisode
                viewModel = DetailViewModel(
                    item: item,
                    itemService: session.backend.items,
                    imageService: dependencies.artworkService,
                    userID: userID,
                    libraryService: session.backend.library,
                    playbackService: session.backend.playback,
                    seerrMediaService: catalogSimilarService,
                    ratingsService: ratingsService,
                    initialEpisode: initialEpisode,
                    streamingQuality: { [dependencies] in dependencies.playbackPreferences.defaultStreamingQuality() },
                    preloadsStreams: { [dependencies, serverID = session.server?.id] in
                        dependencies.streamPreload.preloads(serverID: serverID)
                    },
                    vodSegmentDuration: { [dependencies] in
                        dependencies.playbackPreferences.networkBufferDepth.vodSegmentDuration
                    }
                )
                viewModel?.trakt = dependencies.trakt
                Task {
                    await viewModel?.loadFullDetail()
                    updateBackdropURL()
                }
                // Episode deep-link paints with isLoading already false, so the false-transition that normally seeds the backdrop + pushes focus never fires; do both here.
                if initialEpisode != nil {
                    updateBackdropURL()
                    deferOnMain(by: 0.1) {
                        playButtonFocused = true
                    }
                }
            }
            // Open the animation gate once the cover's present transition has settled.
            deferOnMain(by: 0.35) { didSettleIn = true }
        }
        .onChange(of: viewModel?.isLoading) { _, _ in
            updateBackdropURL()
        }
        // Play is where a detail page opens, and HOW it gets there is the whole question
        // (Sodalite#146 round 2). It used to be a deferred `@FocusState` write once `isLoading`
        // flipped, which is a focus MOVE, and a move is what makes tvOS scroll the newly focused
        // control into its preferred place: about 180 pt above the bottom edge, against the 64 pt the
        // page reserves, which is the 116 pt the page was found resting at. `defaultFocus` is the
        // same destination without the move: it names where focus BELONGS when this subtree is first
        // evaluated, so there is no arrival to scroll to.
        //
        // It also explains why the defect came and went. A push racing the first focus evaluation is
        // either redundant or a move, depending on which lands first, and that is decided by how fast
        // the detail fetch returns.
        .defaultFocus($playButtonFocused, true)
        .onChange(of: selectedEpisode?.id) { _, newID in
            updateBackdropURL()
            // Episode lists are slim (no MediaStreams/MediaSources, or placeholder sources on a lazy server); on opening into episode mode pull full detail and swap in (same id) so the TechInfoBox and the version button see the real files.
            guard let newID, let vm = viewModel,
                  let episode = selectedEpisode, episode.id == newID,
                  episode.awaitsMediaDetail else { return }
            Task {
                let enriched = await vm.enrichedEpisode(for: episode)
                if selectedEpisode?.id == enriched.id {
                    selectedEpisode = enriched
                }
                // Settled either way (enrichedEpisode returns the input on failure): release the synopsis placeholder so it can't sit empty forever.
                settledEpisodeDetailIDs.insert(episode.id)
            }
        }
        .menuPresentation(isPresented: $isPresentingMoreDetails, panel: .plain) {
            DetailMoreOverlay(
                title: dependencies.spoilerPolicy(userID: appState.activeUser?.id).displayName(of: displayItem),
                // Veiled stays veiled: the reader is not a way around the spoiler rule, and the box
                // below the fold is where it gets lifted.
                synopsis: SpoilerReveal.isHidden(displayItem, dependencies: dependencies, appState: appState)
                    ? nil : displayOverview,
                facts: techFacts(),
                versionLabel: TechFacts.versionSubtitle(
                    for: displayItem,
                    sourceID: versionSelection.preferredSourceID(for: displayItem)
                ),
                isPresented: $isPresentingMoreDetails
            )
        }
        .alert(
            viewModel?.isPlayed == true
                ? "detail.markUnwatched.confirm.title"
                : "detail.markWatched.confirm.title",
            isPresented: $isConfirmingPlayedChange,
            presenting: viewModel
        ) { vm in
            Button(vm.isPlayed ? "detail.markUnwatched" : "detail.markWatched") {
                Task { await vm.togglePlayed() }
            }
            Button("common.cancel", role: .cancel) {}
        } message: { vm in
            // No message rather than an invented one when the server sent no count: the title alone
            // still names the scope, and a number the client guessed at would be the one part of
            // this alert a viewer could not check.
            if let episodes = vm.item.recursiveItemCount, episodes > 0 {
                Text(
                    vm.isPlayed
                        ? "detail.markUnwatched.confirm.message \(episodes) \(vm.item.name)"
                        : "detail.markWatched.confirm.message \(episodes) \(vm.item.name)"
                )
            }
        }
        .menuPresentation(isPresented: $isPresentingDeleteSheet, panel: .plain, onDismiss: {
            if popAfterSheetDismiss {
                popAfterSheetDismiss = false
                dismiss()
            }
        }) {
            if let vm = viewModel { deletionSheet(vm: vm) }
        }
        .menuPresentation(item: $metadataEditorTarget, panel: .plain) { target in
            metadataEditor(target)
        }
    }

    @ViewBuilder
    private func metadataEditor(_ target: MetadataEditorTarget) -> some View {
        if let editor = session.metadataEditor(activeUser: appState.activeUser), let userID = sessionUserID {
            MetadataEditorSheet(
                model: MetadataEditorModel(itemID: target.id, kind: target.kind, displayTitle: target.title,
                                           backend: editor, userID: userID),
                onFinished: { handleMetadataEdit($0, target: target) }
            )
        }
    }

    private func handleMetadataEdit(_ outcome: MetadataEditOutcome, target: MetadataEditorTarget) {
        let serverID = session.server?.id ?? appState.activeServer?.id
        guard let vm = viewModel else { return }
        // See MovieDetailView: a Silo Identify that moved the show closes its page.
        if case .matched(let itemID) = outcome, itemID != target.id {
            MetadataEditAftermath.announce(serverID: serverID)
            dismiss()
            return
        }
        Task {
            if case .refreshQueued = outcome {
                try? await Task.sleep(for: MetadataEditAftermath.refreshSettleDelay)
            }
            MetadataEditAftermath.announce(serverID: serverID)
            if target.kind == .episode {
                guard let episode = selectedEpisode, episode.id == target.id,
                      let fresh = await vm.reloadEpisodeAfterMetadataEdit(episode),
                      selectedEpisode?.id == fresh.id else { return }
                selectedEpisode = fresh
            } else {
                await vm.reloadAfterMetadataEdit()
            }
        }
    }

    /// The page holds its own copy of the episode it shows; watched and position follow the fresh list.
    private func refreshSelectedEpisodeState(from vm: DetailViewModel) {
        guard var episode = selectedEpisode,
              let state = vm.episodes.first(where: { $0.id == episode.id })?.userState,
              state != episode.userState else { return }
        episode.applyUserState(state)
        selectedEpisode = episode
    }

    private func deletionSheet(vm: DetailViewModel) -> some View {
        let popDetail = dismiss
        return MediaDeletionSheet(
            mode: .series(
                itemID: vm.item.id,
                tmdbID: vm.item.tmdbID,
                title: vm.item.name,
                seasons: deletionSeasonOptions(from: vm.seasons)
            ),
            onConfirm: { request in
                let outcome = await DetailDeletion.run(
                    serverID: appState.activeServer?.id,
                    cascadedToArrStack: request.cascadeToArrStack && request.deleteEntireSeries,
                    popsWhenRemoved: request.deleteEntireSeries,
                    assumesPartialRemoval: !request.deleteEntireSeries,
                    pop: { popDetail() },
                    refreshAfterRemoval: {
                        // Seasons-only: refresh so deleted season tabs drop out instead of lingering until reopen.
                        await vm.refreshSeasons()
                        // The open episode panel is the view's own state, decoupled from the
                        // VM's next-up tracking refreshSeasons() just reconciled: if its
                        // season just went, Play would otherwise still read from a deleted
                        // episode (Audit 2026-09-25 BROWSE-7).
                        if let seasonID = selectedEpisode?.seasonId,
                           !vm.seasons.contains(where: { $0.id == seasonID }) {
                            selectedEpisode = nil
                        }
                    }
                ) {
                    if request.deleteEntireSeries {
                        try await dependencies.mediaDeletionService.deleteSeries(
                            itemID: vm.item.id,
                            tmdbID: vm.item.tmdbID,
                            cascadeToArrStack: request.cascadeToArrStack
                        )
                    } else {
                        try await dependencies.mediaDeletionService.deleteSeasons(
                            seasonItemIDs: request.seasonItemIDs,
                            cascadeToArrStack: false
                        )
                    }
                }
                // Partial: the series is gone, the warning stays up, the page follows the sheet out.
                if request.deleteEntireSeries, case .partialSuccess = outcome { popAfterSheetDismiss = true }
                return outcome
            }
        )
    }

    private func updateBackdropURL() {
        backdropURL = resolvedBackdropURL(maxWidth: ImageWidth.fullBleed)
        tallBackdropURL = resolvedBackdropURL(maxWidth: ImageWidth.tallHero)
    }

    private func resolvedBackdropURL(maxWidth: Int) -> URL? {
        // Always the series backdrop (higher-res than the per-episode thumbnail, and dodges corrupt episode thumbnails). On an episode deep-link the series stub has no backdrop tags yet, so fall back to the episode's parent-series tags (same image) to paint on the first frame.
        guard let viewModel else { return nil }
        if let url = viewModel.backdropURL(for: viewModel.item, maxWidth: maxWidth) {
            return url
        } else if let episode = selectedEpisode {
            // Sodalite#50: this fallback would otherwise take the episode's OWN backdrop first and
            // paint it full bleed. While veiled, go straight to the parent series art.
            return SpoilerReveal.isHidden(episode, dependencies: dependencies, appState: appState, surface: .artwork)
                ? dependencies.artworkService.parentBackdropURL(for: episode, maxWidth: maxWidth)
                : viewModel.backdropURL(for: episode, maxWidth: maxWidth)
        }
        return nil
    }

    /// The whole scrolling page. Extracted from `body` because the type checker gave up on it as one
    /// expression once the overlay took another argument, which is the usual signal that a SwiftUI
    /// body has grown past what it should hold. Same shape MovieDetailView already has.
    @ViewBuilder
    private func contentOverlay(vm: DetailViewModel) -> some View {
        DetailContentOverlay(
            heroImageURL: backdropURL,
            heroPosterURL: vm.seriesHeroPosterURL(for: vm.item, episode: initialEpisode),
            heroTallImageURL: tallBackdropURL,
            portraitHero: true,
            hero: {
            // Series logo, both modes (episode has none); observes the VM so it appears once an episode deep-link's series stub loads its images, no scroll needed.
            DetailHeroLogo(viewModel: vm)
        }, primary: {
            // Glass panel + action buttons as the bottom-aligned first-page block (Sodalite#15 round 6), kept one unit so the id-rebuild and episode crossfade cover both.
            VStack(alignment: .leading, spacing: 24) {
                glassPanel(vm: vm)
                    .id(Self.pageTopAnchor)
                actionButtonRow(vm: vm)
                if isPhonePortrait { heroSynopsis }
                // See MovieDetailView: with this line below the fold the page measures ~30 pt of
                // content down there, the trailing chrome adds 200, and tvOS scrolls 116 pt to park
                // the focused Play button. Up here the block measures zero, the chrome goes with it,
                // and the page is exactly one viewport and cannot be scrolled (Sodalite#146 round 2).
                if !hasBelowFoldSections(vm: vm), let caption = techFacts().caption {
                    DetailFileCaption(caption: caption)
                        .padding(.horizontal, -metrics.rowInset)
                }
            }
            .padding(.horizontal, metrics.rowInset)
            // Keyed on item + load state only, NOT genre count: on an instant-paint episode deep-link the series genres land post-paint, flipping the count rebuilt the panel and broke scroll-to-top back to Play. Genres fill in via in-place diff.
            .id("\(vm.item.id)-\(vm.isLoading)")
            .animation(.easeInOut(duration: 0.3), value: selectedEpisode?.id)
        }) {
            // Captured proxy lets player-dismiss scroll the outer ScrollView back to the episode row, else tvOS's scroll-focus-into-view runs against a not-yet-rendered state and jumps to the top.
            ScrollViewReader { outerProxy in
                VStack(alignment: .leading, spacing: 40) {
                    // No synopsis block here any more (Sodalite#146). Three lines of it sit in the
                    // first viewport and the whole of it is behind More Details, so a third copy
                    // under the fold was the page saying the same thing twice with a focus stop
                    // between. The season bar is the first stop now, and the up-move out of it is
                    // handled the way #53 measured: the secondaries leave the focus engine while
                    // focus is not in the action row.
                    if !vm.seasons.isEmpty {
                        seasonSection(vm: vm)
                            .id("episodeRow")
                    } else if vm.isLoadingSeasons {
                        // getSeasons in flight: skeleton tabs + episode row so it isn't a blank gap on a slow CDN. Swapped for the real section once seasons arrive.
                        seasonSectionSkeleton(vm: vm)
                            .id("episodeRow")
                    }

                    // Sodalite#243. The `extras` folder inside a season folder belongs to that season,
                    // so it follows the season bar and sits right under its episodes, apart from the
                    // show's own extras further down.
                    if let season = vm.selectedSeason, !vm.selectedSeasonExtras.isEmpty {
                        TrailersAndExtrasRow(
                            localTrailers: [],
                            youTubeTrailers: [],
                            extras: vm.selectedSeasonExtras,
                            title: "detail.seasonExtras \(season.name)",
                            imageURLProvider: { dependencies.artworkService.episodeThumbnailURL(for: $0) },
                            fallbackURLProvider: { _ in vm.backdropURL(for: vm.item) },
                            onItemSelected: { playExtra($0) },
                            onYouTubeSelected: { _ in }
                        )
                        .id("seasonExtras-\(season.id)")
                    }

                    // Cast above Related (Sodalite#47): with the season/episode block over
                    // it, the cast row already sits far down the page for viewers who only
                    // want the people.
                    // Only the FIRST section below the fold redirects; see the movie page for the
                    // reasoning. Here the season block is almost always first, so these carry the
                    // flag for the show that has no seasons yet.
                    let seasonBlockIsFirst = !vm.seasons.isEmpty || vm.isLoadingSeasons
                    let hasCast = !(vm.item.people?.isEmpty ?? true)

                    if let people = vm.item.people, !people.isEmpty {
                        let cast = jellyfinCastMembers(
                            from: people,
                            imageService: dependencies.artworkService,
                            imageWidth: metrics.castImageWidth,
                            serverID: vm.item.serverID
                        )
                        MediaCastRow(
                            members: cast,
                            focusedID: $focusedCastID,
                            onSelect: { handlePersonTap($0) }
                        )
                        .onFocusMoveUp(active: !seasonBlockIsFirst) { playButtonFocused = true }
                        .onChange(of: focusedCastID) { _, newID in
                            aimFirstCastEntry(at: newID, in: cast)
                        }
                    }

                    // Sodalite#179 and #195. The show's trailers and extras, not an episode's, so
                    // they leave with the Trailer button when an episode takes the page.
                    let showsExtras = !isShowingEpisode && vm.hasTrailersOrExtras
                    if showsExtras {
                        TrailersAndExtrasRow(
                            localTrailers: vm.localTrailers,
                            youTubeTrailers: vm.remoteTrailers,
                            extras: vm.specialFeatures,
                            imageURLProvider: { dependencies.artworkService.episodeThumbnailURL(for: $0) },
                            fallbackURLProvider: { _ in vm.backdropURL(for: vm.item) },
                            onItemSelected: { playExtra($0) },
                            onYouTubeSelected: { trailer in
                                youTubeTrailer = trailer
                            }
                        )
                        .onFocusMoveUp(active: !seasonBlockIsFirst && !hasCast) { playButtonFocused = true }
                    }

                    if !vm.similarItems.isEmpty {
                        HorizontalMediaRow(
                            title: "detail.similar",
                            items: vm.similarItems,
                            imageURLProvider: { vm.posterURL(for: $0) },
                            onItemSelected: { navigateToItem = $0 },
                            cardStyle: .poster
                        )
                        .onFocusMoveUp(active: !seasonBlockIsFirst && !hasCast && !showsExtras) { playButtonFocused = true }
                    }

                    // Same split the search screen teaches: what the server has on top, what it
                    // would have to fetch below, under the header the catalog already uses.
                    if !vm.catalogSimilar.isEmpty {
                        SeerrHorizontalMediaRow(
                            title: "search.section.catalog",
                            items: vm.catalogSimilar,
                            onItemSelected: { navigateToSeerrRequest = $0 }
                        )
                        .onFocusMoveUp(active: !seasonBlockIsFirst && !hasCast && !showsExtras && vm.similarItems.isEmpty) {
                            playButtonFocused = true
                        }
                    }

                    // Sodalite#146: one non-focusable line closing the page with what the
                    // file actually is, in place of the strip that cost a third of a screen
                    // for the same facts. It follows the episode on screen. On a page with no
                    // sections at all it moves into the first viewport, see `hasBelowFoldSections`.
                    if hasBelowFoldSections(vm: vm), let caption = techFacts().caption {
                        DetailFileCaption(caption: caption)
                            .animation(.easeInOut(duration: 0.3), value: selectedEpisode?.id)
                    }
                }
                .onAppear {
                    episodeRowScrollProxy = outerProxy
                }
            }
        }
        .modifier(PageScrollProxyCapture(proxy: $pageScrollProxy))
        .transition(.opacity)
    }

    /// Trailers and extras are their own server items and always play from the start.
    private func playExtra(_ extra: MediaItem) {
        playItem = extra
        playFromBeginning = true
        playOriginatedFromPlayButton = false
        showPlayer = true
    }

    // MARK: - Glass Panel

    private func glassPanel(vm: DetailViewModel) -> some View {
        // Centred on the upright iPhone, like the logo above it and the buttons below.
        VStack(alignment: isPhonePortrait ? .center : .leading, spacing: 16) {
            // Panel title is the episode name in episode mode; the series root has none (logo lives in the hero slot, see DetailContentOverlay).
            if isShowingEpisode {
                Text(selectedEpisode.map { dependencies.spoilerPolicy(userID: appState.activeUser?.id).displayName(of: $0) } ?? "")
                    // Smaller in the upright iPhone's narrow column, where the large title ran to two
                    // lines and pushed Play off the first screen under the poster.
                    .font(isPhonePortrait ? .title3 : .largeTitle)
                    .fontWeight(isPhonePortrait ? .semibold : .bold)
                    .lineLimit(2)
                    .multilineTextAlignment(isPhonePortrait ? .center : .leading)
                    .frame(maxWidth: .infinity, alignment: isPhonePortrait ? .center : .leading)
            }

            // Metadata line with the series tagline set against it, in both modes so the episode
            // panel matches the root; genres and studios moved into More Details (Sodalite#146
            // round 2).
            DetailInfoRows(
                item: vm.item,
                hasFullDetail: vm.hasFullDetail
            ) {
                if isShowingEpisode {
                    // Single metadata line (runtime + series genres). S/E pair left the panel (Sodalite#15 round 6) since the play-button subtitle already carries it; keeps the episode panel at title + one line.
                    // The format pills join that line where it has the width, so the episode panel
                    // stays at title + one line. Portrait is the exception: the panel is one narrow
                    // column there and the pills pushed it past the screen edge (Sodalite#145,
                    // measured on the iPhone 2026-09-14).
                    if isPhonePortrait {
                        VStack(spacing: 8) {
                            episodeLine(vm: vm)
                            episodeBadges()
                        }
                    } else {
                        HStack(spacing: 12) {
                            episodeLine(vm: vm)
                            episodeBadges()
                        }
                    }
                } else {
                    ItemMetadataRow(
                        item: vm.item,
                        showRuntime: false,
                        extras: seasonCount(vm: vm),
                        externalRatings: vm.externalRatings,
                        awaitingExternalRatings: vm.isAwaitingExternalRatings
                    )
                }
            }

            // Sodalite#146: series synopsis in the series state, the episode's own in episode state,
            // which is what displayItem/displayOverview already resolve for the box below the fold.
            // The upright iPhone has it under the buttons instead.
            if !isPhonePortrait { heroSynopsis }
        }
        .frame(maxWidth: .infinity, alignment: isPhonePortrait ? .center : .leading)
        // The movie page's numbers: no panel on the upright iPhone (Blexbi), 30 everywhere else.
        .padding(isPhonePortrait ? 0 : 30)
        .background {
            if !isPhonePortrait {
                RoundedRectangle(cornerRadius: 20)
                    .fill(.ultraThinMaterial)
            }
        }
    }

    private var heroSynopsis: some View {
        DetailHeroSynopsis(
            text: displayOverview,
            isPending: overviewMayStillLand,
            spoilerItem: displayItem,
            onTap: openMoreDetails,
            expandsInPlace: isPhonePortrait
        )
    }

    /// Season count as a metadata segment, and no segment at all when the server gave none: a row
    /// handed an EmptyView still counts it as a segment and puts a separator in front, which left
    /// the line ending on a dot with nothing behind it.
    private func seasonCount(vm: DetailViewModel) -> [AnyView] {
        guard let count = vm.item.childCount, count > 0 else { return [] }
        return [AnyView(Text("detail.seasonCount \(count)"))]
    }

    @ViewBuilder
    private func episodeLine(vm: DetailViewModel) -> some View {
        if let line = episodeMetadataLine(vm: vm) {
            Text(line)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func episodeBadges() -> some View {
        let pills = formatBadgePills()
        if !pills.isEmpty {
            FormatBadgeRow(pills: pills)
        }
    }

    /// Sodalite#145. Episode mode only: a series root has no streams of its own, and a badge sampled
    /// from one episode would speak for the rest of them. Reads `displayItem`, so the pills follow
    /// the episode on screen and the version the tech strip below is describing.
    private func formatBadgePills() -> [String] {
        guard isShowingEpisode else { return [] }
        return FormatBadgeRow.pills(
            for: displayItem,
            sourceID: versionSelection.preferredSourceID(for: displayItem),
            enabled: dependencies.appearancePreferences.showDetailBadges,
            carriesHDR10Plus: dependencies.hdr10PlusProbeStore.carriesHDR10Plus(
                item: displayItem,
                sourceID: versionSelection.preferredSourceID(for: displayItem))
        )
    }

    /// AE#579, the episode state only: the probe follows the episode on screen, and a series root
    /// has no file to open. Keyed on the resolved source, because an episode opened from Home or
    /// search arrives slim and only grows its media sources when the detail fetch lands.
    private var hdr10PlusProbeKey: String {
        guard isShowingEpisode else { return "-" }
        let item = displayItem
        let source = item.version(id: versionSelection.preferredSourceID(for: item))
        return [item.id, source?.id ?? "-"].joined(separator: "|")
    }

    /// displayItem, so the episode state asks about the episode: the policy ignores a series, which
    /// is what keeps a show's own synopsis visible while its episodes are veiled.
    /// The More Details button's action, shared with a tap on the panel's synopsis teaser.
    private func openMoreDetails() {
        if isSynopsisVeiled {
            SpoilerReveal.reveal(displayItem, dependencies: dependencies, appState: appState)
        } else {
            isPresentingMoreDetails = true
        }
    }

    private var isSynopsisVeiled: Bool {
        SpoilerReveal.isHidden(displayItem, dependencies: dependencies, appState: appState)
    }

    /// Everything the page can say about the copy it is describing, for the reader and the caption
    /// line alike, so the two cannot describe different files. displayItem, so both follow the
    /// episode on screen.
    /// Whether anything below the fold is a section rather than the closing caption line. It decides
    /// where that line is drawn, and through it whether the page is scrollable at all. The season
    /// block counts while it is still loading: its skeleton holds the same room the real one will.
    private func hasBelowFoldSections(vm: DetailViewModel) -> Bool {
        !vm.seasons.isEmpty || vm.isLoadingSeasons
            || !(vm.item.people?.isEmpty ?? true)
            || (!isShowingEpisode && vm.hasTrailersOrExtras)
            || !vm.similarItems.isEmpty
            || !vm.catalogSimilar.isEmpty
    }

    private func techFacts() -> TechFacts {
        TechFacts.resolve(item: displayItem, sourceID: versionSelection.preferredSourceID(for: displayItem))
    }

    /// Episode panel's single metadata line, which is the episode's runtime and nothing else since
    /// the genres left the page (Sodalite#146 round 2): keeping them here would have been the one
    /// place they survived, on the state that has the least room for them. nil when there is no
    /// runtime, so the line collapses rather than drawing empty.
    private func episodeMetadataLine(vm: DetailViewModel) -> String? {
        guard let runtime = selectedEpisode?.runtime, runtime > .zero else { return nil }
        return runtime.durationDisplay
    }

    // MARK: - Action Buttons

    /// Button row below the glass panel, outside it (Sodalite#15 round 6) so the plate stays a compact metadata card; each GlassActionButton carries its own material so the row needs no plate.
    private func actionButtonRow(vm: DetailViewModel) -> some View {
        Group {
            if isPhonePortrait {
                VStack(spacing: 12) {
                    primaryActionButton(vm: vm)
                        .frame(maxWidth: .infinity)
                    // Centered, and wrapping to a second line rather than scrolling: a button-heavy
                    // series has more actions than one portrait line holds.
                    DetailActionRow(alignment: .center, balanced: true) {
                        secondaryActionButtons(vm: vm)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                DetailActionRow {
                    primaryActionButton(vm: vm)
                    secondaryActionButtons(vm: vm)
                        .focusSuppressed(focusedAction == nil && !morePanel.holdsRowOpen)
                }
            }
        }
    }

    private func primaryActionButton(vm: DetailViewModel) -> some View {
        GlassActionButton(
            title: playTitle(vm: vm),
            systemImage: "play.fill",
            isProminent: true,
            subtitle: playButtonSubtitle(vm: vm),
            progressFraction: playProgressFraction(vm: vm),
            // Spinner until a concrete play target: avoids the "Abspielen" → "Fortsetzen + S1, E5 · 12:34" repaint when getNextUp lands a few hundred ms after appear.
            isLoading: playTarget(vm: vm) == nil,
            // Never disabled: a series whose getNextUp outruns the 500ms snapshot deadline paints its
            // action row with Play disabled, and the row's auto-focus then lands on Shuffle while the
            // playButtonFocused push is dropped on the disabled button (Vincent, 2026-08-17).
            disablesWhileLoading: false,
            action: {
                let ep = playTarget(vm: vm)
                if let ep {
                    requestPlay(ep, fromBeginning: false, fromPlayButton: true)
                } else {
                    // Pressed while the target is still resolving: remember the intent instead of
                    // eating the press, the target-keyed task below launches it when it lands.
                    pendingPlayRequest = true
                }
            }
        )
        .focused($focusedAction, equals: .play)
        .focused($playButtonFocused)
    }

    // MARK: - Spoiler rule (Sodalite#50 follow-up)

    private func spoilerRuleTitle(_ rule: SpoilerSeriesRule) -> LocalizedStringKey {
        switch rule {
        case .hidden: "detail.spoiler.rule.hidden"
        case .shown: "detail.spoiler.rule.shown"
        case .standard: "detail.spoiler.rule.standard"
        }
    }

    private func spoilerRuleSymbol(_ rule: SpoilerSeriesRule) -> String {
        switch rule {
        case .hidden: "eye.slash"
        case .shown: "eye"
        case .standard: "gearshape"
        }
    }

    /// Checkmark on the active rule, its own symbol otherwise: the menu has to show where the show
    /// stands, not just what can be picked.
    private func spoilerRuleMenuItems(seriesID: String) -> [DetailMoreMenuItem] {
        let key = SpoilerPolicy.seriesKey(userID: appState.activeUser?.id ?? "", seriesID: seriesID)
        let current = dependencies.spoilerSeriesRules.rule(for: key)
        return SpoilerSeriesRule.allCases.map { rule in
            DetailMoreMenuItem(
                id: "\(rule)",
                title: spoilerRuleTitle(rule),
                systemImage: rule == current ? "checkmark" : spoilerRuleSymbol(rule),
                perform: { setSpoilerRule(rule, seriesID: seriesID) }
            )
        }
    }

    @ViewBuilder
    private func spoilerRuleMenu(seriesID: String) -> some View {
        ForEach(spoilerRuleMenuItems(seriesID: seriesID)) { item in
            Button { item.perform() } label: {
                Label(item.title, systemImage: item.systemImage)
            }
        }
    }

    private func setSpoilerRule(_ rule: SpoilerSeriesRule, seriesID: String) {
        guard let userID = appState.activeUser?.id else { return }
        dependencies.spoilerSeriesRules.set(
            rule,
            for: SpoilerPolicy.seriesKey(userID: userID, seriesID: seriesID)
        )
    }

    @ViewBuilder
    private func secondaryActionButtons(vm: DetailViewModel) -> some View {
            // First after Play, same as movie detail: the version belongs to the episode Play would
            // start, so it rides with playTarget and disappears with it (Sodalite#139). On the show
            // page it appears once the target's detail lands (Sodalite#250).
            if let target = playTarget(vm: vm).map(mediaDetail(for:)),
               VersionSelection.isOffered(for: target) {
                let sources = target.selectableVersions
                GlassActionButton(
                    title: "detail.version.button",
                    systemImage: "film.stack",
                    subtitle: versionSelection.resolvedSource(for: target).map(sources.distinguishingLabel),
                    alwaysShowsLabel: VersionSelection.labelStaysOpen,
                    action: {
                        versionChoice = VersionPickerChoice(
                            item: target,
                            sources: sources,
                            selectedID: versionSelection.resolvedSource(for: target)?.id
                        )
                    }
                )
                .focused($focusedAction, equals: .version)
            }

            // The tracks of that same version (Sodalite#250).
            if let target = playTarget(vm: vm).map(mediaDetail(for:)),
               let source = versionSelection.resolvedSource(for: target),
               TrackPickSelection.isOffered(for: source) {
                GlassActionButton(
                    title: "detail.tracks.button",
                    systemImage: "captions.bubble",
                    subtitle: trackPick.pillSubtitle(for: target, source: source),
                    alwaysShowsLabel: VersionSelection.labelStaysOpen,
                    action: {
                        trackChoice = TrackPickerChoice(item: target, source: source, selection: trackPick)
                    }
                )
                .focused($focusedAction, equals: .tracks)
            }

            // Shuffle whole series (server SortBy=Random scoped by series id). Hidden in the episode panel.
            if !isShowingEpisode {
                GlassActionButton(
                    title: "action.shuffle",
                    systemImage: "shuffle",
                    // Spinner on tap (VideoShuffleQueue.build lands a few hundred ms later), else the row sits inert until showPlayer flips.
                    isLoading: isShuffleLoading,
                    action: {
                        guard let userID = sessionUserID else { return }
                        let seriesID = vm.item.id
                        isShuffleLoading = true
                        Task {
                            let queue = await VideoShuffleQueue.build(
                                parentID: seriesID,
                                itemTypes: [.episode],
                                service: session.backend.library,
                                userID: userID
                            )
                            isShuffleLoading = false
                            guard let first = queue.first else { return }
                            playItem = first
                            playQueue = queue
                            playFromBeginning = true
                            playOriginatedFromPlayButton = true
                            showPlayer = true
                        }
                    }
                )
                .focused($focusedAction, equals: .shuffle)
            }

            // Restart-from-beginning when the play target carries progress (button reads "Resume"), mirroring MovieDetailView. playTarget covers both series root and episode panel.
            if let target = playTarget(vm: vm),
               vm.effectiveState(of: target).position > .zero {
                GlassActionButton(
                    title: "detail.replay",
                    systemImage: "arrow.counterclockwise",
                    action: {
                        requestPlay(target, fromBeginning: true, fromPlayButton: true)
                    }
                )
                .focused($focusedAction, equals: .replay)
            }

            // One button in one slot for both directions (Sodalite#217), so it keeps its identity
            // and its focus across the switch and the round trip is a press each way.
            // `tv`, not `xmark` (Sodalite#146): the glyph said "close this panel" while the
            // label said "show the series", and only one of the two is what pressing it does.
            if isShowingEpisode || playTarget(vm: vm) != nil {
                GlassActionButton(
                    title: isShowingEpisode ? "detail.showSeries" : "detail.showEpisode",
                    systemImage: isShowingEpisode ? "tv" : "play.tv",
                    alwaysShowsLabel: namesTheWayBack,
                    action: {
                        if isShowingEpisode {
                            closeEpisodeState()
                        } else if let target = playTarget(vm: vm) {
                            withAnimation(.easeInOut(duration: 0.3)) { selectedEpisode = target }
                            episodeOrigin.openedFromSeries()
                        }
                    }
                )
                .focused($focusedAction, equals: .goToShow)
            }

            if !isShowingEpisode && vm.hasTrailer {
                GlassActionButton(
                    title: "detail.trailer",
                    systemImage: "play.rectangle",
                    action: {
                        if let remote = vm.remoteTrailer {
                            youTubeTrailer = remote
                            return
                        }
                        Task {
                            if let trailer = await vm.loadTrailer() {
                                playItem = trailer
                                playFromBeginning = true
                                playOriginatedFromPlayButton = false
                                showPlayer = true
                            }
                        }
                    }
                )
                .focused($focusedAction, equals: .trailer)
            }

            if !isShowingEpisode, FavoritesAvailability.offersAction(dependencies.capabilities(for: vm.item)) {
                GlassActionButton(
                    title: vm.isFavorite ? "detail.unfavorite" : "detail.favorite",
                    systemImage: vm.isFavorite ? "heart.fill" : "heart",
                    action: { Task { await vm.toggleFavorite() } }
                )
                .focused($focusedAction, equals: .favorite)
            }

            if !isShowingEpisode {
                GlassActionButton(
                    title: vm.isPlayed ? "detail.markUnwatched" : "detail.markWatched",
                    systemImage: vm.isPlayed ? "checkmark.circle.fill" : "checkmark.circle",
                    action: { isConfirmingPlayedChange = true }
                )
                .focused($focusedAction, equals: .watched)
            }

            // Deliberately selectedEpisode, not playTarget: playTarget also resolves to an episode
            // while the panel is closed, so the series button would silently favorite an episode.
            if isShowingEpisode, let ep = selectedEpisode, FavoritesAvailability.offersAction(dependencies.capabilities(for: ep)) {
                GlassActionButton(
                    title: vm.isFavorite(ep) ? "detail.unfavorite" : "detail.favorite",
                    systemImage: vm.isFavorite(ep) ? "heart.fill" : "heart",
                    action: {
                        let target = !vm.isFavorite(ep)
                        Task { await vm.setEpisodeFavorite(ep, isFavorite: target) }
                    }
                )
                .focused($focusedAction, equals: .favorite)
            }

            if isShowingEpisode, let ep = selectedEpisode {
                GlassActionButton(
                    title: vm.isPlayed(ep) ? "detail.markUnwatched" : "detail.markWatched",
                    systemImage: vm.isPlayed(ep) ? "checkmark.circle.fill" : "checkmark.circle",
                    action: {
                        let target = !vm.isPlayed(ep)
                        Task { await vm.setEpisodePlayed(ep, isPlayed: target) }
                    }
                )
                .focused($focusedAction, equals: .watched)

                #if os(iOS)
                DownloadActionButton(item: ep, sourceID: versionSelection.preferredSourceID(for: ep), target: $downloadTarget)
                #endif
            }

            if !isShowingEpisode,
               appState.isSeerrConnected,
               let tmdbID = vm.item.tmdbID,
               (shouldShowSeerrRequest(for: vm.item) || vm.seasonTabs.contains(where: \.isAnnounced)) {
                GlassActionButton(
                    title: "detail.requestInSeerr",
                    systemImage: "tray.and.arrow.down",
                    action: {
                        openSeerrRequest(tmdbID: tmdbID, season: nil, vm: vm)
                    }
                )
                .focused($focusedAction, equals: .request)
            }

            DetailMoreButton(actions: moreActions(vm: vm), focus: $focusedAction, panel: morePanel)
    }

    /// The actions behind More, in panel order, for the show or the open episode. A row of a dozen
    /// icon-only pills could not be told apart without focusing each one, so what a viewer reaches
    /// for rarely sits here, labelled.
    private func moreActions(vm: DetailViewModel) -> [DetailMoreAction] {
        var actions: [DetailMoreAction] = []

        // Sodalite#48: Jellyfin keeps a rating per item, the series' own as well as each episode's.
        if !isShowingEpisode, dependencies.capabilities(for: vm.item).userRating {
            let label = vm.rating.map(RatingPickerSheet.label)
            actions.append(DetailMoreAction(
                id: .rating,
                title: vm.rating == nil ? "detail.rate" : "detail.rating",
                systemImage: vm.rating == nil ? "star" : "star.fill",
                trailing: label,
                pillSubtitle: label,
                perform: { ratingPrompt = RatingPrompt(itemID: vm.item.id) }
            ))
        }
        if isShowingEpisode, let ep = selectedEpisode, dependencies.capabilities(for: ep).userRating {
            let label = vm.rating(of: ep).map(RatingPickerSheet.label)
            actions.append(DetailMoreAction(
                id: .rating,
                title: vm.rating(of: ep) == nil ? "detail.rate" : "detail.rating",
                systemImage: vm.rating(of: ep) == nil ? "star" : "star.fill",
                trailing: label,
                pillSubtitle: label,
                perform: { ratingPrompt = RatingPrompt(itemID: ep.id) }
            ))
        }

        if !isShowingEpisode, vm.item.kind == .series, dependencies.trakt.isConnected {
            actions.append(.traktWatchlist(item: vm.item, trakt: dependencies.trakt))
        }

        // Shows the EFFECTIVE state for this series, so a press always reads as "do the other
        // thing"; the three explicit states live in the long-press menu.
        if !isShowingEpisode {
            let seriesID = vm.item.id
            let hidesNow = dependencies
                .spoilerPolicy(userID: appState.activeUser?.id)
                .effectiveHidesSeries(seriesID)
            actions.append(DetailMoreAction(
                id: .spoiler,
                title: hidesNow ? "detail.spoiler.show" : "detail.spoiler.hide",
                systemImage: hidesNow ? "eye" : "eye.slash",
                menu: spoilerRuleMenuItems(seriesID: seriesID),
                perform: { setSpoilerRule(hidesNow ? .shown : .hidden, seriesID: seriesID) }
            ))
        }

        // The page's only route to the full synopsis and the technical detail (Sodalite#146).
        // While the synopsis is veiled this is what lifts it, so the reader is never a way around
        // the spoiler rule (Sodalite#50). `eye.circle`, not `eye`: the spoiler rule above wears the
        // plain `eye`, and a one-off reveal and a standing setting should not share a face.
        actions.append(DetailMoreAction(
            id: .moreDetails,
            title: isSynopsisVeiled ? "spoiler.reveal" : "detail.moreDetails",
            systemImage: isSynopsisVeiled ? "eye.circle" : "info.circle",
            perform: { openMoreDetails() }
        ))

        // The show's metadata, or the open episode's.
        if session.offersMetadataEditor(for: displayItem.kind, activeUser: appState.activeUser) {
            let item = displayItem
            actions.append(DetailMoreAction(
                id: .editMetadata,
                title: "detail.editMetadata",
                systemImage: "pencil",
                perform: {
                    metadataEditorTarget = MetadataEditorTarget(id: item.id, kind: item.kind, title: item.name)
                }
            ))
        }

        // Delete last, matching MovieDetailView, so the destructive action sits furthest from Play.
        if canDelete(displayItem) && !isShowingEpisode {
            actions.append(DetailMoreAction(
                id: .delete,
                title: "detail.delete.button",
                systemImage: "trash",
                isDestructive: true,
                perform: { isPresentingDeleteSheet = true }
            ))
        }

        return actions
    }

    /// The rating the panel opens on: the series' own, or the episode's with this session's change applied.
    private func currentRating(for prompt: RatingPrompt) -> Double? {
        guard let vm = viewModel else { return nil }
        if prompt.itemID == vm.item.id { return vm.rating }
        return ratedEpisode(for: prompt, vm: vm).flatMap(vm.rating(of:))
    }

    private func ratedEpisode(for prompt: RatingPrompt, vm: DetailViewModel) -> MediaItem? {
        if let ep = selectedEpisode, ep.id == prompt.itemID { return ep }
        return vm.episodes.first { $0.id == prompt.itemID }
    }

    /// Patch the open episode panel's resume position when the played item is selectedEpisode (issue #24). selectedEpisode lives on the view not the VM, and playTarget prioritises it, so applyPlaybackPosition can't reach it. No-op unless the id matches.
    private func patchSelectedEpisodePosition(itemID: String?, position: Duration?) {
        guard let itemID, let position,
              selectedEpisode?.id == itemID else { return }
        selectedEpisode?.setResumePosition(position)
    }

    /// The episode the page shows, when this stop finished it. A stop on any other item, or one short
    /// of the watched threshold, leaves the page where it is.
    /// The stopped episode when the stop finished it: the one the page shows, or in series state the
    /// card of the row.
    private func finishedSelectedEpisode(itemID: String?, position: Duration?) -> MediaItem? {
        guard let itemID, let position else { return nil }
        let episode: MediaItem?
        if let selectedEpisode {
            episode = selectedEpisode.id == itemID ? selectedEpisode : nil
        } else {
            episode = viewModel?.episodes.first { $0.id == itemID }
        }
        guard let episode, episode.isFinished(byStopAt: position) else { return nil }
        return episode
    }

    /// Sodalite#230: the series state already moves on to next up after a finished episode, and the
    /// episode state kept offering Play Again on the one just watched. Move it to the next episode in
    /// disc order; after the last one there is none and Play Again stays.
    private func advancePastFinishedEpisode(_ finished: MediaItem?) async -> MediaItem? {
        guard let finished, let vm = viewModel,
              let next = await vm.successor(of: finished) else { return nil }
        // Episode state moves the page along. The player may have moved it on its own while the
        // lookup ran, and then the page already shows what it should. Series state keeps its hero;
        // its Play follows the landing rule, which lands on the same successor.
        if let shown = selectedEpisode {
            guard shown.id == finished.id else { return nil }
            withAnimation(.easeInOut(duration: 0.3)) { selectedEpisode = next }
        }
        episodeAim.sessionMoved(to: next.id)
        episodeAdvance = (from: finished.id, to: next.id)
        LogTap.shared.note("[EpisodeRow] advance from=\(finished.id) to=\(next.id) playTarget=\(playTarget(vm: vm)?.id ?? "nil")")
        return next
    }

    /// The player return already aimed focus at the finished episode's card before the stop moved the
    /// page on, so the ring and Play named the successor while focus sat on the old card or, once the
    /// row rebuilt under it, on nothing at all. Re-aim at the successor, after a season rollover has
    /// loaded its row. A return through Play keeps Play, which now starts the successor anyway.
    private func focusSuccessorCard(finished: MediaItem, successor: MediaItem) {
        guard !showPlayer,
              returnFocusEpisodeID == finished.id || returnFocusEpisodeID == successor.id,
              focusedEpisodeID == nil || focusedEpisodeID == finished.id,
              viewModel?.episodes.contains(where: { $0.id == successor.id }) == true else { return }
        returnFocusEpisodeID = successor.id
        LogTap.shared.note("[EpisodeRow] advance_refocus from=\(finished.id) to=\(successor.id)")
        pendingEpisodeFocusIsReturn = true
        pendingEpisodeFocus = successor.id
    }

    /// What the launcher reads versions from. The page's pills belong to its Play and Restart buttons,
    /// so an episode card keeps the list entry it always played, even the card of the same episode.
    private var playItemMedia: MediaItem? {
        guard let playItem else { return nil }
        return playOriginatedFromPlayButton ? mediaDetail(for: playItem) : playItem
    }

    /// `episode` with its files: the fetched detail of the show page's play target when that is the
    /// episode asked about, the episode itself otherwise. For versions and tracks only.
    private func mediaDetail(for episode: MediaItem) -> MediaItem {
        guard episode.awaitsMediaDetail, let detail = playTargetDetail, detail.id == episode.id else { return episode }
        return detail
    }

    /// Single source of truth for which episode the play button acts on (playTitle/subtitle/progress + action all read this). Order: tapped selectedEpisode, currentEpisodeID match, getNextUp (lands before the full list), first loaded episode.
    private func playTarget(vm: DetailViewModel) -> MediaItem? {
        if let selectedEpisode { return selectedEpisode }
        if let id = vm.currentEpisodeID,
           let match = vm.playableEpisodes.first(where: { $0.id == id }) {
            return match
        }
        if let next = vm.nextUpEpisode { return next }
        return vm.playableEpisodes.first
    }

    /// Sodalite#146: the label is the state, and on a fresh target it also names the episode, which
    /// is the one thing the show hero has to say before the press. A special with no index numbers
    /// has no shorthand to name, and then the plain label stands.
    private func playTitle(vm: DetailViewModel) -> LocalizedStringKey {
        guard let target = playTarget(vm: vm) else { return "detail.play" }
        switch playState(for: target, vm: vm) {
        case .resume: return "detail.resume"
        case .again: return "detail.playAgain"
        case .fresh:
            let shorthand = episodeShorthand(for: target)
            return shorthand.isEmpty ? "detail.play" : "detail.play.episode.named \(shorthand)"
        }
    }

    /// Play-button subtitle: "S1, E5 · 42 min" when resuming, "S1, E5" on a re-watch, and nothing at
    /// all when fresh, because the title already named the episode. Time LEFT rather than the
    /// position reached, the same thing the bar above it and every card in the app say.
    private func playButtonSubtitle(vm: DetailViewModel) -> String? {
        guard let target = playTarget(vm: vm) else { return nil }
        guard playState(for: target, vm: vm) != .fresh || episodeShorthand(for: target).isEmpty else { return nil }

        var parts: [String] = []
        let episodeLabel = episodeShorthand(for: target)
        if !episodeLabel.isEmpty {
            parts.append(episodeLabel)
        }
        if vm.effectiveState(of: target).position > .zero,
           let remaining = target.resumeRemaining?.durationDisplay {
            parts.append(remaining)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Without focus nothing ever reveals the collapsed label, and the bare TV glyph was not read as
    /// the way back to the show (Sodalite#250).
    private var namesTheWayBack: Bool {
        #if os(tvOS)
        false
        #else
        isShowingEpisode
        #endif
    }

    /// Leaving the episode state. One function because Menu and the Go to Show button have to do
    /// the same thing (Sodalite#146); on tvOS Menu used to dismiss the whole detail cover from here,
    /// so a viewer who opened an episode lost the show page to get out of it.
    private func closeEpisodeState() {
        withAnimation(.easeInOut(duration: 0.3)) { selectedEpisode = nil }
        episodeOrigin.returnedToSeries()
    }

    private func playState(for target: MediaItem, vm: DetailViewModel) -> PlayActionState {
        let state = vm.effectiveState(of: target)
        return PlayActionState.resolve(position: state.position, isPlayed: state.isPlayed)
    }

    /// 0…1 progress into the target episode; nil when fresh or no run-time metadata so the button suppresses the overlay instead of drawing an empty bar.
    private func playProgressFraction(vm: DetailViewModel) -> Double? {
        guard let target = playTarget(vm: vm),
              case let position = vm.effectiveState(of: target).position, position > .zero,
              let total = target.runtime, total > .zero else {
            return nil
        }
        return min(1.0, max(0.0, position.ratio(to: total)))
    }

    private func episodeShorthand(for episode: MediaItem) -> String {
        EpisodeMetadataFormatter.seasonEpisode(season: episode.parentIndexNumber,
                                               episode: episode.indexNumber)
    }

    /// "Request in Seerr" only for series that may still grow (status "Continuing" vs "Ended"). Missing status stays permissive and shows the button.
    private func shouldShowSeerrRequest(for item: MediaItem) -> Bool {
        guard let status = item.seriesStatus else { return true }
        return status == .continuing
    }

    /// Where a move down into the cast row lands; see `MovieDetailView.aimFirstCastEntry` for why the
    /// geometric landing is arbitrary here and why only the first entry is corrected.
    private func aimFirstCastEntry(at newID: String?, in cast: [CastMember]) {
        guard let newID, !castEntryAimed else { return }
        castEntryAimed = true
        guard let first = cast.first?.id, newID != first else { return }
        DispatchQueue.main.async { focusedCastID = first }
    }

    /// Resolve a cast member to a TMDB person id and open the person page; inert when the server has no TMDB id.
    /// The series id, not the selected episode's: TMDB credits a person on the show (Sodalite#143).
    private func handlePersonTap(_ member: CastMember) {
        navigateToPerson = PersonRoute(
            member: member,
            sourceTMDBID: viewModel?.item.tmdbID ?? item.tmdbID
        )
    }

    // MARK: - Season Section

    /// The selected season's synopsis, when the library has one. The box and the focus routing read the same accessor, so an up-move can never be aimed at a box that is not on screen.
    /// Metadata providers often copy the series plot onto a single season, and the panel above
    /// already carries that text, so a season overview equal to the series one counts as none.
    private func seasonOverview(vm: DetailViewModel) -> String? {
        guard let overview = vm.selectedSeason?.overview?.trimmingCharacters(in: .whitespacesAndNewlines),
              !overview.isEmpty,
              overview != vm.item.overview?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return overview
    }

    /// Opens the episode state of this page, from the card's menu, its title on touch or the full synopsis.
    private func showEpisodeDetails(_ episode: MediaItem) {
        // The row's copy is slim, and the full detail loads only when the id changes. Assigning
        // the same episode again would drop its format badges for good.
        if selectedEpisode?.id != episode.id {
            withAnimation(.easeInOut(duration: 0.3)) {
                selectedEpisode = episode
            }
        }
        episodeOrigin.openedFromSeries()
        #if os(tvOS)
        // The context menu restores focus to the card on dismiss; flag it so the focusedEpisodeID observer bounces focus up to Play (a fixed delay lost the race against the restore). From the full synopsis focus returns to the synopsis box, no card is focused, and the delayed write moves it.
        pendingPlayFocusAfterMenu = true
        deferOnMain(by: 0.6) {
            guard pendingPlayFocusAfterMenu else { return }
            pendingPlayFocusAfterMenu = false
            playButtonFocused = false
            DispatchQueue.main.async { playButtonFocused = true }
        }
        #else
        // Touch has no focus engine, so the focus bounce above (the only thing that
        // scrolls the episode panel into view on tvOS) is inert here: the state flipped
        // correctly but the panel sits a viewport up and the tech info far below, so the
        // action read as a no-op. Scroll there explicitly instead. The defer rides out
        // the context menu's dismiss morph, which otherwise fights the scroll.
        scrollToEpisodePanel()
        #endif
    }

    /// The long-press menu on an episode card. A function because the two platforms attach it
    /// differently: only touch gets a preview, and only because of the ring (see the call site).
    @ViewBuilder
    private func episodeContextMenu(_ episode: MediaItem, vm: DetailViewModel) -> some View {
        Button {
            showEpisodeDetails(episode)
        } label: {
            Label("detail.episode.showDetails", systemImage: "info.circle")
        }

        // No Resume: a tap on the card already resumes it (Blexbi).
        Button {
            requestPlay(episode, fromBeginning: true, fromPlayButton: false)
        } label: {
            Label("detail.play", systemImage: "play.fill")
        }

        #if os(iOS)
        if dependencies.downloadManager != nil {
            if dependencies.downloadStore.completedItem(episode.id) != nil {
                Button {
                    streamFromServer = true
                    requestPlay(episode, fromBeginning: false, fromPlayButton: false)
                } label: {
                    Label("downloads.action.streamFromServer", systemImage: "network")
                }
            }
            if dependencies.downloadStore.item(episode.id) == nil {
                if dependencies.downloadAvailability(serverID: episode.serverID).showsAction {
                    Button {
                        // The row's episode is the slim list copy without MediaSources, so the dialog
                        // could not name the version it downloads. Pull the detail first, as the
                        // episode panel does.
                        Task {
                            let detailed = await viewModel?.enrichedEpisode(for: episode) ?? episode
                            downloadTarget = .item(detailed, sourceID: versionSelection.preferredSourceID(for: detailed))
                        }
                    } label: {
                        Label("downloads.action.download", systemImage: "arrow.down.circle")
                    }
                }
            } else if let manager = dependencies.downloadManager {
                Button(role: .destructive) {
                    Task { await manager.cancel(itemID: episode.id) }
                } label: {
                    Label(dependencies.downloadStore.completedItem(episode.id) != nil
                          ? "downloads.action.remove" : "downloads.action.cancel", systemImage: "trash")
                }
            }
        }
        #endif

        Button {
            let target = !vm.isPlayed(episode)
            Task { await vm.setEpisodePlayed(episode, isPlayed: target) }
        } label: {
            Label(
                vm.isPlayed(episode) ? "detail.markUnwatched" : "detail.markWatched",
                systemImage: vm.isPlayed(episode) ? "checkmark.circle.fill" : "checkmark.circle"
            )
        }

        if FavoritesAvailability.offersAction(dependencies.capabilities(for: episode)) {
            Button {
                let target = !vm.isFavorite(episode)
                Task { await vm.setEpisodeFavorite(episode, isFavorite: target) }
            } label: {
                Label(
                    vm.isFavorite(episode) ? "detail.unfavorite" : "detail.favorite",
                    systemImage: vm.isFavorite(episode) ? "heart.fill" : "heart"
                )
            }
        }

        if dependencies.capabilities(for: episode).userRating {
            Button {
                ratingPrompt = RatingPrompt(itemID: episode.id)
            } label: {
                Label("detail.rate", systemImage: vm.rating(of: episode) == nil ? "star" : "star.fill")
            }
        }

        // Sodalite#50. For an episode without a synopsis the box is
        // not focusable, so this is the only way to uncover its still.
        if SpoilerReveal.isHidden(episode, dependencies: dependencies, appState: appState) {
            Button {
                SpoilerReveal.reveal(episode, dependencies: dependencies, appState: appState)
            } label: {
                Label("spoiler.reveal", systemImage: "eye")
            }
        } else if SpoilerReveal.canHide(episode, dependencies: dependencies, appState: appState) {
            // Sodalite#222. Only for a reveal by hand: a watched or started episode stays visible.
            Button {
                SpoilerReveal.hide(episode, dependencies: dependencies, appState: appState)
            } label: {
                Label("spoiler.hideAgain", systemImage: "eye.slash")
            }
        }
    }

    /// One card, built once, so the row and the long-press preview cannot drift apart.
    private func episodeCard(_ episode: MediaItem, vm: DetailViewModel, playTargetID: String?) -> some View {
        EpisodeLandscapeCard(
            episode: episode,
            imageURL: dependencies.artworkService.episodeThumbnailURL(for: episode),
            isPlayTarget: playTargetID == episode.id,
            isFocused: focusedEpisodeID == episode.id,
            isPlayed: vm.isPlayed(episode),
            isFavorite: vm.isFavorite(episode),
            justMarkedPlayed: vm.wasMarkedPlayedInSession(episode)
        )
    }

    /// Where a move down into the episode row lands. Every entry path (the focus bridge, the one-shot redirect below it, the return from the player) reads this one resolver so they cannot aim at different cards.
    private func episodeEntryTarget(vm: DetailViewModel) -> String? {
        let ids = vm.episodes.map(\.id) + vm.extraEpisodes().map(\.item.id)
        return episodeAim.target(in: ids, currentEpisodeID: vm.currentEpisodeID)
    }

    /// Opens the request panel over this page, the same one the catalog page uses. A tap on an
    /// episode card names its season: that season alone starts ticked when it is worth asking for,
    /// otherwise the panel's own choice stands.
    private func openSeerrRequest(tmdbID: Int, season: Int?, vm: DetailViewModel) {
        let seasons = vm.requestableSeerrSeasons
        // Without Seerr's season list here (the Catalog tab hidden, or Seerr not answered yet) the
        // panel would open with nothing to tick; the catalog page loads its own.
        guard !seasons.isEmpty else {
            navigateToSeerrRequest = .stub(tmdbID: tmdbID, mediaType: .tv)
            return
        }
        let options: SeerrRequestOptions
        if let kept = seerrRequestOptions, kept.tmdbID == tmdbID {
            options = kept.options
        } else {
            options = SeerrRequestOptions()
            seerrRequestOptions = (tmdbID, options)
            Task { await options.load(service: dependencies.seerrServiceConfigService, mediaType: .tv) }
        }
        let draft = SeerrRequestDraft(mediaType: .tv, tmdbID: tmdbID, options: options)
        seerrRequestDraft = draft
        draft.seed(seasons: seasons, status: { vm.seerrSeasonStatus($0) })
        if let season, SeerrRequestDraft.isWorthRequesting(vm.seerrSeasonStatus(season)),
           seasons.contains(where: { $0.seasonNumber == season }) {
            draft.clearSelection()
            draft.toggle(season)
        }
        draft.error = nil
        showSeerrRequestSheet = true
    }

    /// A card for an episode only Seerr knows: focusable, so its synopsis can be read and the row
    /// stays walkable. It plays nothing; a press opens the request for its season.
    private func seerrEpisodeColumn(_ episode: MediaItem, still: URL?, vm: DetailViewModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                guard let tmdbID = vm.item.tmdbID else { return }
                openSeerrRequest(tmdbID: tmdbID, season: episode.parentIndexNumber, vm: vm)
            } label: {
                EpisodeLandscapeCard(
                    episode: episode,
                    imageURL: still,
                    isFocused: focusedEpisodeID == episode.id,
                    seerrBadge: SeerrSeasonSchedule.isUpcoming(episode, now: Date(), calendar: .current)
                        ? .upcoming : .notInLibrary
                )
            }
            .buttonStyle(EpisodeCardButtonStyle())
            .focused($focusedEpisodeID, equals: episode.id)
            #if os(tvOS)
            .onMoveCommand { direction in
                if direction == .up { focusUpFromEpisodeRow(vm: vm) }
            }
            #endif

            EpisodeSynopsisBox(
                episode: episode,
                text: episode.overview?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            )
        }
    }

    /// The selected season's synopsis, from a press on its tab: uncovered first while spoilers hide
    /// it, the whole text after that. Three lines show under the bar, and this is the way to the rest.
    private func openSeasonSynopsis(vm: DetailViewModel) {
        guard let season = vm.selectedSeason, let text = seasonOverview(vm: vm) else { return }
        if SpoilerReveal.isHidden(season, dependencies: dependencies, appState: appState) {
            SpoilerReveal.reveal(season, dependencies: dependencies, appState: appState)
        } else {
            seasonSynopsisText = text
        }
    }

    /// Up out of the episode row lands on the selected season tab. The season synopsis between the
    /// two is plain text, so it is never a stop.
    private func focusUpFromEpisodeRow(vm: DetailViewModel) {
        // Deferred for the bridge's sake: a @FocusState write on the tick that just committed the bridge's own focus is swallowed.
        let target = vm.selectedSeasonID
        deferOnMain(by: 0.03) { focusedSeasonID = target }
    }

    private func seasonSection(vm: DetailViewModel) -> some View {
        // .focusSection (at the bottom) keeps up/down inside the season+episode block, else a far-right episode's up-swipe bypasses the season bar and lands on the overview textbox; the onMoveCommand redirect then snaps to the selected tab.
        VStack(alignment: .leading, spacing: 20) {
            if usesSeasonMenu {
                seasonMenu(vm: vm)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(vm.seasonTabs) { tab in
                                SeasonTab(
                                    id: tab.id,
                                    name: tab.name,
                                    isSelected: vm.selectedSeasonID == tab.id,
                                    isAnnounced: tab.isAnnounced,
                                    focusedID: $focusedSeasonID,
                                    action: {
                                        // A press on the season already shown opens its synopsis, which
                                        // is plain text under the bar and never a stop of its own.
                                        if vm.selectedSeasonID == tab.id {
                                            openSeasonSynopsis(vm: vm)
                                            return
                                        }
                                        // Don't reset the hero to series root here: flipping the short episode panel to the taller series panel while focus is on the season bar makes tvOS follow the tab and scroll the page down. "Serie anzeigen" resets the hero explicitly.
                                        Task { await vm.selectSeasonTab(tab) }
                                    }
                                )
                                .id(tab.id)
                                // Up out of the first section below the fold has to be REDIRECTED, not
                                // merely resolved, exactly as on the movie page. The secondaries are out
                                // of the focus engine while focus is not in the action row, so Play is
                                // the only candidate left, and from a tab past the row's width it is too
                                // far sideways for the engine to reach at all: the move simply does not
                                // happen, and the page is a dead end until the viewer walks back to the
                                // leftmost tab (Sodalite#146 round 2, reported on a device). On the tab
                                // and not on the block around it: an `onMoveCommand` out there would
                                // also catch the up-moves out of the episode row and the season
                                // synopsis, which have their own, nearer destinations.
                                .onFocusMoveUp(active: true) { playButtonFocused = true }
                                .contextMenu {
                                    if let season = tab.librarySeason { seasonActions(season, vm: vm) }
                                }
                            }
                        }
                        // Focus scale 1.05 needs vertical slack or the halo clips against the scroll-view edges.
                        .padding(.horizontal, metrics.rowInset)
                        .padding(.vertical, 12)
                    }
                    .onChange(of: focusedSeasonID) { oldID, newID in
                        // Force focus back to the current season on entry from above (oldID nil), return from the episode row (episodesHadFocus), or fall-through.
                        let cameFromOutside = oldID == nil || episodesHadFocus
                        if cameFromOutside, let newID, newID != vm.selectedSeasonID {
                            let target = vm.selectedSeasonID
                            // Defer one runloop tick: a synchronous @FocusState write inside its own onChange is dropped on tvOS; DispatchQueue.main is honored, Task/Task.sleep hops are swallowed.
                            DispatchQueue.main.async {
                                focusedSeasonID = target
                            }
                        }
                        episodesHadFocus = false
                        if newID != nil {
                            lastFocusedArea = .season
                        }
                        if let focusedID = focusedSeasonID {
                            withAnimation { proxy.scrollTo(focusedID, anchor: .center) }
                        }
                        if newID != nil {
                            episodeRedirectDone = false
                        }
                    }
                    .onChange(of: focusedEpisodeID) { oldEpisode, newEpisode in
                        if newEpisode != nil {
                            episodesHadFocus = true
                            lastFocusedArea = .episode
                        } else if let oldEpisode {
                            episodeAim.focusLeft(oldEpisode)
                        }
                    }
                    .onChange(of: vm.selectedSeasonID) { _, newID in
                        episodeRedirectDone = false
                        withAnimation { proxy.scrollTo(newID, anchor: .center) }
                    }
                }
            }

            // Season synopsis as plain text, never a focus stop. As a focusable box it was a third
            // Down press between the season tabs and the episodes, and its padding left about 180 pt
            // of empty page that kept the episodes below the screen while the tabs had focus (UI
            // round, 2026-12-13). Jellyfin fills Season.Overview from the metadata provider, so it
            // renders only where the library has one. A press on the selected tab uncovers it under
            // spoiler mode and opens the whole text after that (openSeasonSynopsis).
            if let season = vm.selectedSeason, let seasonOverview = seasonOverview(vm: vm) {
                SeasonSynopsisText(text: seasonOverview, season: season)
                    .padding(.horizontal, metrics.rowInset)
                    #if !os(tvOS)
                    // Touch has no focus to spend, so the text itself opens, as the box did.
                    .contentShape(Rectangle())
                    .onTapGesture { openSeasonSynopsis(vm: vm) }
                    #endif
                    .fullScreenCoverCompat(isPresented: Binding(
                        get: { seasonSynopsisText != nil },
                        set: { if !$0 { seasonSynopsisText = nil } }
                    )) {
                        TextOverlay(text: seasonSynopsisText ?? "", isPresented: Binding(
                            get: { seasonSynopsisText != nil },
                            set: { if !$0 { seasonSynopsisText = nil } }
                        ))
                    }
            }

            // Full-width invisible focus bridge between the season bar and episode row: an up-swipe from a far-right episode lands here before tvOS's picker continues up into the overview/tech-info cards, then redirects by which row the user came from on the next cycle.
            // Height 24pt: tvOS's geographic picker weights frame size on proximity ties and skips sub-10pt focusables near larger ones (1pt missed often, 8pt flaky on fast season-tab→down). 24pt is reliable.
            // tvOS only: touch has no focus picker to redirect, so on iOS the bridge is 24pt of dead
            // space plus two 20pt VStack gaps between the season block and the episode row.
            #if os(tvOS)
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .focusableSurface()
                .focused($focusBridgeActive)
                .onChange(of: focusBridgeActive) { _, active in
                    guard active else { return }
                    // FocusState writes need a defer past the tick committing the bridge's own focus or tvOS swallows them (season case). The episode case writes plain @State (pendingEpisodeFocus), not subject to the race, so it fires immediately (shaves the 30ms "fast press needs two clicks" latency).
                    let deferFocusWrite = { (work: @escaping @MainActor () -> Void) in
                        deferOnMain(by: 0.03, work)
                    }
                    switch lastFocusedArea {
                    case .episode:
                        focusUpFromEpisodeRow(vm: vm)
                    case .season:
                        if let target = episodeEntryTarget(vm: vm) {
                            // pendingEpisodeFocus is plain @State; the episode-row ScrollViewReader scrolls it into the LazyHStack then writes focusedEpisodeID.
                            pendingEpisodeFocus = target
                        }
                    case .none:
                        // First focus into this section (e.g. NavigationStack push): default to the selected season.
                        let target = vm.selectedSeasonID
                        deferFocusWrite { focusedSeasonID = target }
                    }
                }
            #endif

            // What Seerr knows beyond the library: unaired episodes of this season, or every episode
            // of a season the library does not hold. Computed once per render for the whole row.
            let extraEpisodes = vm.extraEpisodes()
            if vm.episodes.isEmpty && vm.isLoadingEpisodes {
                episodeSkeletonRow(vm: vm)
            } else if !vm.episodes.isEmpty || !extraEpisodes.isEmpty {
                // Resolved once for the row: the ring reads the same target the Play button acts on, so the two cannot name different episodes.
                let playTargetID = playTarget(vm: vm)?.id
                ScrollViewReader { episodeProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: hSizeClass == .compact ? metrics.itemSpacing : 24) {
                            ForEach(vm.episodes) { episode in
                                VStack(alignment: .leading, spacing: 10) {
                                    Button {
                                        requestPlay(episode, fromBeginning: false, fromPlayButton: false)
                                    } label: {
                                        episodeCard(episode, vm: vm, playTargetID: playTargetID)
                                    }
                                    .buttonStyle(EpisodeCardButtonStyle())
                                    .focused($focusedEpisodeID, equals: episode.id)
                                    // Prime the season-bar target before the up-move resolves, else tvOS's geographic picker skips the bar (far-right episode outside the tabs' span) and lands on the overview above.
                                    #if os(tvOS)
                                    .onMoveCommand { direction in
                                        if direction == .up {
                                            focusUpFromEpisodeRow(vm: vm)
                                        }
                                    }
                                    #endif
                                    #if !os(tvOS)
                                    // The artwork plays, the title opens the details (Sodalite#250). A
                                    // sibling on top of the card, since a gesture inside a Button's own
                                    // label competes with the Button. The hidden caption gives it the
                                    // exact size of the visible one.
                                    .overlay(alignment: .bottomLeading) {
                                        Button { showEpisodeDetails(episode) } label: {
                                            EpisodeCardCaption(episode: episode)
                                                .hidden()
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(Text("detail.episode.showDetails"))
                                        .accessibilityValue(Text(verbatim: dependencies
                                            .spoilerPolicy(userID: appState.activeUser?.id).displayName(of: episode)))
                                    }
                                    #endif
                                    // The system preview, deliberately: it snapshots the real view
                                    // in the real environment, so it carries the accent, the theme
                                    // and the page's own ground. A hand-built one is a second view
                                    // hierarchy outside all three, and it showed: default blue and a
                                    // grey platter (2026-09-14). What the snapshot cannot do is
                                    // reach outside the card's bounds, which is why the ring now
                                    // lives inside them (see EpisodeCardStroke.ringMargin).
                                    .contextMenu { episodeContextMenu(episode, vm: vm) }

                                    // Per-card synopsis box; reserves a fixed three-line height even when empty so every column stays the same height.
                                    EpisodeSynopsisBox(
                                        episode: episode,
                                        text: episode.overview?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                                        onShowDetails: { showEpisodeDetails(episode) }
                                    )
                                }
                                .id(episode.id)
                            }
                            ForEach(extraEpisodes, id: \.item.id) { extra in
                                seerrEpisodeColumn(extra.item, still: extra.still, vm: vm)
                                    .id(extra.item.id)
                            }
                        }
                        .padding(.horizontal, metrics.rowInset)
                        .padding(.vertical, 16)
                    }
                    .scrollPosition($episodeRowPosition)
                    .onChange(of: vm.selectedSeasonID) { _, _ in
                        // Back to the row's own start, NOT scrollTo(first, anchor: .leading): that parks the
                        // first card's leading edge on the viewport edge, which eats the row inset and leaves
                        // the card flush against the screen edge (Vincent, 2026-08-17). The inset is padding
                        // on the LazyHStack, so only an edge scroll keeps it.
                        episodeRowPosition.scrollTo(edge: .leading)
                        deferOnMain(by: 0.15) {
                            scrollToCurrentEpisode(proxy: episodeProxy, vm: vm)
                        }
                    }
                    .onChange(of: focusedEpisodeID) { _, newID in
                        // "Show Details" was picked and focus restored to the row: bounce up to Play. Two-step write forces a real transition (same-value write is a no-op).
                        if pendingPlayFocusAfterMenu, newID != nil {
                            pendingPlayFocusAfterMenu = false
                            playButtonFocused = false
                            DispatchQueue.main.async { playButtonFocused = true }
                            return
                        }
                        if newID != nil && !episodeRedirectDone {
                            episodeRedirectDone = true
                            if let target = episodeEntryTarget(vm: vm), newID != target {
                                focusedEpisodeID = target
                            }
                        }
                    }
                    // Sodalite#230: the ring was seen on the finished card while Play named the successor.
                    .onChange(of: playTargetID) { old, new in
                        LogTap.shared.note("[EpisodeRow] ring \(old ?? "nil") -> \(new ?? "nil") rows=\(vm.episodes.count)")
                    }
                    .onChange(of: pendingEpisodeFocus) { _, target in
                        guard let target else { return }
                        // Scroll the target into the LazyHStack so its .focused modifier exists when we write focusedEpisodeID, else the write silently fails for an unrendered card (right-side 2-press case).
                        if pendingEpisodeFocusIsReturn {
                            // Back from the player the row can be many cards away. The focus write below
                            // lands 50 ms into a 0.2 s animation, the focus engine takes the scroll over and
                            // the row stopped short of the focused card, so it jumps there instead.
                            pendingEpisodeFocusIsReturn = false
                            episodeProxy.scrollTo(target, anchor: .center)
                        } else {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                episodeProxy.scrollTo(target, anchor: .center)
                            }
                        }
                        deferOnMain {
                            focusedEpisodeID = target
                            pendingEpisodeFocus = nil
                        }
                    }
                    // No animation: the row is behind the player, and an animated scroll is exactly
                    // what leaves the target unrendered for a moment.
                    .onChange(of: episodeRowFollowID) { _, target in
                        guard let target, vm.episodes.contains(where: { $0.id == target }) else { return }
                        episodeProxy.scrollTo(target, anchor: .center)
                    }
                    .onAppear {
                        scrollToCurrentEpisode(proxy: episodeProxy, vm: vm)
                    }
                }
            }
        }
        .focusSectionCompat()
    }

    /// An upright iPhone's season bar showed three tabs that filled the width exactly, so nothing said
    /// there were 27 more (Blexbi). There the bar becomes one menu naming the season on screen, with the
    /// per-season actions the tabs' hold menu carries under the list.
    private var usesSeasonMenu: Bool {
        #if os(iOS)
        hSizeClass == .compact
        #else
        false
        #endif
    }

    private func seasonMenu(vm: DetailViewModel) -> some View {
        Menu {
            Picker(
                selection: Binding(
                    get: { vm.selectedSeasonID },
                    set: { id in
                        guard let id, id != vm.selectedSeasonID,
                              let tab = vm.seasonTabs.first(where: { $0.id == id }) else { return }
                        Task { await vm.selectSeasonTab(tab) }
                    }
                )
            ) {
                ForEach(vm.seasonTabs) { tab in
                    Text(tab.name).tag(Optional(tab.id))
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)
            if let season = vm.selectedSeason {
                Section(season.name) { seasonActions(season, vm: vm) }
            }
        } label: {
            HStack(spacing: 6) {
                Text(vm.selectedSeasonTab?.name ?? "")
                    .font(.title3.weight(.semibold))
                Image(systemName: "chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            // The tab bar's height, so the skeleton above it swaps in without a jump.
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .padding(.horizontal, metrics.rowInset)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func seasonActions(_ season: MediaItem, vm: DetailViewModel) -> some View {
        Button {
            let target = !vm.isPlayed(season)
            Task { await vm.setSeasonPlayed(seasonID: season.id, isPlayed: target) }
        } label: {
            Label(
                vm.isPlayed(season) ? "detail.season.markUnwatched" : "detail.season.markWatched",
                systemImage: vm.isPlayed(season) ? "checkmark.circle.fill" : "checkmark.circle"
            )
        }
        #if os(iOS)
        if dependencies.downloadManager != nil, dependencies.downloadAvailability(serverID: vm.item.serverID).showsAction {
            Button {
                downloadTarget = .season(
                    seriesID: vm.item.id, seasonID: season.id,
                    episodes: vm.selectedSeasonID == season.id ? vm.episodes : [],
                    serverID: vm.item.serverID)
            } label: {
                Label("downloads.action.downloadSeason", systemImage: "arrow.down.circle")
            }
        }
        #endif
        Divider()
        // Reachable from the lower half of the page too. These set the
        // SERIES rule, which is what their titles say.
        spoilerRuleMenu(seriesID: vm.item.id)
    }

    @ViewBuilder
    /// Whole-section placeholder while getSeasons is in flight: skeleton season tabs above the episode skeleton row. Mirrors seasonSection's ScrollView/spacing/padding so the swap doesn't shift layout.
    private func seasonSectionSkeleton(vm: DetailViewModel) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            // Same horizontal ScrollView as the real season bar, and not just for the swap: six
            // fixed 110pt tabs measure 742pt with the insets, so a bare HStack reports that width
            // to the page even when the viewport proposes 402. The content column then takes 742,
            // and every sibling (glass panel, action row, hero logo) is drawn at that width and
            // clipped on both edges until the seasons land, roughly a second later. The action row
            // stops wrapping too, since it suddenly has 710pt to fill.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(0..<6, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.Theme.surface)
                            .frame(width: 110, height: 52)
                    }
                }
                .padding(.horizontal, metrics.rowInset)
                .padding(.vertical, 12)
            }

            episodeSkeletonRow(vm: vm)
        }
        .allowsHitTesting(false)
    }

    /// Shimmer row at the real 360x202 card footprint so the layout doesn't jump on episode-land. Card count from the season's childCount, clamped to a sane span.
    private func episodeSkeletonRow(vm: DetailViewModel) -> some View {
        let seasonCount = vm.seasons.first(where: { $0.id == vm.selectedSeasonID })?.childCount
        let count = min(max(seasonCount ?? 6, 3), 10)
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: hSizeClass == .compact ? metrics.itemSpacing : 24) {
                ForEach(0..<count, id: \.self) { _ in
                    EpisodeSkeletonCard()
                }
            }
            .padding(.horizontal, metrics.rowInset)
            .padding(.vertical, 16)
        }
        .allowsHitTesting(false)
    }

    /// Brings the glass panel (now in episode mode) into view. Inert on tvOS, where pageScrollProxy stays nil and the focus engine does the scrolling.
    private func scrollToEpisodePanel() {
        deferOnMain(by: 0.35) {
            withAnimation(.easeInOut(duration: 0.4)) {
                // Not `.top`: the page runs under the status bar and the back button, and the
                // episode's name is the panel's first line.
                pageScrollProxy?.scrollTo(Self.pageTopAnchor, anchor: UnitPoint(x: 0.5, y: 0.15))
            }
        }
    }

    /// While a player session is up, the episode it is on wins over next-up: a session that rolled into
    /// the next season rebuilds or re-seats this row, and next-up still names the episode it was loaded with.
    private func scrollToCurrentEpisode(proxy: ScrollViewProxy, vm: DetailViewModel) {
        // A return from the player aims focus at its own card in the same pass; scrolling to anything
        // else would pull the row away from the card the focus write lands on.
        guard let currentID = pendingEpisodeFocus ?? episodeRowFollowID ?? vm.currentEpisodeID,
              vm.episodes.contains(where: { $0.id == currentID }) else { return }
        deferOnMain(by: 0.1) {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(currentID, anchor: .center)
            }
        }
    }
}

/// The selected season's synopsis under the season tabs: three lines, veiled while spoilers are hidden.
private struct SeasonSynopsisText: View {
    let text: String
    let season: MediaItem

    @Environment(\.dependencies) private var dependencies
    @Environment(\.appState) private var appState

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .spoilerVeil(
                isHidden: SpoilerReveal.isHidden(season, dependencies: dependencies, appState: appState),
                style: .text
            )
    }
}

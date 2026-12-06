import Combine
import SwiftUI

struct HomeView: View {
    /// A deletion or a metadata edit on a detail page.
    private static let itemsChanged = NotificationCenter.default.publisher(for: .homeItemDidDelete)
        .merge(with: NotificationCenter.default.publisher(for: .itemMetadataDidChange))

    @Environment(\.appState) private var appState
    @Environment(\.dependencies) private var dependencies
    @Environment(\.scenePhase) private var scenePhase
    @State private var viewModel: HomeViewModel?
    @State private var selectedItem: MediaItem?
    /// The hero's Play: the same detail page as a click on it, told to start playing once it is ready.
    @State private var heroPlayItem: MediaItem?
    /// A card menu's Play from Beginning rides the same route, told to start at zero.
    @State private var heroPlayFromBeginning = false
    @Environment(\.shellLeadingSlot) private var shellLeadingSlot
    @State private var selectedFilter: FilterDestination?
    /// A Trakt list entry the server does not have, opened on its Seerr page.
    @State private var selectedCatalogMedia: SeerrMedia?

    /// Spinner accent: HomeView's NavigationStack resets the inherited TabView tint to white, so re-apply the effective tint to match the Live TV spinner.
    private var spinnerTint: Color {
        dependencies.appearancePreferences.effectiveTint(
            isSupporter: dependencies.storeKitService.isSupporter
        )
    }

    /// Which content row holds focus; nil when focus leaves the rows (Up from the top row to the tab bar). Drives auto-scroll-to-top so the tab bar isn't clipped on arrival from below.
    @FocusState private var focusedRowIndex: Int?

    /// Debounce for the focus-left-rows → scroll-to-top, cancelled/respawned on focus change; without it transient nils between row transitions trigger spurious scroll-to-top snaps.
    @State private var scrollResetTask: Task<Void, Never>?
    /// Set by a card's hold: the focus leaving the top row next is its context menu, not the tab bar.
    @State private var focusLeavesForMenu = false

    /// Same latch for requestContentReload, and for the same reason: without it every reappear would
    /// reload the whole feed on a signal that was already answered.
    @State private var lastHandledContentReload = 0

    /// Presents the single-field sheet that fills the server's empty URL slot (iOS only; tvOS has
    /// no URL editor).
    @State private var showAddURLSheet = false
    /// The running poster prefetch; each row that lands replaces it instead of stacking another (BRW-203).
    @State private var prefetchTask: Task<Void, Never>?

    /// The card whose show a menu asked to wipe; the alert below confirms before anything is sent.
    @State private var historyRemovalItem: MediaItem?
    /// Set when the server refused the removal: the viewer confirmed a destructive step, so a silent
    /// failure would read as done.
    @State private var historyRemovalError: String?

    /// True while something is presented over Home: a detail page or a filtered grid.
    private var isCovered: Bool { selectedItem != nil || selectedFilter != nil || selectedCatalogMedia != nil }

    @Environment(\.shellPageIsShown) private var pageIsShown

    /// Home is not the screen: covered, playing from a card, or (tvOS) another tab page on top.
    /// Every reload gate and the banner read this one value (audit BRW-201, BRW-R205).
    private var homeIsHidden: Bool {
        HomeVisibility.isHidden(covered: isCovered, heroPlayActive: heroPlayItem != nil, pageShown: pageIsShown,
                                playerPresented: playerCoverUp)
    }

    /// Any player modal over the app, whoever presented it (audit FR-BRW-1).
    @State private var playerCoverUp = PlayerModalPresence.isPlayerCoverUp

    private struct TraktRowsTrigger: Equatable {
        let lists: TraktListsSnapshot
        let connected: Bool
        let includesCatalog: Bool
        let hasViewModel: Bool
    }

    private var traktRowsTrigger: TraktRowsTrigger {
        TraktRowsTrigger(
            lists: dependencies.trakt.lists,
            connected: dependencies.trakt.isConnected,
            includesCatalog: SeerrSurfacePolicy.browsingEnabled(appState: appState,
                                                                appearance: dependencies.appearancePreferences),
            hasViewModel: viewModel != nil
        )
    }

    private func refreshTraktRows(_ trigger: TraktRowsTrigger) async {
        guard let vm = viewModel else { return }
        let trakt = dependencies.trakt
        guard trigger.connected, !(trigger.lists.watchlist.isEmpty && trigger.lists.lists.isEmpty) else {
            vm.traktRows = []
            return
        }
        guard let index = try? await trakt.libraryIndex() else { return }
        vm.traktRows = TraktHomeRows.build(snapshot: trigger.lists, index: index,
                                           includeCatalog: trigger.includesCatalog)
    }

    var body: some View {
        ThemeNavigationStack {
            Group {
                if let vm = viewModel {
                    if let state = blockingState(vm: vm) {
                        ServerUnreachableView(
                            state: state,
                            serverName: appState.activeServer?.name ?? "",
                            onAddExternalAddress: addExternalAddressAction(for: state),
                            onRetry: { await retry(vm: vm) },
                            onOpenDownloads: dependencies.downloadStore.items.isEmpty ? nil : { appState.requestedTab = .downloads }
                        )
                    } else if vm.isLoading {
                        ProgressView()
                            .tint(spinnerTint)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        contentView(vm: vm)
                    }
                } else {
                    ProgressView()
                        .tint(spinnerTint)
                }
            }
            // Home runs full width under the sidebar rail and makes room for it here; the banner's
            // art reaches back under it (SidebarShell.fullBleedTabs). Starting at the screen edge
            // puts the page inside tvOS's 80 pt overscan margin, and the NavigationStack hands that
            // margin to this root view, which then sat 80 pt further in on top of the slot. Only
            // here does ignoring it take (measured in a harness: on the shell's side of the stack,
            // and as scroll content margins, it changed nothing).
            .padding(.leading, shellLeadingSlot)
            .ignoresSafeArea(.container, edges: shellLeadingSlot > 0 ? .leading : [])
            // The cards' Play (menu and remote button) takes the same autoplay route as the hero's.
            // Below the covers, so a detail page's own rows do not ask this host for a second one.
            .environment(\.playMediaItem, PlayMediaItemAction { item, fromBeginning in
                heroPlayFromBeginning = fromBeginning
                heroPlayItem = item
            })
            // Full-screen cover (over the tab bar) instead of a push: the bar is never hidden/removed, so it is never re-templated gray on return (tvOS 26). See detailCover.
            .detailCover(item: $selectedItem) { item in
                DetailRouterView(item: item)
            }
            .detailCover(item: $selectedCatalogMedia) { media in
                CatalogDetailView(media: media)
            }
            .detailCover(item: $heroPlayItem) { item in
                DetailRouterView(item: item, autoPlay: true, autoPlayFromBeginning: heroPlayFromBeginning)
            }
            .environment(\.cardMenuWillOpen) { focusLeavesForMenu = true }
            .detailCover(item: $selectedFilter) { filter in
                FilteredGridView(
                    title: filter.title,
                    query: filter.query,
                    smartProviderID: filter.smartProviderID,
                    smartProviderRegion: filter.smartProviderRegion,
                    cacheScope: filter.cacheScope,
                    sortScope: filter.sortScope,
                    defaultSort: filter.defaultSort,
                    hidesAudioPlaylists: filter.hidesAudioPlaylists,
                    hidesVirtualItems: filter.hidesVirtualItems,
                    sources: filter.sources
                )
                // A My Media tile from a combined Home's secondary browses that server (Sodalite#85).
                .environment(\.serverSession, filter.serverID.map { dependencies.sessionRegistry.session(forServerID: $0) })
            }
        }
        .onAppear {
            guard let userID = appState.activeUser?.id else { return }
            if viewModel == nil {
                viewModel = HomeViewModel(
                    libraryService: dependencies.activeLibrary,
                    imageService: dependencies.artworkService,
                    discoverService: dependencies.seerrDiscoverService,
                    userID: userID,
                    serverID: appState.activeServer?.id ?? userID,
                    sources: dependencies.homeSources(activeUserID: userID)
                )
                attachCallbacks(to: viewModel)
                viewModel?.isHidden = homeIsHidden
                Task { await viewModel?.loadContent() }
            } else {
                // Pick up new server-side content on the way back to the tab; the view model owns
                // the age that is worth a refetch, because the foreground observer below asks it
                // the same question.
                Task { await viewModel?.refreshIfStale(trigger: .tab) }
            }
        }
        // The app coming back to the foreground, which is the return `onAppear` does not cover: a
        // background round trip fires scenePhase transitions and nothing else (measured on tvOS
        // 26.5 and iOS 26.5). Without this, an Apple TV that slept with Sodalite open showed the
        // shelf from before it slept until the app was force quit (Sodalite#117).
        //
        // Not while something is presented over Home. The screen the user is actually on owns the
        // moment, and a fan-out landing on the shared request limiter next to a player that is
        // rebuilding its pipeline is the class of burst that starves a stream (Sodalite#12). The
        // observer below picks it up when the cover goes.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await viewModel?.refreshIfStale(trigger: .foreground, covered: homeIsHidden) }
        }
        .task(id: traktRowsTrigger) { await refreshTraktRows(traktRowsTrigger) }
        // Home becoming the screen again. A cover dismiss fires no `onAppear` either (measured,
        // iOS 26.5), so this is the other half of the same gate: what the user changed behind the
        // cover already arrives by notification, what passed in the meantime does not.
        // Also the way back to a kept tvOS tab page, where `onAppear` never fires again (BRW-204).
        .onChange(of: homeIsHidden) { _, hidden in
            viewModel?.isHidden = hidden
            guard !hidden else { return }
            Task { await viewModel?.refreshIfStale(trigger: .coverDismissed) }
        }
        .modifier(PlayerCoverTracker(isUp: $playerCoverUp))
        .onReceive(NotificationCenter.default.publisher(for: .homeConfigDidChange)) { _ in
            viewModel?.reloadConfig()
            if homeIsHidden {
                viewModel?.markDirty()
            } else {
                viewModel?.scheduleConfigReload()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .homeFavoritesDidChange)) { _ in
            // While something covers Home (detail/player), mark it stale instead of reloading now:
            // a fan-out landing on the shared limiter next to a player rebuilding its pipeline is the
            // class of burst that starves a stream (Sodalite#12, Audit 2026-09-25 BROWSE-1). The
            // `homeIsHidden` observer above does the one reload once Home is the screen again.
            Task { @MainActor in
                if homeIsHidden {
                    viewModel?.markDirty()
                } else {
                    await viewModel?.loadContent()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .homePlayedDidChange)) { _ in
            Task { @MainActor in
                if homeIsHidden {
                    viewModel?.markDirty()
                } else {
                    await viewModel?.loadContent()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .playbackProgressDidChange)) { note in
            // Patch the tile progress in place from the payload (race-free). While covered, that
            // patch is all this gets: the reload for structural changes (reorder, finished
            // drop-out) waits for the cover to actually go, instead of running once per auto-advance
            // right next to the player opening the next stream (Sodalite#12, Audit 2026-09-25
            // BROWSE-1). Not covered, reload now and re-apply so a stale cached re-fetch can't
            // regress the bar (issue #24).
            let itemID = note.userInfo?[PlaybackProgressKey.itemID] as? String
            let position = note.userInfo?[PlaybackProgressKey.position] as? Duration
            let seriesID = note.userInfo?[PlaybackProgressKey.seriesID] as? String
            let serverID = note.userInfo?[PlaybackProgressKey.serverID] as? String
            Task { @MainActor in
                // Watching a dropped show again is the way back for it.
                if let seriesID, let vm = viewModel {
                    dependencies.seriesWatchedAgain(seriesID: seriesID, serverID: serverID ?? vm.serverID, scope: vm.homeScope)
                }
                if let itemID, let position {
                    viewModel?.applyPlaybackPosition(itemID: itemID, position: position)
                }
                if homeIsHidden {
                    viewModel?.markDirty()
                    return
                }
                // Coalesced: the offline progress sync and a binge both post in bursts (BRW-207).
                viewModel?.scheduleReload(applying: itemID.flatMap { id in position.map { (id, $0) } })
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryItemDidReplace)) { _ in
            // Continue Watching is holding the id the library just replaced; reload so the row points at
            // the new item instead of failing playback on the corpse. Posted with the player up, so
            // a reload waits for Home to be the screen again.
            Task { @MainActor in
                if homeIsHidden {
                    viewModel?.markDirty()
                } else {
                    await viewModel?.loadContent()
                }
            }
        }
        .onReceive(Self.itemsChanged) { _ in
            // Reload so a deleted item drops out, and an edited one shows its new title, at once
            // instead of with the next stale refresh.
            Task { @MainActor in
                if homeIsHidden {
                    viewModel?.markDirty()
                } else {
                    await viewModel?.loadContent()
                }
            }
        }
        .onChange(of: appState.activeUser?.id) { _, newValue in
            // Profile switch: tear down the old VM so .onAppear rebuilds it with the new userID (else it keeps loading the previous profile's permissions/watch state).
            guard let userID = newValue else {
                viewModel = nil
                return
            }
            viewModel = HomeViewModel(
                libraryService: dependencies.activeLibrary,
                imageService: dependencies.artworkService,
                discoverService: dependencies.seerrDiscoverService,
                userID: userID,
                serverID: appState.activeServer?.id ?? userID,
                sources: dependencies.homeSources(activeUserID: userID)
            )
            attachCallbacks(to: viewModel)
            viewModel?.isHidden = homeIsHidden
            Task { await viewModel?.loadContent() }
        }
        // The participating servers changed (Combine servers switched, a server added or muted):
        // repaint from that set's cached feed, then fetch (Sodalite#85).
        .onChange(of: dependencies.sessionRegistry.participantsRevision) { _, _ in
            guard let userID = appState.activeUser?.id, let vm = viewModel else { return }
            let sources = dependencies.homeSources(activeUserID: userID)
            guard vm.acceptsSources(sources) else { return }
            Task { await vm.updateSources(sources) }
        }
        // No serverDidSwitch handler here: TabRootView is `.id(appState.activeServer?.id)`, so a
        // switch tears this whole view down and `.onAppear` above builds a fresh view model on the
        // destination identity, hydrated from its own cached feed (Audit 2026-09-25 BROWSE-3). A
        // handler here duplicated that first load and, on iOS where Settings stays a sheet over a
        // live Home, could fire against the outgoing view model before AppRouter's probe repointed
        // `activeServer`.
        // A cause outside Home has made its last failure obsolete (the Local Network permission came
        // back, Sodalite#92). Home is still showing the error it hit while that was off, and only a
        // reload can retire it.
        .task(id: appState.requestContentReload) {
            let signal = appState.requestContentReload
            guard signal > 0, signal != lastHandledContentReload else { return }
            lastHandledContentReload = signal
            defer {
                if Task.isCancelled, lastHandledContentReload == signal {
                    lastHandledContentReload = 0
                }
            }
            await viewModel?.loadContent()
        }
        // Pre-warm row artwork as rows land so first focus doesn't pay round-trip + decode. Keyed on the cross-row item-id set so it re-fires whenever row membership changes.
        .onChange(of: viewModel?.rows.flatMap({ $0.items.map(\.id) })) { _, _ in
            if let vm = viewModel { prefetchHomePosters(vm) }
        }
        // The fix for an off-network server, offered where the failure is (Sodalite#122).
        .addExternalAddressSheet(isPresented: $showAddURLSheet)
        .alert(
            "home.removeShowHistory.confirm.title",
            isPresented: Binding(
                get: { historyRemovalItem != nil },
                set: { if !$0 { historyRemovalItem = nil } }
            ),
            presenting: historyRemovalItem
        ) { item in
            Button("home.removeShowHistory.confirm.action", role: .destructive) { removeSeriesHistory(of: item) }
            Button("common.cancel", role: .cancel) {}
        } message: { item in
            Text("home.removeShowHistory.confirm.message \(item.seriesName ?? item.name)")
        }
        .alert(
            "home.removeShowHistory.failed.title",
            isPresented: Binding(
                get: { historyRemovalError != nil },
                set: { if !$0 { historyRemovalError = nil } }
            ),
            presenting: historyRemovalError
        ) { _ in
            Button("common.ok", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    /// Unplayed on the series is the server's own cascade: every episode loses its played mark,
    /// play count, last-played date and resume position, which is all the history Jellyfin keeps.
    private func removeSeriesHistory(of item: MediaItem) {
        guard let seriesID = item.seriesId else { return }
        let session = dependencies.sessionRegistry.session(for: item)
        Task {
            do {
                try await session.backend.items.setPlayed(userID: session.userID, itemID: seriesID, isPlayed: false)
                NotificationCenter.default.post(name: .homePlayedDidChange, object: nil)
                TopShelfRefresher.invalidate()
            } catch {
                historyRemovalError = ErrorText.user(for: error)
            }
        }
    }

    /// What Home shows instead of content, or nil to keep loading or keep showing rows.
    ///
    /// The rule is `ServerReachability.blockingState`, shared with the library grid so one question
    /// keeps one answer. What belongs to Home is only the reading of "has content" below.
    private func blockingState(vm: HomeViewModel) -> ServerReachability? {
        // A feed painted from disk is not evidence that the server answered (Sodalite#117), so the
        // verdict still speaks over it. Otherwise a cached shelf would stand in front of the
        // sentence that explains why none of its posters can load.
        let hasContent = !vm.tagRows.isEmpty || (!vm.rows.isEmpty && !vm.isShowingCachedFeed)
        return appState.serverReachability.blockingState(
            hasContent: hasContent,
            loadFailedEntirely: vm.loadFailedEntirely
        )
    }

    /// The add-an-external-address action, where there is both a slot to fill and a sheet to fill
    /// it in.
    ///
    /// tvOS has no URL editor at all, so there it stays nil and the screen offers Retry alone: a
    /// button that leads nowhere is worse than no button. The sentence above it is true on both.
    private func addExternalAddressAction(for state: ServerReachability) -> (() -> Void)? {
        ServerUnreachableView.addExternalAddressAction(
            state: state,
            server: appState.activeServer,
            present: { showAddURLSheet = true }
        )
    }

    private func attachCallbacks(to vm: HomeViewModel?) {
        vm?.onUnauthorized = { [registry = dependencies.sessionRegistry] in registry.mute(serverID: $0) }
        vm?.nextAiringLookup = { @MainActor [appState, dependencies] tmdbID in
            guard appState.isSeerrConnected else { throw SeerrLookupUnavailable() }
            return try await dependencies.seerrMediaService.tvDetail(tmdbID: tmdbID).nextEpisodeToAir
        }
    }

    /// Retry re-probes before it re-fetches, else the reload would run against the same stale
    /// verdict and paint this screen straight back.
    ///
    /// Only the probe is awaited. It settles in seconds and it is what decides whether this screen
    /// stays; the fan-out behind it needs the full round of request timeouts to give up on a server
    /// that is still down, and a Retry button that spins for three minutes would be the very bug
    /// this screen exists to remove.
    private func retry(vm: HomeViewModel) async {
        await dependencies.retryAfterFailure()
        Task { await vm.loadContent() }
    }

    /// Sodalite#66. True for an item the veil would blur while the row is showing show-level art
    /// (Continue Watching on Backdrop or Thumb). Its chain then stays off the episode's own still,
    /// and the card shows the show art unblurred: a backdrop is marketing art, not a plot point.
    private func needsSpoilerSafeArtwork(
        _ item: MediaItem,
        cwImage: AppearancePreferences.ContinueWatchingImage
    ) -> Bool {
        guard cwImage != .still else { return false }
        return SpoilerReveal.isHidden(
            item, dependencies: dependencies, appState: appState, surface: .artwork
        )
    }

    /// Hand the head of each row's artwork to `ImageCache.prefetch` so first focus doesn't pay round-trip + decode. Only the head, and only up to half the cache: the whole page was several times the budget and evicted the cards on screen (Sodalite#212, see `HomePrefetchPlan`). Reuses `vm.imageURL` so prefetched URLs match exactly what the cards request.
    private func prefetchHomePosters(_ vm: HomeViewModel) {
        let rows: [[URL]] = vm.rows.map { row in
            let cwImage = row.type.usesBackdrop
                ? dependencies.appearancePreferences.continueWatchingImage
                : .still
            return row.items.prefix(HomePrefetchPlan.headPerRow).compactMap { item in
                let spoilerSafe = needsSpoilerSafeArtwork(item, cwImage: cwImage)
                return vm.imageURL(
                    for: item, rowType: row.type, cwImage: cwImage, spoilerSafe: spoilerSafe
                )
            }
        }
        let limit = ImageCache.prefetchLimit(costLimit: ImageCache.shared.costLimit)
        let urls = HomePrefetchPlan.urls(rows: rows, limit: limit)
        guard !urls.isEmpty else { return }
        let auth = ImageAuth.snapshot(dependencies.sessionRegistry)
        // The cancelled run releases its URL claims as it drains; waiting for it keeps the
        // replacement from skipping them (audit review R-BROWSE-1).
        let previous = prefetchTask
        previous?.cancel()
        prefetchTask = Task.detached(priority: .utility) {
            await previous?.value
            let warmed = await ImageCache.prefetch(urls, auth: auth)
            let evicted = ImageCache.shared.takeEvictionCount()
            if warmed > 0 || evicted > 0 {
                LogTap.shared.note(
                    "[ImageCache] home prefetch warmed \(warmed) of \(urls.count) (limit \(limit),"
                        + " budget \(ImageCache.shared.costLimit / 1_000_000) MB),"
                        + " resident \(ImageCache.shared.residentBytes / 1_000_000) MB,"
                        + " evicted \(evicted) since last"
                )
            }
        }
    }

    private func contentView(vm: HomeViewModel) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                // Invisible zero-height scroll-to-top anchor for when focus leaves the rows.
                Color.clear.frame(height: 0).id("top")
                HomeHeroCarousel(
                    items: vm.heroItems,
                    backdropURL: vm.heroBackdropURL(for:),
                    tallBackdropURL: vm.heroTallBackdropURL(for:),
                    posterURL: vm.heroPosterURL(for:),
                    onOpen: { selectedItem = $0 },
                    onPlay: {
                        heroPlayFromBeginning = false
                        heroPlayItem = $0
                    },
                    isCovered: homeIsHidden
                )
                LazyVStack(alignment: .leading, spacing: 40) {
                    if SiloMoveBanner.slot(sectionCount: vm.orderedSections().count, isLoading: vm.isLoading, isTV: SiloMoveBanner.isTV) == .top {
                        SiloMoveBanner()
                    }
                    if !vm.unreachableServerNames.isEmpty {
                        CombinedHomeNotice(serverNames: vm.unreachableServerNames)
                    }
                    ForEach(Array(vm.orderedSections().enumerated()), id: \.element.id) { idx, section in
                    switch section {
                    case .media(let row) where row.type == .upcoming:
                        UpcomingRow(
                            items: row.items,
                            imageURLProvider: { vm.imageURL(for: $0, rowType: row.type) },
                            onItemSelected: { item in
                                if item.kind == .movie {
                                    selectedItem = item
                                    return
                                }
                                // The episode has no page of its own yet, so the card opens its show.
                                guard let seriesID = item.seriesId else { return }
                                var series = MediaItem(seriesStub: seriesID, name: item.seriesName ?? "")
                                series.serverID = item.serverID
                                selectedItem = series
                            },
                            itemLabel: { vm.serverLabel(forItem: $0, in: row) },
                            verbatimTitle: vm.customTitle(forRow: row.id)
                        )
                        .focused($focusedRowIndex, equals: idx)

                    case .media(let row):
                        let cwImage = row.type.usesBackdrop
                            ? dependencies.appearancePreferences.continueWatchingImage
                            : .still
                        let rowStyle = ArtworkShape.style(for: row.items, default: row.type.cardStyle)
                        HorizontalMediaRow(
                            title: row.type.localizedTitle,
                            verbatimTitle: vm.customTitle(forRow: row.id)
                                ?? (row.isCollectionShelf
                                ? [row.libraryName ?? "", vm.serverLabel(forRow: row)].compactMap { $0 }.joined(separator: " · ")
                                : row.type == .serverSection
                                ? row.libraryName
                                : row.type == .libraryLatest
                                ? String(
                                    format: String(
                                        localized: "home.libraryLatest.format",
                                        defaultValue: "Latest in %@"
                                    ),
                                    [row.libraryName ?? "", vm.serverLabel(forRow: row)].compactMap { $0 }.joined(separator: " · ")
                                )
                                : nil),
                            items: row.items,
                            imageURLProvider: {
                                vm.imageURL(
                                    for: $0,
                                    rowType: row.type,
                                    cwImage: cwImage,
                                    spoilerSafe: needsSpoilerSafeArtwork($0, cwImage: cwImage)
                                )
                            },
                            fallbackURLProvider: cwImage == .thumb
                                ? {
                                    vm.fallbackImageURL(
                                        for: $0,
                                        cwImage: cwImage,
                                        spoilerSafe: needsSpoilerSafeArtwork($0, cwImage: cwImage)
                                    )
                                }
                                : nil,
                            onItemSelected: { selectedItem = $0 },
                            cardStyle: rowStyle,
                            showsSeriesArtwork: cwImage != .still,
                            itemLabel: { vm.serverLabel(forItem: $0, in: row) },
                            // Built at the tap: a release grid's MaxPremiereDate is "now" then, not
                            // whenever Home last rendered.
                            onShowAll: showAllFilter(for: row) == nil ? nil : { selectedFilter = showAllFilter(for: row) }
                        )
                        .environment(\.dropSeries, row.type == .continueWatching || row.type == .nextUp
                            ? DropSeriesAction { item in
                                DroppedSeriesStore.drop(item, fallbackServerID: vm.serverID, scope: vm.homeScope)
                                if let entry = DroppedSeriesStore.entry(for: item, fallbackServerID: vm.serverID) {
                                    dependencies.sendSeriesDrop(entry, dropped: true)
                                }
                                withAnimation(.easeInOut(duration: 0.25)) { vm.removeDroppedSeries() }
                            }
                            : nil)
                        .environment(\.removeSeriesHistory, row.type == .continueWatching || row.type == .nextUp
                            ? DropSeriesAction { historyRemovalItem = $0 }
                            : nil)
                        .focused($focusedRowIndex, equals: idx)

                    case .tags(let tagRow):
                        TagRow(
                            title: tagRow.type.localizedTitle,
                            verbatimTitle: vm.customTitle(forRow: tagRow.id),
                            tags: tagRow.tags,
                            onTagSelected: { tagData in
                                selectedFilter = makeFilter(for: tagData, type: tagRow.type)
                            }
                        )
                        .focused($focusedRowIndex, equals: idx)

                    case .discoverProviders:
                        // Hide zero-match tiles. nil count = not yet computed, so first-run shows everything until the background precompute fills the dict and empties fade out.
                        let visibleProviders = CatalogProviders.networks.filter { provider in
                            let count = vm.providerItemCounts[provider.id]
                            return count == nil || count! > 0
                        }
                        if !visibleProviders.isEmpty {
                            CatalogProviderRow(
                                titleKey: HomeRowType.discoverProviders.localizedTitle,
                                verbatimTitle: vm.customTitle(forRow: HomeRowType.discoverProviders.rawValue),
                                providers: visibleProviders,
                                onSelect: { provider in
                                    selectedFilter = makeJellyfinFilter(for: provider)
                                },
                                backdropFor: { provider in
                                    vm.providerBackdrops[provider.id]
                                }
                            )
                            .focused($focusedRowIndex, equals: idx)
                        }

                    case .trakt(let row):
                        TraktHomeRow(
                            row: row.type == .traktWatchlist
                                ? TraktHomeRowData(
                                    type: row.type,
                                    id: row.id,
                                    listName: vm.customTitle(forRow: row.type.rawValue),
                                    entries: row.entries
                                )
                                : row,
                            imageURLProvider: { vm.imageURL(for: $0, rowType: row.type) },
                            onItemSelected: { selectedItem = $0 },
                            onCatalogSelected: { selectedCatalogMedia = $0 }
                        )
                        .focused($focusedRowIndex, equals: idx)

                    case .libraries(let libraries):
                        LibraryRow(
                            titleKey: HomeRowType.myMedia.localizedTitle,
                            verbatimTitle: vm.customTitle(forRow: HomeRowType.myMedia.rawValue),
                            libraries: libraries,
                            label: { vm.serverLabel(forLibrary: $0) },
                            onSelect: { library in
                                selectedFilter = makeLibraryFilter(for: library)
                            }
                        )
                        .focused($focusedRowIndex, equals: idx)
                    }
                    // Under the first row on tvOS: its Sign In is a focus stop, and above the rows it
                    // would come first in reading order, take the opening focus from the first row and
                    // stand between that row and the tab bar the scroll-to-top logic above expects.
                    if idx == 0, SiloMoveBanner.slot(sectionCount: 1, isLoading: vm.isLoading, isTV: SiloMoveBanner.isTV) == .afterFirstRow {
                        SiloMoveBanner()
                    }
                }
                }
                .padding(.vertical, 40)
            }
            .drivesShellBar()
            .scrollsUnderShellChrome()
            #if os(tvOS)
            // The banner's art reaches past the scroll view's left edge, under the sidebar rail. The
            // rows clip themselves, so nothing else spills.
            .scrollClipDisabled()
            // tvOS only: the move it answers is the focus engine handing Up to the tab bar. On the Mac
            // the hero rebuilds its buttons on every page, focus left the first row each time, and
            // the page jumped back to the top while someone was scrolling it.
            .onChange(of: focusedRowIndex) { oldValue, newValue in
                // Scroll to top only on a real top-row → tab-bar arrival, gated two ways:
                // 1. oldValue == 0: the focus engine routes Up to the tab bar only from the top row; a row-N→nil (N>0) is a transient between LazyVStack row materializations, not a tab-bar arrival.
                // 2. 200ms debounce: even a legit row-0→tab-bar transition (and a down-scroll past row 0) passes through nil for a beat; 200ms outlasts those transients but still feels immediate.
                scrollResetTask?.cancel()
                // 3. A card's context menu takes focus off the row the same way; scrolling then
                //    slid the page down under the lifted card, which read as the card jumping up.
                if focusLeavesForMenu {
                    focusLeavesForMenu = false
                    if newValue == nil { return }
                }
                guard newValue == nil, oldValue == 0 else { return }
                scrollResetTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.25)) {
                        proxy.scrollTo("top", anchor: .top)
                    }
                }
            }
            #endif
        }
    }

    /// Pairs a tile key with the session; nil before a user is resolved, which leaves the grid uncached rather than caching under a guess.
    private func cacheScope(_ key: String) -> FilterCacheScope? {
        appState.cacheIdentity.map { FilterCacheScope(key: key, identity: $0) }
    }

    /// A genre or provider tile's cache slot: the combined one when servers are combined, so the
    /// grid and the precompute that pre-warms it agree on one slot (Sodalite#85).
    private func homeTileScope(_ key: String) -> FilterCacheScope? {
        guard let vm = viewModel, vm.sources.count > 1 else { return cacheScope(key) }
        return FilterCacheScope(key: key, identity: vm.feedIdentity)
    }

    private var combinedSources: [HomeSource]? {
        guard let sources = viewModel?.sources, sources.count > 1 else { return nil }
        return sources
    }

    private func makeJellyfinFilter(for provider: CatalogProvider) -> FilterDestination {
        // A provider tile filters the LOCAL library by Studio (pipe-joined aliases catch "Disney+" and "Walt Disney Pictures"), augmented by the smart-provider TMDB watch-provider hint so studio-tag-less titles surface (Modern Family on Disney+, Bluey via Ludo Studio).
        let region = Locale.current.region?.identifier ?? "US"
        return FilterDestination(
            title: provider.name,
            query: MediaQuery(
                kinds: [.movie, .series],
                sort: [.title],
                direction: .ascending,
                page: .first(200),
                studioNames: provider.jellyfinStudioNames,
                // Card fields only, and the same set the provider precompute writes into this
                // tile's FilterCache entry: the grid and its pre-warmed cache must hold the same
                // shape of item, else a tap swaps one for the other (Sodalite#68).
                fields: .row
            ),
            smartProviderID: provider.tmdbWatchProviderID,
            smartProviderRegion: region,
            cacheScope: homeTileScope(FilterCacheKey.Home.provider(id: provider.id, region: region)),
            sources: combinedSources
        )
    }

    /// The full list behind a row the server had more for (Sodalite#258); nil while the row already
    /// shows everything there is.
    private func showAllFilter(for row: HomeRowData) -> FilterDestination? {
        guard row.hasMore else { return nil }
        if row.isCollectionShelf { return collectionShelfFilter(for: row) }
        if row.type == .allMovies || row.type == .allSeries {
            return allItemsFilter(row.type == .allMovies ? .movie : .series)
        }
        guard let grid = HomeShowAll.grid(for: row, latestLibraryID: latestLibraryScope(for: row)) else { return nil }
        let title = viewModel?.customTitle(forRow: row.id) ?? HomeShowAll.title(for: row)
        // A library row belongs to one server; every other row merges all of them.
        if row.type == .libraryLatest, let libraryID = row.libraryID {
            let library = MediaLibrary(
                id: libraryID, name: row.libraryName ?? "", collectionType: row.collectionType,
                serverID: row.serverID
            )
            return FilterDestination(
                title: title,
                query: grid.query,
                cacheScope: FilterCacheScope(
                    key: FilterCacheKey.Home.row(row.id),
                    identity: viewModel?.gridIdentity(forLibrary: library) ?? appState.cacheIdentity
                        ?? CacheIdentity(serverID: "", userID: "")
                ),
                defaultSort: grid.defaultSort,
                serverID: viewModel?.sources.first(where: { $0.serverID == row.serverID && !$0.isActive })?.serverID
            )
        }
        return FilterDestination(
            title: title,
            query: grid.query,
            cacheScope: homeTileScope(FilterCacheKey.Home.row(row.id)),
            sortScope: grid.offersSort ? sortScopeID.map { LibrarySortScope.homeRow(row.id, scope: $0) } : nil,
            defaultSort: grid.defaultSort,
            hidesAudioPlaylists: grid.hidesAudioPlaylists,
            hidesVirtualItems: grid.hidesVirtualItems,
            sources: combinedSources
        )
    }

    /// Latest Movies and Latest Shows leave hidden libraries out. A grid pages one library or the
    /// whole server, so with exactly one library of the kind left it pages that one; with several
    /// left, or across combined servers, the grid lists the hidden ones too.
    private func latestLibraryScope(for row: HomeRowData) -> String? {
        guard combinedSources == nil, let vm = viewModel else { return nil }
        let kind: LibraryType
        switch row.type {
        case .latestMovies: kind = .movies
        case .latestShows: kind = .tvshows
        default: return nil
        }
        let ofKind = vm.myMediaLibraries.filter { $0.type == kind }
        let shown = ofKind.filter { !vm.libraryLayout.isHidden($0, fallbackServerID: vm.serverID) }
        guard shown.count == 1, ofKind.count > 1 else { return nil }
        return shown[0].id
    }

    /// Every movie or every series on every combined server, alphabetical. The grid behind both the
    /// rows' Show All and My Media's "All" tiles (Sodalite#240), so the two share one cache slot and
    /// one remembered sort.
    private func allItemsFilter(_ type: MediaKind) -> FilterDestination {
        let rowType: HomeRowType = type == .movie ? .allMovies : .allSeries
        return FilterDestination(
            title: String(localized: type == .movie ? "home.allMovies" : "home.allSeries"),
            query: MediaQuery(
                kinds: [type],
                sort: [.title],
                direction: .ascending,
                page: .first(50),
                fields: .row
            ),
            cacheScope: homeTileScope(FilterCacheKey.Home.row(rowType.rawValue)),
            sortScope: sortScopeID.map { LibrarySortScope.homeRow(rowType.rawValue, scope: $0) },
            sources: combinedSources
        )
    }

    /// A shelf that filled its fetch has more folders behind it: the whole library, in the same
    /// one-level, server-ordered shape the row asked for.
    private func collectionShelfFilter(for row: HomeRowData) -> FilterDestination? {
        guard let libraryID = row.libraryID,
              row.items.count >= HomeViewModel.collectionShelfQuery(libraryID: libraryID).page.limit ?? 0
        else { return nil }
        let library = MediaLibrary(
            id: libraryID, name: row.libraryName ?? "", type: .boxsets, serverID: row.serverID
        )
        return FilterDestination(
            title: library.name,
            query: HomeViewModel.collectionShelfQuery(libraryID: libraryID, limit: 50),
            cacheScope: FilterCacheScope(
                key: FilterCacheKey.Home.row(row.id),
                identity: viewModel?.gridIdentity(forLibrary: library) ?? appState.cacheIdentity
                    ?? CacheIdentity(serverID: "", userID: "")
            ),
            serverID: viewModel?.sources.first(where: { $0.serverID == row.serverID && !$0.isActive })?.serverID
        )
    }

    private func makeFilter(for tag: TagCardData, type: HomeRowType) -> FilterDestination {
        FilterDestination(
            title: tag.name,
            query: MediaQuery(
                kinds: [.movie, .series],
                sort: [.title],
                direction: .ascending,
                page: .first(50),
                genres: [tag.name],
                // Mirrors precomputeGenreCaches, which pre-warms this exact cache key.
                fields: .row
            ),
            // Without a cache scope FilteredGridView.init falls to the empty-state branch with isLoading=true on every visit (the brief flash on opening a genre tile). Tag name is a stable enough key, once the session is in the scope: "Action" is the same name on every server.
            cacheScope: homeTileScope(FilterCacheKey.Home.genre(name: tag.name)),
            sortScope: sortScopeID.map { LibrarySortScope.genre(name: tag.name, scope: $0) },
            sources: combinedSources
        )
    }

    private func makeLibraryFilter(for library: MediaLibrary) -> FilterDestination {
        if let type = MyMediaLibraries.aggregateType(library) { return allItemsFilter(type) }
        let grouping = HomeRowConfig.collectionGrouping(scope: appState.profileKey?.storageScope ?? "")
        let query = MyMediaLibraries.gridQuery(
            for: library, grouping: grouping,
            scopesCollections: MyMediaLibraries.scopesCollections(library, among: viewModel?.myMediaLibraries ?? [])
        )
        return FilterDestination(
            title: library.name,
            query: query,
            cacheScope: FilterCacheScope(
                key: FilterCacheKey.Home.library(id: library.id, grouping: grouping),
                identity: viewModel?.gridIdentity(forLibrary: library) ?? appState.cacheIdentity
                    ?? CacheIdentity(serverID: "", userID: "")
            ),
            sortScope: sortScopeID.map { LibrarySortScope.library(id: library.id, scope: $0) },
            hidesAudioPlaylists: MyMediaLibraries.hidesAudioPlaylists(library.type),
            serverID: viewModel?.sources.first(where: { $0.serverID == library.serverID && !$0.isActive })?.serverID
        )
    }

    /// Profile scope the sort choice is filed under; nil only before a session exists, which is also
    /// when no tile can be tapped.
    private var sortScopeID: String? {
        appState.profileKey?.storageScope
    }
}

struct FilterDestination: Identifiable, Hashable {
    let id = UUID()
    let title: String
    let query: MediaQuery
    /// TMDB watch-provider id augmenting the studio filter with Jellyseerr's live "streaming now" list, picking up studio-tag-less titles (Modern Family on Disney+, Suits on Netflix). nil runs only the studio match.
    var smartProviderID: Int?
    /// ISO 3166-1 alpha-2 region for smartProviderID; TMDB watch-provider data is region-specific (Disney+ DE != US), defaults to Locale.current.
    var smartProviderRegion: String?
    /// Where FilteredGridView caches this tile's results: the key, independent of smartProviderID so broadcast-only tiles (ABC/NBC/CBS) still cache and feed the empty-tile-hide pass, plus the session that fetched them. nil leaves the tile uncached.
    var cacheScope: FilterCacheScope?
    /// Where the grid's sort choice is stored (Sodalite#78); nil leaves the tile on `defaultSort` without a control.
    var sortScope: LibrarySortScope?
    /// The order the grid opens in; a Home row's Show All keeps the row's own (Sodalite#258).
    var defaultSort: LibrarySort = .default
    /// Playlists view only: drop the audio playlists the type filter cannot separate (see FilteredGridView).
    var hidesAudioPlaylists = false
    /// Behind a Recently Released row: drop entries without a file, as the row does.
    var hidesVirtualItems = false
    /// The secondary server a combined Home's library tile belongs to; nil browses the active one.
    var serverID: String? = nil
    /// A combined Home's servers for a genre or provider tile; the grid pages through all of them.
    var sources: [HomeSource]? = nil

    // Identity is the per-instance id; the sources carry services, which have no equality.
    static func == (lhs: FilterDestination, rhs: FilterDestination) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}


/// One quiet line above the shelf naming the servers that did not answer this round (Sodalite#85).
private struct CombinedHomeNotice: View {
    let serverNames: [String]

    @Environment(\.horizontalSizeClass) private var hSizeClass
    @Environment(\.shellPaysLeadingInset) private var shellPaysLeading
    private var metrics: LayoutMetrics { LayoutMetrics.current(hSizeClass) }

    var body: some View {
        Text(String(
            format: String(localized: "home.serverUnreachable.format", defaultValue: "%@ is not reachable right now"),
            serverNames.formatted(.list(type: .and))
        ))
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.leading, metrics.rowLeading(shellPaysLeading: shellPaysLeading))
        .padding(.trailing, metrics.rowInset)
    }
}

/// Keeps `HomeView.playerCoverUp` current from the player presence notification (audit FR-BRW-1).
private struct PlayerCoverTracker: ViewModifier {
    @Binding var isUp: Bool

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: .playerModalPresenceDidChange)) { _ in
            isUp = PlayerModalPresence.isPlayerCoverUp
            // The modal chain can still list the player in its didDisappear; look once more.
            if isUp {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(600))
                    isUp = PlayerModalPresence.isPlayerCoverUp
                }
            }
        }
    }
}

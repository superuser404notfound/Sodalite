import SwiftUI

/// Watch-status narrowing for the library grids (Sodalite#17). Maps to Jellyfin's `Filters`; `.all` sends nothing (the default).
enum WatchStatusFilter: String, CaseIterable, Hashable {
    case all
    case unwatched
    case watched

    /// The state filter the watch control asks for, nil for the unfiltered default.
    var itemState: ItemStateFilter? {
        switch self {
        case .all: nil
        case .unwatched: .unplayed
        case .watched: .played
        }
    }

    var localizedTitle: LocalizedStringKey {
        switch self {
        case .all: "library.filter.all"
        case .unwatched: "library.filter.unwatched"
        case .watched: "library.filter.watched"
        }
    }

    var systemImage: String {
        switch self {
        case .all: "eye"
        case .unwatched: "circle"
        case .watched: "checkmark.circle"
        }
    }
}

private extension View {
    func headerInsets(metrics: LayoutMetrics, railClearance: CGFloat) -> some View {
        self
            .padding(.horizontal, metrics.gridInset)
            // The rail runs the full height, so the header keeps out of it too.
            .padding(.trailing, railClearance)
            .padding(.top, 20)
    }
}

struct FilteredGridView: View {
    @Environment(\.appState) private var appState
    @Environment(\.dependencies) private var dependencies
    @Environment(\.serverSession) private var serverSessionOverride
    /// The item's own server in a combined Home, the active one otherwise (Sodalite#85).
    private var session: ServerSession { serverSessionOverride ?? dependencies.sessionRegistry.active }
    private var sessionUserID: String? { session.isActive ? appState.activeUser?.id : session.userID }
    @State private var items: [MediaItem]
    @State private var isLoading: Bool
    @State private var selectedItem: MediaItem?
    /// How `selectedItem` opens: a card's Play opens its detail page straight into the player.
    @State private var selectedPlays = false
    @State private var selectedPlaysFromBeginning = false
    /// A folder tapped in a folder-browsed library; opens its own grid one level down (Sodalite#180).
    @State private var selectedFolder: MediaItem?
    @State private var showPlayer = false
    @State private var playItem: MediaItem?
    @State private var playQueue: [MediaItem] = []
    @State private var watchFilter: WatchStatusFilter = .all
    /// Hydrated from LibrarySortStore in init, not .task: the cache hydration below depends on it (a
    /// non-default sort must not paint the cached default order), and .task runs a frame too late.
    @State private var sort: LibrarySort
    @State private var showSortSheet = false
    @State private var showWatchFilterSheet = false
    /// The filter menu (Sodalite#252). Not remembered, like the watch choice: a library opens
    /// unfiltered. The panel edits `filterDraft` and the grid adopts it when the panel closes, so
    /// ticking five boxes reloads once.
    @State private var filterSelection = LibraryFilterSelection()
    @State private var filterDraft = LibraryFilterSelection()
    @State private var showFilterSheet = false
    /// Loaded when the menu first opens, then kept for the life of the grid.
    @State private var facets: LibraryFacets?
    @State private var facetsLoading = false
    /// Presents the single-field sheet that fills the server's empty URL slot (iOS only; tvOS has
    /// no URL editor).
    @State private var showAddURLSheet = false
    @FocusState private var focusedItemID: String?
    /// The plain grid's slots (Sodalite#86); merged and smart-provider grids keep `items`.
    @State private var store: SparseGridStore
    @FocusState private var focusedSlot: Int?
    /// The reload key the store was started under; a reappear with the same key revalidates instead.
    @State private var storeKey: ReloadKey?
    /// Alphabet rail (Sodalite#86): letter to slot, against the same query the grid pages.
    @State private var resolver: AlphabetJumpResolver?
    @State private var railBaseQuery: MediaQuery?
    @State private var jumpTask: Task<Void, Never>?
    @State private var gridLetter: String?
    @State private var rejectedLetter: (letter: String, attempt: Int)?
    /// A committed jump's slot. Leaving the rail to the left also moves focus geometrically, and
    /// that move lands after ours, so for half a second any other arrival is sent back here.
    @State private var pendingFocusSlot: Int?
    /// The same redirect for the in-memory grids, keyed by item.
    @State private var pendingFocusKey: String?
    /// A letter resolved before the server total, landed once it arrives (Sodalite#203).
    @State private var heldLanding: (raw: Int, letter: String, commit: Bool)?
    @State private var scrollPosition = ScrollPosition()
    @State private var gridGeometry = GridScrollGeometry(gridTop: 0, gridWidth: 0, cellHeight: 0, columnMinimum: 0, spacing: 0)
    @Environment(\.dismiss) private var dismiss

    /// Distinguishes "fetch failed, nothing to show" (retry state) from "server says empty".
    @State private var loadFailed = false
    /// Stamped per loadItems run, checked after each await so a superseded run (filter flip, retry) can't write over the newer one.
    @State private var loadGeneration = 0
    @State private var isLoadingMore = false
    /// True once loadMore appended a page this cycle; the refresh keeps appended pages instead of truncating to page 1. Explicit flag, not a prefix heuristic: a page-1 server reorder breaks prefix comparison.
    @State private var didPaginate = false

    let title: String
    let query: MediaQuery
    /// TMDB watch-provider id: after the studio filter resolves, augment with Jellyseerr's "streaming now" list so studio-tag-less titles surface under their service (Modern Family on Disney+).
    let smartProviderID: Int?
    let smartProviderRegion: String?
    /// Where this grid's results are cached: key + the session that fetched them. nil disables caching entirely; the two never travel apart, so a key cannot be written unscoped.
    let cacheScope: FilterCacheScope?
    /// Where this grid's sort choice is stored (Sodalite#78); nil hides the control. Streaming-provider
    /// tiles pass nil: their list is merged client-side from two phases, so a server sort would only
    /// order half of it.
    let sortScope: LibrarySortScope?
    /// The order the grid opens in until the profile picks another, and the only order it caches.
    /// Title A-Z everywhere except behind a Home row's Show All, which keeps the row's order
    /// (Sodalite#258).
    let defaultSort: LibrarySort
    /// Playlists grid only: Jellyfin answers IncludeItemTypes=Playlist with audio and video playlists
    /// alike, and `MediaType` on a Playlist is a computed property, so no server-side filter holds
    /// across versions (Sodalite#73). A music playlist has no detail screen to open, so it is dropped
    /// here instead. nil-tolerant: an unknown media type stays visible.
    let hidesAudioPlaylists: Bool
    /// Behind a Recently Released row: entries the library lists without a file have nothing to play,
    /// and the row drops them too (`HomeReleaseRowQuery.airedOnly`).
    let hidesVirtualItems: Bool
    /// A combined Home's servers, active first; with more than one the grid pages through all of
    /// them (Sodalite#85). nil or one entry keeps the single-server path.
    let sources: [HomeSource]?
    /// The root of a pinned library's tab (tvOS) rather than a screen opened from Home: the shell
    /// bar stays, and there is nothing to go back to.
    let isTabRoot: Bool
    /// A notification that changes what this grid lists: the Favorites tab reloads on a favorite
    /// added or removed anywhere (Sodalite#270). The reload keeps the grid and its focus, it runs the
    /// same load as a return to the page.
    let reloadsOn: Notification.Name?
    @State private var externalReloads = 0
    /// The last load or reload, whatever asked for it.
    @State private var reloadedAt = Date.now
    /// A refresh came due while the grid was out of sight (another tab, the player up). It runs
    /// once when the grid shows again instead of fetching pages nobody is looking at.
    @State private var refreshIsDue = false
    @Environment(\.shellPageIsShown) private var pageIsShown
    @State private var mergedGrid = MergedGridState()
    /// A combined provider grid whose secondary dropped out this round: shown, never cached.
    @State private var combinedIncomplete = false
    private var isMerged: Bool { (sources?.count ?? 0) > 1 }
    private var paging: LibraryGridPaging {
        LibraryGridPaging.mode(sources: sources, smartProviderID: smartProviderID, query: query, capabilities: session.capabilities)
    }
    /// Every grid that pages one server's list by offset: fixed slots, a page fetched where it is looked at.
    private var usesSparseGrid: Bool { paging == .sparse }
    /// Set while a grid pages forward by cursor; nil on every other grid.
    @State private var cursorPager: CursorGridPager?
    /// The key the cursor pager was built under, so a reload under the same key refills the grid.
    @State private var cursorPagerKey: ReloadKey?
    /// One level of a folder tree (Sodalite#180): only `MyMediaLibraries.folderQuery` asks non-recursively.
    private var browsesFolders: Bool { !query.recursive }
    /// Home videos are 16:9 stills, so a folder grid lays out wide cards. Anything else takes the
    /// shape the server reports for its covers (`ArtworkShape`), so a folder of landscape box sets
    /// opens as a landscape grid.
    private var cardStyle: MediaCardStyle {
        if browsesFolders { return .landscape }
        // The head decides: the shape is the folder's, not each cover's, and reading only the
        // head keeps this off the length of a sparse library.
        let head = usesSparseGrid ? (0..<60).compactMap(store.item(at:)) : Array(items.prefix(60))
        return ArtworkShape.style(for: head, default: .poster)
    }
    /// `style` is read once per body by the caller: `cardStyle` walks 60 items, and calling it per
    /// cell made every focus move cost a few thousand style lookups (BRW-209).
    private func gridImageURL(for item: MediaItem, style: MediaCardStyle) -> URL? {
        if browsesFolders { return dependencies.artworkService.folderBrowseArtworkURL(for: item) }
        return dependencies.artworkService.posterURL(for: item, maxWidth: ArtworkShape.imageWidth(for: style))
    }

    init(
        title: String,
        query: MediaQuery,
        smartProviderID: Int? = nil,
        smartProviderRegion: String? = nil,
        cacheScope: FilterCacheScope? = nil,
        sortScope: LibrarySortScope? = nil,
        defaultSort: LibrarySort = .default,
        hidesAudioPlaylists: Bool = false,
        hidesVirtualItems: Bool = false,
        sources: [HomeSource]? = nil,
        isTabRoot: Bool = false,
        reloadsOn: Notification.Name? = nil
    ) {
        self.isTabRoot = isTabRoot
        self.reloadsOn = reloadsOn
        self.title = title
        self.query = query
        self.smartProviderID = smartProviderID
        self.smartProviderRegion = smartProviderRegion
        self.cacheScope = cacheScope
        self.sortScope = sortScope
        self.defaultSort = defaultSort
        self.hidesAudioPlaylists = hidesAudioPlaylists
        self.hidesVirtualItems = hidesVirtualItems
        self.sources = sources
        let storedSort = sortScope.map { LibrarySortStore.sort($0, fallback: defaultSort) } ?? defaultSort
        _sort = State(initialValue: storedSort)
        // Hydrate from FilterCache in init so the first render paints the cached grid; doing it in .task means a frame with isLoading=true first (the brief loading flash on every tap).
        // Only the default sort: the cache holds one order per key, so a custom sort would paint the
        // alphabetical list and then reshuffle it once the fetch lands.
        // The session and its capabilities are not in reach yet, so a grid that turns out to page by
        // cursor takes the seed out of the store when it loads.
        let sparse = LibraryGridPaging.pagesOneServer(sources: sources, smartProviderID: smartProviderID, query: query)
        if storedSort == defaultSort,
           let scope = cacheScope,
           let cached = FilterCache.shared.homeFilterItems(filterKey: scope.key, identity: scope.identity),
           !cached.isEmpty {
            _items = State(initialValue: sparse ? [] : cached)
            _store = State(initialValue: SparseGridStore(pageSize: query.page.limit ?? 50, seed: sparse ? cached : []))
            _isLoading = State(initialValue: false)
        } else {
            _items = State(initialValue: [])
            _store = State(initialValue: SparseGridStore(pageSize: query.page.limit ?? 50))
            _isLoading = State(initialValue: true)
        }
    }

    @Environment(\.horizontalSizeClass) private var hSizeClass
    private var metrics: LayoutMetrics { LayoutMetrics.current(hSizeClass) }

    var body: some View {
        // The page width for the cards' fit comes from here: a GeometryReader takes the space it is
        // offered and never grows with what it holds, so a width caught mid-transition cannot size
        // the cards, widen the scroll view and keep itself (see `MyMediaTabView.content`).
        GeometryReader { geometry in
            ScrollView {
                VStack {
                    header
                    if isLoading {
                        VStack(spacing: 16) {
                            ProgressView()
                            // Focusable element so Menu button works during loading
                            Button("") { dismiss() }
                                .opacity(0)
                        }
                        .frame(maxWidth: .infinity, minHeight: 400)
                    } else if let state = unreachableState {
                        ServerUnreachableView(
                            state: state,
                            serverName: appState.activeServer?.name ?? "",
                            onAddExternalAddress: ServerUnreachableView.addExternalAddressAction(
                                state: state,
                                server: appState.activeServer,
                                present: { showAddURLSheet = true }
                            ),
                            onRetry: { await retry() },
                            onOpenDownloads: dependencies.downloadStore.items.isEmpty ? nil : { appState.requestedTab = .downloads }
                        )
                        .frame(maxWidth: .infinity, minHeight: 400)
                    } else if gridIsEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "film")
                                .font(.system(size: 40))
                                .foregroundStyle(.tertiary)
                            // A filter that matches nothing is not an empty library, and the
                            // way out is right here instead of back up at the Filter button.
                            Text(filterSelection.isEmpty ? "library.empty.message" : "library.filter.noMatch")
                                .foregroundStyle(.secondary)
                            if !filterSelection.isEmpty {
                                Button {
                                    filterSelection = LibraryFilterSelection()
                                    filterDraft = filterSelection
                                } label: {
                                    Text("library.filter.clearAll")
                                        .font(.body)
                                        .padding(.horizontal, 32)
                                        .padding(.vertical, 12)
                                }
                                .buttonStyle(SettingsTileButtonStyle())
                            } else if !isTabRoot {
                                Button { dismiss() } label: {
                                    Text("common.back")
                                        .font(.body)
                                        .padding(.horizontal, 32)
                                        .padding(.vertical, 12)
                                }
                                .buttonStyle(SettingsTileButtonStyle())
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 400)
                        // The button sits centred under a left-aligned action row, and Down from
                        // there only looks straight below. A full-width section catches the move.
                        .focusSectionCompat()
                    } else {
                        let style = cardStyle
                        LazyVGrid(columns: [
                            GridItem(
                                .adaptive(minimum: columnMinimum),
                                spacing: metrics.gridSpacing
                            )
                        ], spacing: metrics.gridSpacing) {
                            if usesSparseGrid {
                                ForEach(store.visibleIndices, id: \.self) { index in
                                    sparseCell(index, style: style)
                                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                            if gridGeometry.cellHeight != height { gridGeometry.cellHeight = height }
                                        }
                                        .onAppear { store.slotAppeared(index) }
                                        .onDisappear { store.slotDisappeared(index) }
                                }
                            } else {
                            ForEach(items, id: \.originKey) { item in
                                Button {
                                    open(item)
                                } label: {
                                    MediaCard(
                                        item: item,
                                        imageURL: gridImageURL(for: item, style: style),
                                        style: style,
                                        isFocused: focusedItemID == item.originKey,
                                        fitWidth: cardFitWidth
                                    )
                                }
                                .buttonStyle(GridCardButtonStyle())
                                .focused($focusedItemID, equals: item.originKey)
                                .mediaContextMenu(for: item) { open($0) }
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                    if gridGeometry.cellHeight != height { gridGeometry.cellHeight = height }
                                }
                                .onAppear { loadMoreIfNeeded(after: item) }
                            }
                            }
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.gridSpace)) } action: { frame in
                            gridGeometry.gridTop = frame.minY
                            gridGeometry.gridWidth = frame.width
                            gridGeometry.columnMinimum = columnMinimum
                            gridGeometry.spacing = metrics.gridSpacing
                        }
                        // A title has its column to itself here, so it gets two lines before it is
                        // cut ("Another Cinderell…" in one, UI round 2026-12-13).
                        .environment(\.mediaCardTitleLines, 2)
                        .padding(.horizontal, metrics.gridInset)
                        .padding(.trailing, showsRail ? Self.railClearance : 0)
                        .padding(.vertical, 40)
                        #if os(iOS)
                        .scrollTargetLayout()
                        .onScrollTargetVisibilityChange(idType: Int.self) { ids in
                            guard let top = ids.min(), let item = store.item(at: top) else { return }
                            gridLetter = AlphabetIndex.letter(for: item.sortName ?? item.name)
                        }
                        .onScrollTargetVisibilityChange(idType: String.self) { ids in
                            let visible = Set(ids)
                            guard let item = items.first(where: { visible.contains($0.originKey) }) else { return }
                            gridLetter = AlphabetIndex.letter(for: item.sortName ?? item.name)
                        }
                        #endif
                        .modifier(GridBadgeEnrichment(
                            sparse: usesSparseGrid, revision: store.loadedRevision,
                            sparseItems: { store.loadedItems }, items: items
                        ))

                        if isLoadingMore {
                            ProgressView()
                                .padding(.bottom, 40)
                        }
                    }
                }
                .coordinateSpace(.named(Self.gridSpace))
                .hidesSystemScrollIndex(showsRail)
            }
            .scrollPosition($scrollPosition)
            .pullsToRefresh()
            .onChange(of: geometry.size.width, initial: true) { _, width in pageWidth = width }
            .overlay(alignment: .trailing) {
                if showsRail { rail }
            }
        }
        .refreshesPage("library", isUncovered: selectedItem == nil, reload: refreshPage)
        // On the grid only, so a detail page pushed from here does not inherit it.
        .environment(\.playMediaItem, PlayMediaItemAction { item, fromBeginning in
            selectedPlays = true
            selectedPlaysFromBeginning = fromBeginning
            selectedItem = item
        })
        .overlay {
            if let userID = sessionUserID {
                PlayerLauncher(
                    isPresented: $showPlayer,
                    item: showPlayer ? playItem : nil,
                    startFromBeginning: true,
                    playbackService: session.backend.playback,
                    backend: session.backend,
                    itemService: session.backend.items,
                    userID: userID,
                    preferences: dependencies.playbackPreferences,
                    trackMemory: dependencies.trackSelectionMemory,
                    spoilerPolicy: dependencies.spoilerPolicy(userID: appState.activeUser?.id),
                    cachedPlaybackInfo: nil,
                    preferredMediaSourceID: nil,
                    playQueue: playQueue
                )
                .allowsHitTesting(false)
            }
        }
        .onChange(of: appState.requestPlayerDismissal) { _, _ in
            if showPlayer { showPlayer = false }
        }
        // iOS keeps the bar: the grid is pushed there, and the bar carries its way back.
        .hidesNavigationBarChrome()
        .hidesShellTabBar(!isTabRoot)
        .detailDestination(item: $selectedItem) { item in
            DetailRouterView(item: item, autoPlay: selectedPlays, autoPlayFromBeginning: selectedPlaysFromBeginning)
        }
        // A tab root's folders take the screen the way a pushed settings page does.
        .navigationDestination(item: $selectedFolder) { folder in
            // The library's sort scope carries down, so one choice orders the whole tree.
            FilteredGridView(
                title: folder.name,
                query: MyMediaLibraries.folderQuery(parentID: folder.id),
                cacheScope: cacheScope.map {
                    FilterCacheScope(key: FilterCacheKey.Home.folder(id: folder.id), identity: $0.identity)
                },
                sortScope: sortScope
            )
            .detailCoverPush()
            .hidesShellTabBar(isTabRoot)
        }
        .menuPresentation(isPresented: $showWatchFilterSheet) {
            WatchFilterSheet(
                selection: watchFilter,
                tintColor: dependencies.appearancePreferences.effectiveTint(
                    isSupporter: dependencies.storeKitService.isSupporter
                ),
                onSelect: { watchFilter = $0 }
            )
        }
        .menuPresentation(isPresented: $showSortSheet) {
            LibrarySortSheet(
                selection: sort,
                tintColor: dependencies.appearancePreferences.effectiveTint(
                    isSupporter: dependencies.storeKitService.isSupporter
                ),
                onSelect: { newSort in
                    sort = newSort
                    guard let sortScope else { return }
                    LibrarySortStore.setSort(newSort, scope: sortScope)
                    // CloudSyncService listens for this and marks the server record dirty. Deliberately
                    // not .homeConfigDidChange: that one also makes HomeView reload every row, which a
                    // sort change inside one grid has no reason to do.
                    NotificationCenter.default.post(name: .librarySortDidChange, object: nil)
                }
            )
        }
        .menuPresentation(isPresented: $showFilterSheet, onDismiss: {
            if filterDraft != filterSelection { filterSelection = filterDraft }
        }) {
            LibraryFilterSheet(
                selection: $filterDraft,
                groups: LibraryFilterGroups.visible(for: query, facets: facets),
                facets: facets,
                isLoadingFacets: facetsLoading,
                tintColor: dependencies.appearancePreferences.effectiveTint(
                    isSupporter: dependencies.storeKitService.isSupporter
                ),
                offersFavorites: sources.map(FavoritesAvailability.offers) ?? session.capabilities.favorites
            )
        }
        // The fix for an off-network server, offered where the failure is (Sodalite#122).
        .addExternalAddressSheet(isPresented: $showAddURLSheet)
        .onChange(of: reloadKey) { _, _ in
            // Drop the now-mismatched grid immediately (else stale-while-revalidate briefly shows watched items under "Unwatched", or the old order under a new sort); the keyed task refetches.
            items = []
            isLoading = true
            loadFailed = false
            didPaginate = false
            mergedGrid.reset()
            store.reset()
            storeKey = nil
            jumpTask?.cancel()
            gridLetter = nil
            rejectedLetter = nil
            pendingFocusSlot = nil
            pendingFocusKey = nil
            heldLanding = nil
        }
        .onChange(of: store.knowsTotal) { _, knows in
            guard knows, let held = heldLanding else { return }
            heldLanding = nil
            land(on: held.raw, letter: held.letter, commit: held.commit)
        }
        .onChange(of: focusedSlot) { _, slot in
            if let target = pendingFocusSlot, let slot {
                if slot != target {
                    // Set inside the engine's own transition the assignment is dropped; one turn
                    // of the main actor later it sticks.
                    Task { focusedSlot = target }
                    return
                }
            }
            guard let slot, let item = store.item(at: slot) else { return }
            gridLetter = AlphabetIndex.letter(for: item.sortName ?? item.name)
        }
        .onChange(of: focusedItemID) { _, key in
            if let target = pendingFocusKey, let key, key != target {
                Task { focusedItemID = target }
                return
            }
            guard let key, let item = items.first(where: { $0.originKey == key }) else { return }
            gridLetter = AlphabetIndex.letter(for: item.sortName ?? item.name)
        }
        .onChange(of: store.firstPage) { _, state in
            guard usesSparseGrid else { return }
            switch state {
            case .loading:
                break
            case .failed:
                loadFailed = store.slots.isEmpty
                isLoading = false
            case .loaded(let page):
                loadFailed = false
                isLoading = false
                // Same rule as before: only the unfiltered default order feeds init hydration.
                if let scope = cacheScope, watchFilter == .all, filterSelection.isEmpty, sort == defaultSort {
                    FilterCache.shared.setHomeFilterItems(
                        browsable(page), filterKey: scope.key, identity: scope.identity
                    )
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: reloadsOn ?? Self.neverPosted)) { _ in
            reloadInPlace()
        }
        // On tvOS the detail page is a cover, so closing it never re-runs the keyed task the way a
        // pop does, and the grid kept whatever it loaded first: metadata edited on another device
        // showed correctly on the detail page and stale on the grid behind it. Coming back from
        // a detail page, or to the app the next morning, revalidates in place (focus stays).
        .onChange(of: selectedItem == nil) { _, closed in
            if closed { refreshIsDue = false; reloadInPlace() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AppActivity.didBecomeActive)) { _ in
            requestRefresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .itemMetadataDidChange)) { _ in
            requestRefresh()
        }
        .onChange(of: pageIsShown) { _, _ in runDueRefresh() }
        .onReceive(NotificationCenter.default.publisher(for: .playerModalPresenceDidChange)) { _ in
            runDueRefresh()
        }
        .task(id: LoadTrigger(key: reloadKey, external: externalReloads)) {
            await loadItems()
            // No forced first-item focus: the Picker (always rendered) plus each state's own focusable anchor means back never closes the app. Nudging to item 0 was harmful: a Picker switch clears items, dropping focusedItemID to nil, and this keyed task would yank focus off the Picker mid-browse.
        }
    }

    /// What the grid shows instead of a grid, off the same verdict Home reads (Sodalite#122).
    ///
    /// This screen used to render "Couldn't reach your server. Check the connection and try again.",
    /// the exact sentence #122 removed from Home and did not reach here. Off Wi-Fi it is not merely
    /// vague, it is a wrong lead: the connection is fine, the address is the problem, and it sends
    /// the reader to restart a router they are nowhere near.
    private var unreachableState: ServerReachability? {
        appState.serverReachability.blockingState(
            hasContent: usesSparseGrid ? !store.slots.isEmpty : !items.isEmpty,
            loadFailedEntirely: loadFailed
        )
    }

    /// Decided from the cached seed too, so a revisit draws the rail and its clearance from the
    /// first frame (Sodalite#203); `land` is what waits for the server total.
    private var showsRail: Bool {
        LibraryGridPaging.showsRail(
            mode: paging, capabilities: session.capabilities, sortKey: sort.key,
            total: usesSparseGrid ? store.slots.count : items.count
        )
    }

    /// The page's width, from the GeometryReader around the scroll view, never read off the grid:
    /// a grid whose cards spill over their columns grows, and a width measured on it would keep
    /// the spill.
    @State private var pageWidth: CGFloat = 0

    /// What one column of the grid is wide, the `.adaptive` rule over the width the paddings leave.
    /// nil before the page is measured.
    private var cardFitWidth: CGFloat? {
        let width = pageWidth - 2 * metrics.gridInset - (showsRail ? Self.railClearance : 0)
        let columns = GridScrollGeometry.columns(width: width, minimum: columnMinimum, spacing: metrics.gridSpacing)
        guard columns > 0 else { return nil }
        return ((width - CGFloat(columns - 1) * metrics.gridSpacing) / CGFloat(columns)).rounded(.down)
    }

    /// Measured against the grid's own width, which already excludes the rail's clearance, so the
    /// rail never costs a column.
    private var columnMinimum: CGFloat {
        GridScrollGeometry.columnMinimum(
            base: metrics.gridColumnMinimum(for: cardStyle, cardScale: dependencies.appearancePreferences.cardScale),
            width: gridGeometry.gridWidth,
            reserved: showsRail ? Self.railClearance : 0,
            spacing: metrics.gridSpacing
        )
    }

    nonisolated private static let gridSpace = "FilteredGridView.content"
    /// Room above the landed row for the focused card's lift.
    private static let jumpTopMargin: CGFloat = 40

    #if os(tvOS)
    private static let railClearance: CGFloat = 48
    #else
    private static let railClearance: CGFloat = 24
    #endif

    private var rail: some View {
        AlphabetRail(
            letters: AlphabetIndex.railLetters(descending: sort.descending),
            highlighted: gridLetter,
            rejected: rejectedLetter,
            onLetter: { jump(to: $0, commit: false) },
            onCommit: { jump(to: $0, commit: true) }
        )
        .padding(.trailing, metrics.gridInset / 2)
        #if os(iOS)
        // The cover's close button sits in the top trailing corner; the rail starts below it.
        .padding(.top, 56)
        #endif
    }

    /// A settled letter scrolls the grid to its first slot; a commit also moves focus there. The
    /// slot's page is pushed to the front, so only the destination is fetched.
    private func jump(to letter: String, commit: Bool) {
        jumpTask?.cancel()
        heldLanding = nil
        guard usesSparseGrid else {
            jumpInLoadedItems(to: letter, commit: commit)
            return
        }
        // A commit on a letter already resolved lands now, ahead of the focus engine's own move
        // off the rail; anything else waits for the count.
        if commit, let raw = resolver?.cachedSlot(for: letter, descending: sort.descending) {
            land(on: raw, letter: letter, commit: true)
            return
        }
        jumpTask = Task {
            if !commit {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
            }
            guard let resolver, let base = railBaseQuery else { return }
            guard let raw = await resolver.slot(for: letter, base: base, descending: sort.descending) else {
                if !Task.isCancelled {
                    rejectedLetter = (letter, (rejectedLetter?.attempt ?? 0) + 1)
                }
                return
            }
            guard !Task.isCancelled else { return }
            land(on: raw, letter: letter, commit: commit)
        }
    }

    /// The in-memory grids: find the letter among the loaded titles, and a combined grid pages on
    /// until it shows up or the servers run dry. A jump to Z in a big combined library therefore
    /// loads everything before it, once; the way back is instant.
    private func jumpInLoadedItems(to letter: String, commit: Bool) {
        jumpTask = Task {
            if !commit {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
            }
            var position = loadedPosition(of: letter)
            while position == nil, canLoadMore, !Task.isCancelled {
                guard !isLoadingMore else {
                    try? await Task.sleep(for: .milliseconds(50))
                    continue
                }
                let before = items.count
                isLoadingMore = true
                await loadMore()
                guard items.count > before else { break }
                position = loadedPosition(of: letter)
            }
            guard !Task.isCancelled else { return }
            guard let position else {
                rejectedLetter = (letter, (rejectedLetter?.attempt ?? 0) + 1)
                return
            }
            gridLetter = letter
            if let rowTop = gridGeometry.rowTop(forPosition: position) {
                scrollPosition.scrollTo(y: max(0, rowTop - Self.jumpTopMargin))
            }
            guard commit else { return }
            let key = items[position].originKey
            #if os(tvOS)
            pendingFocusKey = key
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                if pendingFocusKey == key { pendingFocusKey = nil }
            }
            #endif
            focusedItemID = key
        }
    }

    private func loadedPosition(of letter: String) -> Int? {
        AlphabetIndex.firstPosition(of: letter, in: items.map { $0.sortName ?? $0.name }, descending: sort.descending)
    }

    private func land(on raw: Int, letter: String, commit: Bool) {
        // A cached seed is only the first page, so a slot past it would clamp to its end.
        guard store.knowsTotal else {
            heldLanding = (raw, letter, commit)
            return
        }
        guard let slot = store.visibleIndex(atOrAfter: raw) else { return }
        store.prioritize(slot: slot)
        gridLetter = letter
        if let position = store.visibleIndices.firstIndex(of: slot),
           let rowTop = gridGeometry.rowTop(forPosition: position) {
            // The vertical axis alone, so the grid never slides sideways (see GridScrollGeometry).
            scrollPosition.scrollTo(y: max(0, rowTop - Self.jumpTopMargin))
        }
        guard commit else { return }
        #if os(tvOS)
        pendingFocusSlot = slot
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            if pendingFocusSlot == slot { pendingFocusSlot = nil }
        }
        #endif
        focusedSlot = slot
    }

    private var gridIsEmpty: Bool {
        usesSparseGrid ? store.visibleIndices.isEmpty : items.isEmpty
    }

    private func open(_ item: MediaItem) {
        if item.kind == .folder {
            selectedFolder = item
        } else {
            selectedPlays = false
            selectedItem = item
        }
    }

    /// A slot's card, or its placeholder until the page lands. Both focusable under the slot index,
    /// so focus survives the swap and a jump can land before the page has.
    @ViewBuilder
    private func sparseCell(_ index: Int, style: MediaCardStyle) -> some View {
        if let item = store.item(at: index) {
            Button { open(item) } label: {
                MediaCard(
                    item: item,
                    imageURL: gridImageURL(for: item, style: style),
                    style: style,
                    isFocused: focusedSlot == index,
                    fitWidth: cardFitWidth
                )
            }
            .buttonStyle(GridCardButtonStyle())
            .focused($focusedSlot, equals: index)
            .mediaContextMenu(for: item) { open($0) }
        } else {
            Button {} label: { PlaceholderCard(style: style, isFocused: focusedSlot == index, fitWidth: cardFitWidth) }
                .buttonStyle(GridCardButtonStyle())
                .focused($focusedSlot, equals: index)
        }
    }

    /// Re-probe before re-fetching, else the reload runs against the same stale verdict and paints
    /// this screen straight back.
    ///
    /// Only the probe is awaited, and no loading flag is raised. The fetch behind it needs the full
    /// round of request timeouts to give up on a server that is still down, so a Retry that waited
    /// for it would spin for minutes, which is the bug this screen exists to remove.
    private func retry() async {
        await dependencies.retryAfterFailure()
        Task { await loadItems() }
    }

    /// Phase-1 (studio match), kept separate from `items` so the augment refresh rebuilds the merged grid without re-running the studio query.
    @State private var studioItems: [MediaItem] = []

    /// The resolved TMDB watch-provider augment (phase 2), reused on a reappear instead of
    /// re-running the 10 000-item scan (Sodalite#68, the biggest request the app makes) and the
    /// ~10 Seerr calls that built it (Audit 2026-09-25 BROWSE-6). A NavigationStack push/pop through
    /// this grid's own navigationDestination re-fires `.task(id: reloadKey)` with an unchanged key
    /// (the same quirk HomeView.swift:24 documents against), and the augment does not change between
    /// two detail visits, or across a sort change: only the watch filter narrows it.
    @State private var cachedPhase2Items: [MediaItem] = []
    /// The narrowing `cachedPhase2Items` was resolved under; nil until the first resolve lands.
    @State private var phase2CacheFilter: Phase2Filter?

    /// Both filters narrow phase 2 on the server, so a cached resolve belongs to both.
    struct Phase2Filter: Equatable {
        let watch: WatchStatusFilter
        let menu: LibraryFilterSelection
    }

    private var phase2Filter: Phase2Filter { Phase2Filter(watch: watchFilter, menu: filterSelection) }

    /// Anything that invalidates the loaded page set: a filter flip, a menu change and a sort change
    /// need the same reset (grid, pagination cursor, end marker) before the keyed task refetches.
    /// The alphabet rail counts against the query built under this key, so it follows too.
    private struct ReloadKey: Equatable {
        let filter: WatchStatusFilter
        let menu: LibraryFilterSelection
        let sort: LibrarySort
    }

    private var reloadKey: ReloadKey { ReloadKey(filter: watchFilter, menu: filterSelection, sort: sort) }

    /// The keyed load's id: a new `reloadKey` resets the grid, an external reload under the same key
    /// revalidates it in place (the same path as a return to the page).
    private struct LoadTrigger: Equatable {
        let key: ReloadKey
        let external: Int
    }

    private static let neverPosted = Notification.Name("FilteredGridView.neverPosted")

    /// Out of sight means a hidden tab page, the player over it or a detail cover on top; the cover's
    /// own close reloads anyway.
    private var isOutOfSight: Bool {
        !pageIsShown || PlayerModalPresence.isPlayerCoverUp || selectedItem != nil
    }

    private func reloadInPlace() {
        reloadedAt = .now
        externalReloads &+= 1
    }

    /// The shared page rule. Most returns already reload through the observers above; this adds the
    /// tab page that was hidden, the grid nobody leaves, and the viewer's own pull or Cmd-R.
    private func refreshPage(_ reason: PageRefreshReason) async {
        switch reason {
        case .returned:
            guard PageRefreshPolicy.isStale(checkedAt: reloadedAt, now: .now) else { return }
            reloadInPlace()
        case .idle, .asked:
            reloadedAt = .now
            await loadItems(refillsPages: true, readsAllAgain: reason == .asked)
        }
    }

    private func requestRefresh() {
        if isOutOfSight { refreshIsDue = true } else { reloadInPlace() }
    }

    private func runDueRefresh() {
        guard refreshIsDue else { return }
        guard !isOutOfSight else {
            // The modal chain can still list the player in its didDisappear; look once more, as
            // HomeView's PlayerCoverTracker does.
            guard PlayerModalPresence.isPlayerCoverUp else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                guard refreshIsDue, !isOutOfSight else { return }
                refreshIsDue = false
                reloadInPlace()
            }
            return
        }
        refreshIsDue = false
        reloadInPlace()
    }

    /// The single-server grid's key into `facets.byServer`.
    private var serverKey: String { session.server?.id ?? "" }

    /// `base` narrowed by the menu for one server; nil when that server cannot match at all.
    private func menuNarrowed(_ base: MediaQuery, serverID: String) -> MediaQuery? {
        guard !filterSelection.isEmpty else { return base }
        return filterSelection.applied(to: base, facets: facets?.byServer[serverID])
    }

    /// Title and controls on one line, so the first row of posters starts right under them. The
    /// title, a full-width watch filter and the button row used to take three lines, about 250 pt
    /// of a 1080 pt screen, and the second row of posters was cut in half (Reddit feedback).
    /// A phone has no room for one line, so it keeps the title above the controls.
    @ViewBuilder
    private var header: some View {
        if hSizeClass == .compact {
            VStack(alignment: .leading, spacing: 8) {
                headerTitle
                // Fixed-size pills cannot shrink, so a row wider than the screen pushed the whole
                // page past both edges (TestFlight, 1.1.1 on an iPhone 15 in Portuguese). The
                // collapsed row keeps only the watch filter's label.
                ViewThatFits(in: .horizontal) {
                    controls
                    controls.environment(\.collapsesActionButtonLabel, true)
                }
            }
            .headerInsets(metrics: metrics, railClearance: showsRail ? Self.railClearance : 0)
        } else {
            HStack(alignment: .center, spacing: 24) {
                headerTitle
                    .layoutPriority(1)
                Spacer(minLength: 0)
                #if os(tvOS)
                controls
                    .collapsesActionButtonLabel()
                #else
                // A label that opens under focus never opens on a touch screen, so an iPad and a
                // Mac keep theirs.
                controls
                #endif
            }
            .headerInsets(metrics: metrics, railClearance: showsRail ? Self.railClearance : 0)
            // Up from any column lands on the controls, even from a poster far left of them.
            .focusSectionCompat()
        }
    }

    private var headerTitle: some View {
        Text(title)
            .font(.title3)
            .fontWeight(.semibold)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The watch filter names its choice, the others show their glyph and open their label under
    /// focus (Sodalite#17 for the watch filter, which used to be a segmented control of its own).
    private var controls: some View {
        HStack {
            GlassActionButton(
                title: watchFilter.localizedTitle,
                systemImage: watchFilter.systemImage,
                alwaysShowsLabel: true,
                action: { showWatchFilterSheet = true }
            )
            .accessibilityHint(Text("library.watchFilter.title"))
            GlassActionButton(title: "action.shuffle", systemImage: "shuffle", action: shuffle)
            if sortScope != nil {
                GlassActionButton(
                    title: "library.sort.action",
                    systemImage: "arrow.up.arrow.down",
                    action: { showSortSheet = true }
                )
            }
            // On every grid, streaming tiles included: their two phases are both
            // narrowed, unlike a sort, which could only order one of them.
            GlassActionButton(
                title: "library.filter.title",
                systemImage: "line.3.horizontal.decrease",
                subtitle: filterSelection.isEmpty ? nil : String(filterSelection.activeCount),
                // The count is the only sign a filter is on, so the collapsed row keeps it.
                alwaysShowsLabel: !filterSelection.isEmpty,
                action: openFilterMenu
            )
        }
    }

    private func shuffle() {
        guard let userID = sessionUserID else { return }
        // Draws from what the filter menu leaves, not the whole library.
        guard let base = menuNarrowed(query, serverID: serverKey) else { return }
        // Shows libraries shuffle episodes across the whole
        // library; everything else keeps its own item types.
        var types = query.kinds ?? [.movie]
        let showsSeries = types.contains(.series)
        if showsSeries { types = [.episode] }
        if browsesFolders { types = [.video] }
        let throughSeries = showsSeries && !filterSelection.isEmpty
        Task {
            let queue = throughSeries
                ? await VideoShuffleQueue.buildFromSeries(
                    seriesQuery: base, service: session.backend.library, userID: userID)
                : await VideoShuffleQueue.build(
                    parentID: query.parent,
                    baseQuery: base,
                    itemTypes: types,
                    service: session.backend.library,
                    userID: userID
                )
            guard let first = queue.first else { return }
            playItem = first
            playQueue = queue
            showPlayer = true
        }
    }

    private func openFilterMenu() {
        filterDraft = filterSelection
        showFilterSheet = true
        guard facets == nil, !facetsLoading else { return }
        Task { await loadFacets() }
    }

    /// Every server of a combined grid is asked, a secondary under the same deadline its pages get.
    /// A server that does not answer is left out of the lists; the menu still opens. When none
    /// answers, `facets` stays nil, so the next open of the menu asks again.
    private func loadFacets() async {
        facetsLoading = true
        defer { facetsLoading = false }
        let facetQuery = query
        if isMerged, let sources {
            var answers: [(serverID: String, facets: ServerFacets)] = []
            await withTaskGroup(of: (Int, ServerFacets?).self) { group in
                for (index, source) in sources.enumerated() {
                    let run: @MainActor @Sendable () async -> ServerFacets? = {
                        try? await source.libraryService.getFilterFacets(userID: source.userID, query: facetQuery)
                    }
                    let isActive = source.isActive
                    group.addTask {
                        (index, isActive ? await run() : await Deadline.race(.seconds(4)) { await run() } ?? nil)
                    }
                }
                var collected: [Int: ServerFacets] = [:]
                for await (index, answer) in group { if let answer { collected[index] = answer } }
                for (index, source) in sources.enumerated() {
                    if let answer = collected[index] { answers.append((source.serverID, answer)) }
                }
            }
            if !answers.isEmpty { facets = LibraryFacets.merge(answers) }
            return
        }
        guard let userID = sessionUserID,
              let answer = try? await session.backend.library.getFilterFacets(userID: userID, query: facetQuery)
        else { return }
        facets = LibraryFacets.merge([(serverKey, answer)])
    }

    /// Narrowing the server cannot express. On the sparse grid the same rule hides a slot instead
    /// (`SparseGridStore` keeps the server's count).
    private func isHiddenItem(_ item: MediaItem) -> Bool {
        Self.hides(item, audioPlaylists: hidesAudioPlaylists, virtualItems: hidesVirtualItems)
    }

    private static func hides(_ item: MediaItem, audioPlaylists: Bool, virtualItems: Bool) -> Bool {
        (audioPlaylists && item.isAudioPlaylist) || (virtualItems && item.isVirtual)
    }

    private func browsable(_ items: [MediaItem]) -> [MediaItem] {
        items.filter { !isHiddenItem($0) }
    }

    /// Whether a load can skip the 10 000-item scan and the Seerr watch-provider calls and reuse
    /// what the last full load resolved into `cachedPhase2Items` (Audit 2026-09-25 BROWSE-6): only
    /// for a smart-provider tile (the two-phase augment only exists there), and only when the cached
    /// resolve belongs to the SAME watch filter and filter menu, since both narrow both phases server-side.
    static func canReuseCachedPhase2(
        smartProviderID: Int?, cacheFilter: Phase2Filter?, currentFilter: Phase2Filter
    ) -> Bool {
        smartProviderID != nil && cacheFilter == currentFilter
    }

    /// `refillsPages` reads a combined grid someone scrolled again too, as far as it had got; a mere
    /// reappear keeps those pages.
    /// `readsAllAgain` is the viewer asking: a provider tile then reads its library and Seerr lists too.
    private func loadItems(refillsPages: Bool = false, readsAllAgain: Bool = false) async {
        guard let userID = sessionUserID else { return }
        loadGeneration += 1
        let generation = loadGeneration

        // Watch-status filter applies server-side to BOTH phases (phase 1 + the full-library map phase 2 resolves against), so phase 2 can't re-introduce filtered-out items.
        var effectiveQuery = sort.applied(to: query)
        if let filter = watchFilter.itemState {
            effectiveQuery.states = [filter]
        }
        // Not cached: the cache feeds the next first paint, which is always unfiltered.
        let isWatchFiltered = watchFilter != .all || !filterSelection.isEmpty
        let watchAndSortQuery = effectiveQuery

        // A reappear with an already-resolved augment for this filter: skip the scan below and the
        // Seerr calls behind refreshWatchProviderAugment entirely (BROWSE-6).
        let reusePhase2 = !readsAllAgain && Self.canReuseCachedPhase2(
            smartProviderID: smartProviderID, cacheFilter: phase2CacheFilter, currentFilter: phase2Filter
        )

        if paging == .cursor {
            // Same key: a reload in place (a favorite changed, the page came back). A cursor cannot
            // start mid-list, so it reads as many items again as the grid held, or an unfavorite in
            // the Favorites tab threw a grid scrolled five pages deep back to its first page.
            let refill = cursorPagerKey == reloadKey ? items.count : 0
            cursorPagerKey = reloadKey
            await loadFirstCursorPage(query: watchAndSortQuery, userID: userID, generation: generation, refill: refill)
            return
        }

        if usesSparseGrid {
            // Same key: a reappear or a retry. Revalidate in place, even after a failure, so the grid
            // and its focus stay; counts may have moved (a title just watched under Unwatched).
            if storeKey == reloadKey {
                store.revalidate()
                resolver?.reset()
                // The pull's spinner stays until the pages are in.
                if refillsPages { await store.waitForIdle() }
                return
            }
            let service = session.backend.library
            let seed = storeKey == nil ? store.loadedItems : []
            storeKey = reloadKey
            guard let effectiveQuery = menuNarrowed(watchAndSortQuery, serverID: serverKey) else {
                // Nothing in this library can match (a picked genre it does not have).
                store.start(fetch: { _, _ in Page(items: [], total: 0) }, isHidden: { _ in false }, seed: [])
                railBaseQuery = nil
                return
            }
            railBaseQuery = effectiveQuery
            resolver = AlphabetJumpResolver(count: { query in
                let page = try await service.getItems(userID: userID, query: query)
                return page.total ?? page.items.count
            })
            store.start(
                fetch: { [effectiveQuery] start, limit in
                    var request = effectiveQuery
                    request.page = .offset(start: start, limit: limit)
                    return try await service.getItems(userID: userID, query: request)
                },
                isHidden: { [hidesAudioPlaylists, hidesVirtualItems] in
                    Self.hides($0, audioPlaylists: hidesAudioPlaylists, virtualItems: hidesVirtualItems)
                },
                seed: seed
            )
            return
        }

        // A combined Home's genre or studio grid: every server, one sort order (Sodalite#85).
        if isMerged, smartProviderID == nil, let sources {
            let outcome = await mergedGrid.load(
                sources: MergedPager.sources(from: sources) { menuNarrowed(watchAndSortQuery, serverID: $0.serverID) },
                sort: sort, pageSize: query.page.limit ?? 50,
                refill: refillsPages ? items.count : 0, filter: browsable)
            guard !Task.isCancelled, generation == loadGeneration else { return }
            switch outcome {
            case .kept:
                break
            case .failed:
                loadFailed = items.isEmpty
            case .replaced(let cacheable):
                loadFailed = false
                if items != mergedGrid.items { items = mergedGrid.items }
                if cacheable, let scope = cacheScope, !isWatchFiltered, sort == defaultSort {
                    FilterCache.shared.setHomeFilterItems(mergedGrid.items, filterKey: scope.key, identity: scope.identity)
                }
            }
            isLoading = false
            return
        }

        let phase1Response: Page<MediaItem>?
        var phase1Cancelled = false
        let allItems: [MediaItem]?
        var combinedTmdbMap: [String: MediaItem]?
        if isMerged, let sources, smartProviderID != nil {
            // A combined Home's provider tile: both phases from every server (Sodalite#85).
            let libraryQuery = ProviderMatchMerging.libraryScanQuery(watchFilter: watchFilter.itemState)
            let combined = await CombinedProviderMatch.fetch(
                sources: sources,
                studioQuery: { menuNarrowed(watchAndSortQuery, serverID: $0.serverID) },
                libraryQuery: reusePhase2 ? nil : { menuNarrowed(libraryQuery, serverID: $0.serverID) },
                studioDeadline: .seconds(4), scanDeadline: .seconds(20))
            phase1Response = combined.phase1
            allItems = combined.allItems
            combinedTmdbMap = combined.tmdbMap
            combinedIncomplete = !combined.complete
        } else {
            // nil = fetch failed/cancelled, distinct from "server empty": a failure must never replace the grid or persist into FilterCache as a valid empty (that poisoned the cache and killed instant-paint until the next pre-warm).
            let narrowedQuery = menuNarrowed(watchAndSortQuery, serverID: serverKey)
            let narrowedScan = menuNarrowed(
                ProviderMatchMerging.libraryScanQuery(watchFilter: watchFilter.itemState), serverID: serverKey
            )
            // A menu this library cannot match is an empty answer, not a failure.
            let noMatch = Page<MediaItem>(items: [], total: 0)
            let library = session.backend.library
            async let studioMatchTask: Result<Page<MediaItem>, any Error> = { [narrowedQuery, noMatch] in
                guard let narrowedQuery else { return .success(noMatch) }
                do {
                    return .success(try await library.getItems(userID: userID, query: narrowedQuery))
                } catch {
                    return .failure(error)
                }
            }()

            async let allLibraryTask: [MediaItem]? = { [narrowedScan] in
                guard smartProviderID != nil, !reusePhase2 else { return [] }
                guard let narrowedScan else { return [] }
                // Fetch the whole library in one shot, not per-id AnyProviderIdEquals lookups: robust against Jellyfin version quirks and amortised across every TMDB id.
                return try? await library.getItems(
                    userID: userID, query: narrowedScan
                ).items
            }()
            let studioMatch = await studioMatchTask
            phase1Response = try? studioMatch.get()
            if case .failure(let error) = studioMatch { phase1Cancelled = ErrorText.isCancellation(error) }
            allItems = await allLibraryTask
        }

        // Backed out (Menu/detail tap) or superseded: leave all state alone.
        guard !Task.isCancelled, generation == loadGeneration else { return }

        guard let phase1Response else {
            // Real failure: keep the cache-hydrated grid, surface error only when there's nothing to show.
            // A cancelled request is no failure and shows none.
            if !phase1Cancelled { loadFailed = items.isEmpty }
            isLoading = false
            return
        }
        loadFailed = false
        let phase1 = browsable(phase1Response.items)
        studioItems = phase1

        var tmdbMap: [String: MediaItem] = combinedTmdbMap ?? [:]
        if combinedTmdbMap == nil {
            tmdbMap = ProviderMatchMerging.tmdbMap(allItems ?? [])
        }

        // No cache yet: surface the studio match while the watch-provider phase runs.
        if items.isEmpty {
            items = phase1
            isLoading = false
        }

        // Always refresh (stale-while-revalidate): the fresh list replaces the cache so titles rotated off the service drop out. Except on a reappear (BROWSE-6): the studio query above still ran fresh (a watched toggle under Unwatched, say), but the augment reuses what the last full load resolved.
        if let providerID = smartProviderID, let region = smartProviderRegion {
            if reusePhase2 {
                let merged = isMerged
                    ? CombinedProviderMatch.mergePhases(phase1: phase1, phase2: cachedPhase2Items)
                    : ProviderMatchMerging.merge(phase1: phase1, phase2: cachedPhase2Items)
                if items != merged { items = merged }
                isLoading = false
                return
            }
            // tmdbMap's 10k scan failed: the augment would resolve against an empty map and shrink to studio-only. Skip the refresh.
            guard allItems != nil else {
                isLoading = false
                return
            }
            await refreshWatchProviderAugment(
                providerID: providerID,
                region: region,
                tmdbMap: tmdbMap,
                generation: generation,
                isWatchFiltered: isWatchFiltered
            )
        } else {
            // No smart filter (broadcast nets, genre/studio tiles): phase 1 is final. Skip the assignment on an unchanged list (a wholesale replace re-diffs every cell, a reload flash). Whole items, not ids: a title renamed or re-postered elsewhere keeps its id and must still reach the grid, and keep appended pages when the user paginated (didPaginate; the old prefix heuristic broke on a page-1 server reorder).
            let pagedPastPhase1 = didPaginate && !items.isEmpty
            if !pagedPastPhase1, items != phase1 {
                items = phase1
            }
            isLoading = false
            // Cache only the unfiltered default order: it feeds init hydration (always .all, always
            // the default sort) + empty-tile-hide counts, both needing the full library in the shipped order.
            if let scope = cacheScope, !isWatchFiltered, sort == defaultSort {
                FilterCache.shared.setHomeFilterItems(
                    phase1, filterKey: scope.key, identity: scope.identity
                )
            }
        }
    }

    // MARK: - Pagination

    /// More pages exist server-side. Only the merged grid and a cursor grid paginate here: smart-provider grids are complete by construction, single-server grids fill slots.
    private var canLoadMore: Bool {
        if paging == .cursor { return cursorPager?.hasMore == true }
        return isMerged && smartProviderID == nil && mergedGrid.hasMore
    }

    private func loadMoreIfNeeded(after item: MediaItem) {
        guard canLoadMore, !isLoadingMore, !isLoading else { return }
        // Trigger within the last two rows so the next page lands before focus reaches the edge.
        guard let index = items.firstIndex(where: { $0.originKey == item.originKey }),
              index >= items.count - 12 else { return }
        isLoadingMore = true
        Task { await loadMore() }
    }

    /// Only the merged grid and a cursor grid page here; the single-server grid fills slots (Sodalite#86).
    private func loadMore() async {
        defer { isLoadingMore = false }
        if paging == .cursor {
            await loadNextCursorPage()
            return
        }
        guard isMerged, smartProviderID == nil else { return }
        let generation = loadGeneration
        guard await mergedGrid.loadMore(filter: browsable),
              !Task.isCancelled, generation == loadGeneration else { return }
        items = mergedGrid.items
        didPaginate = true
    }

    /// A server without offsets: the first page now, the rest as the grid scrolls. Nothing is
    /// cached, and a reappear reads the list again from its start.
    private func loadFirstCursorPage(query: MediaQuery, userID: String, generation: Int, refill: Int = 0) async {
        // The seed init put into the store paints until the first page lands.
        if items.isEmpty, !store.loadedItems.isEmpty { items = store.loadedItems }
        guard let narrowed = menuNarrowed(query, serverID: serverKey) else {
            cursorPager = nil
            items = []
            isLoading = false
            return
        }
        let pager = CursorGridPager(library: session.backend.library, userID: userID, query: narrowed)
        // Published only once the refill is through. A load-more fired from the last rows meanwhile
        // (where focus sits after a detail closes) would otherwise read the same cursor as the refill
        // loop and skip or double a page; on the old pager it is simply replaced by `loaded`.
        if refill == 0 { cursorPager = pager }
        do {
            let first = try await pager.nextVisiblePage(filter: browsable)
            var loaded = first
            while loaded.count < refill, pager.hasMore, !Task.isCancelled {
                loaded += try await pager.nextVisiblePage(filter: browsable)
            }
            guard !Task.isCancelled, generation == loadGeneration else { return }
            loadFailed = false
            didPaginate = loaded.count > first.count
            cursorPager = pager
            items = loaded
        } catch {
            guard !Task.isCancelled, generation == loadGeneration else { return }
            if !ErrorText.isCancellation(error) { loadFailed = items.isEmpty }
        }
        isLoading = false
    }

    private func loadNextCursorPage() async {
        guard let pager = cursorPager else { return }
        let generation = loadGeneration
        guard let next = try? await pager.nextVisiblePage(filter: browsable),
              !Task.isCancelled, generation == loadGeneration, pager === cursorPager else { return }
        items += next
        didPaginate = true
    }

    /// Refresh the TMDB watch-provider id list, re-resolve against the local map, cache the fresh ids. Stale entries drop out because the merged grid is rebuilt from scratch.
    private func refreshWatchProviderAugment(
        providerID: Int,
        region: String,
        tmdbMap: [String: MediaItem],
        generation: Int,
        isWatchFiltered: Bool
    ) async {
        let providerTmdbIDs = await dependencies.seerrDiscoverService
            .collectWatchProviderTmdbIDs(providerID: providerID, region: region)

        guard !Task.isCancelled, generation == loadGeneration else { return }

        // collectWatchProviderTmdbIDs swallows failures into an empty set, ambiguous with "service streams nothing". A real service never has zero, so treat empty as a failed round: keep the grid + cache, surface phase 1 only if nothing's showing.
        guard !providerTmdbIDs.isEmpty else {
            if items.isEmpty {
                items = studioItems
            }
            isLoading = false
            return
        }

        let phase2Items = providerTmdbIDs.compactMap { tmdbMap[$0] }
        cachedPhase2Items = phase2Items
        phase2CacheFilter = phase2Filter
        let merged = isMerged
            ? CombinedProviderMatch.mergePhases(phase1: studioItems, phase2: phase2Items)
            : ProviderMatchMerging.merge(phase1: studioItems, phase2: phase2Items)
        // A secondary dropped out this round: what the precompute cached from all servers stays.
        if combinedIncomplete, !items.isEmpty {
            isLoading = false
            return
        }
        if items != merged {
            items = merged
        }
        isLoading = false

        // Persist the resolved list so the next visit hydrates synchronously, no library fetch or watch-provider roundtrip. Unfiltered default only (phase-1 rationale).
        if let scope = cacheScope, !isWatchFiltered, sort == defaultSort {
            FilterCache.shared.setHomeFilterItems(
                merged, filterKey: scope.key, identity: scope.identity
            )
        }
    }
}

struct GridCardButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        // Stroke drawn inside MediaCard (poster only), keeping the title below outside the outline.
        configuration.label
            .focusResponse(.card, isFocused: isFocused)
    }
}

/// Picks the badge-enrichment form: a sparse grid keys on the store's revision and copies its items
/// only when the task runs, a plain grid keeps the item ids (BRW-209).
private struct GridBadgeEnrichment: ViewModifier {
    let sparse: Bool
    let revision: Int
    let sparseItems: () -> [MediaItem]
    let items: [MediaItem]

    func body(content: Content) -> some View {
        if sparse {
            content.enrichesPosterBadges(revision: revision, items: sparseItems)
        } else {
            content.enrichesPosterBadges(items)
        }
    }
}

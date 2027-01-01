import SwiftUI

struct PlaylistDetailView: View {
    @Environment(\.appState) private var appState
    @Environment(\.dependencies) private var dependencies
    @Environment(\.serverSession) private var serverSessionOverride
    /// The item's own server in a combined Home, the active one otherwise (Sodalite#85).
    private var session: ServerSession { .forDetail(serverSessionOverride, dependencies) }
    private var sessionUserID: String? { session.detailUserID(appState: appState) }
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @Environment(\.verticalSizeClass) private var vSizeClass
    @State private var viewModel: DetailViewModel?
    @State private var selectedItem: MediaItem?
    @State private var showPlayer = false
    @State private var playItem: MediaItem?
    @State private var playQueue: [MediaItem] = []
    /// Play and Shuffle start every entry from the top; a picked row resumes it (Sodalite#213).
    @State private var playFromBeginning = true
    /// Value-based focus, keyed by item id, same shape as CollectionDetailView.
    @FocusState private var focusedItemID: String?
    /// Target for the up-move correction below the fold (Sodalite#53 follow-up).
    @FocusState private var playButtonFocused: Bool
    /// Overview box holds focus. The list needs no equivalent flag, focusedItemID already says it.
    @State private var overviewHasFocus = false
    /// Anything below the fold has focus, so the secondary buttons leave the focus engine and an
    /// up-move has only Play left to land on.
    private var belowFoldHasFocus: Bool { overviewHasFocus || focusedItemID != nil }
    /// One shot: no yank back to row one on every return from a film.
    @State private var didFocusFirstRow = false

    let item: MediaItem

    private var metrics: LayoutMetrics { LayoutMetrics.current(hSizeClass) }
    private var isPhonePortrait: Bool {
        #if os(iOS)
        hSizeClass == .compact && vSizeClass != .compact
        #else
        false
        #endif
    }

    var body: some View {
        Group {
            if let vm = viewModel {
                contentView(vm: vm)
                    .refreshesPage("playlist", isUncovered: !showPlayer) { _ in
                        await vm.refreshInPlace()
                    }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .ignoresSafeArea(when: !isPhonePortrait)
        .hidesToolbarBackground()
        .overlay {
            if let userID = sessionUserID {
                PlayerLauncher(
                    isPresented: $showPlayer,
                    item: showPlayer ? playItem : nil,
                    startFromBeginning: playFromBeginning,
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
        // The rows' menu marks watched in place; their checkmarks come from this list.
        .onReceive(NotificationCenter.default.publisher(for: .homePlayedDidChange)) { _ in
            guard let vm = viewModel else { return }
            Task { await vm.loadPlaylistItems() }
        }
        .navigationDestination(item: $selectedItem) { item in
            DetailRouterView(item: item)
                .detailCoverPush()
        }
        // task(id:), not onChange: the list can already be populated at first render. Same reasoning
        // as CollectionDetailView, no spinner gate.
        .task(id: viewModel?.collectionItems.count) {
            #if os(tvOS)
            guard !didFocusFirstRow, let vm = viewModel,
                  let first = videoItems(vm).first else { return }
            didFocusFirstRow = true
            deferOnMain(by: 0.1) { focusedItemID = first.id }
            #endif
        }
        .onAppear {
            if viewModel == nil, let userID = sessionUserID {
                viewModel = DetailViewModel(
                    item: item,
                    itemService: session.backend.items,
                    imageService: dependencies.artworkService,
                    userID: userID,
                    playbackService: session.backend.playback
                )
                Task {
                    await viewModel?.loadFullDetail()
                }
            }
        }
    }

    /// Playlist members restricted to playable video leaves; the list, count, and both play queues all read this so what's shown is exactly what Play/Shuffle enqueues.
    private func videoItems(_ vm: DetailViewModel) -> [MediaItem] {
        CollectionPlaybackQueue.playable(vm.collectionItems)
    }

    /// A playlist can hold the same item twice (an imported .m3u, or one built before the server's
    /// own add-dedupe), so ForEach's id can't be the bare item id (entries differ only by
    /// `PlaylistItemId`, which the model doesn't carry). Disambiguates only a REPEATED id, by the
    /// order it appears, so the common case (no duplicates) keeps pure content identity: an edit
    /// elsewhere in the list doesn't reflow every row the way a position-qualified id would (Audit
    /// 2026-09-25 BROWSE-8).
    static func uniqueRowIDs(for items: [MediaItem]) -> [String] {
        var seen: [String: Int] = [:]
        return items.map { item in
            let occurrence = seen[item.id, default: 0]
            seen[item.id] = occurrence + 1
            return occurrence == 0 ? item.id : "\(item.id)#\(occurrence)"
        }
    }

    private func contentView(vm: DetailViewModel) -> some View {
        ZStack {
            DetailBackdrop(
                imageURL: vm.backdropURL(for: vm.item),
                posterFallbackURL: vm.heroPosterURL(for: vm.item)
            )
            .ignoresSafeArea()

            DetailContentOverlay(
                heroImageURL: vm.backdropURL(for: vm.item),
                heroPosterURL: vm.heroPosterURL(for: vm.item),
                primary: {
                VStack(alignment: .leading, spacing: 24) {
                    glassPanel(vm: vm)
                    actionButtonRow(vm: vm)
                }
                .padding(.horizontal, metrics.rowInset)
            }) {
                let hasOverview = !(vm.item.overview?.isEmpty ?? true)
                if let overview = vm.item.overview, !overview.isEmpty {
                    // Up out of the box lands on the row's last button unless corrected (Sodalite#53).
                    ExpandableTextBox(
                        text: overview,
                        onFocusMovedUp: { playButtonFocused = true },
                        onFocusChanged: { overviewHasFocus = $0 }
                    )
                    .padding(.horizontal, metrics.rowInset)
                }

                if !videoItems(vm).isEmpty {
                    // No overview above it: the first row is what sits under the fold, and the page
                    // opens focused on it, so it carries the correction instead.
                    playlistList(vm: vm, correctsUpMove: !hasOverview)
                }
            }
        }
    }

    // MARK: - Glass Panel

    private func glassPanel(vm: DetailViewModel) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(vm.item.name)
                .font(.largeTitle)
                .fontWeight(.bold)

            let count = videoItems(vm).count
            if count > 0 {
                Text("detail.collection.itemCount \(count)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(isPhonePortrait ? 16 : 30)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(.ultraThinMaterial)
        )
    }

    /// Play starts direct sequential playback of the ordered queue, unlike
    /// CollectionDetailView whose Play navigates to the first item's detail.
    private func actionButtonRow(vm: DetailViewModel) -> some View {
        Group {
            if isPhonePortrait {
                VStack(spacing: 12) {
                    primaryActionButton(vm: vm)
                        .frame(maxWidth: .infinity)
                    DetailActionRow(alignment: .center, balanced: true) {
                        secondaryActionButtons(vm: vm)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                DetailActionRow {
                    primaryActionButton(vm: vm)
                    secondaryActionButtons(vm: vm)
                        .focusSuppressed(belowFoldHasFocus)
                }
            }
        }
    }

    private func primaryActionButton(vm: DetailViewModel) -> some View {
        GlassActionButton(
            title: "detail.play",
            systemImage: "play.fill",
            isProminent: true,
            action: {
                let queue = videoItems(vm)
                guard let first = queue.first else { return }
                playItem = first
                playQueue = queue
                playFromBeginning = true
                showPlayer = true
            }
        )
        .focused($playButtonFocused)
    }

    @ViewBuilder
    private func secondaryActionButtons(vm: DetailViewModel) -> some View {
        GlassActionButton(
            title: "action.shuffle",
            systemImage: "shuffle",
            action: {
                let queue = videoItems(vm).shuffled()
                guard let first = queue.first else { return }
                playItem = first
                playQueue = queue
                playFromBeginning = true
                showPlayer = true
            }
        )

        if FavoritesAvailability.offersAction(dependencies.capabilities(for: vm.item)) {
            GlassActionButton(
                title: vm.isFavorite ? "detail.unfavorite" : "detail.favorite",
                systemImage: vm.isFavorite ? "heart.fill" : "heart",
                action: { Task { await vm.toggleFavorite() } }
            )
        }
    }

    /// A picked row plays and the playlist carries on behind it (Sodalite#213), the way Jellyfin's
    /// web client answers it; the detail page moved into the row's menu. Resolved by row id at call
    /// time: `PlayMediaItemAction` compares equal, so a captured index would outlive a reorder.
    private func play(fromRow rowID: String, vm: DetailViewModel, fromBeginning: Bool) {
        let items = videoItems(vm)
        guard let start = Self.uniqueRowIDs(for: items).firstIndex(of: rowID) else { return }
        playItem = items[start]
        playQueue = Array(items[start...])
        playFromBeginning = fromBeginning
        showPlayer = true
    }

    // MARK: - Playlist Items (vertical list)

    /// `correctsUpMove`: see CollectionDetailView, same rule.
    private func playlistList(vm: DetailViewModel, correctsUpMove: Bool) -> some View {
        let items = videoItems(vm)
        let rowIDs = Self.uniqueRowIDs(for: items)
        return VStack(alignment: .leading, spacing: 16) {
            Text("detail.collection.items")
                .font(.title3)
                .fontWeight(.semibold)
                .padding(.horizontal, metrics.rowInset)

            VStack(spacing: 12) {
                ForEach(Array(zip(rowIDs, items.enumerated())), id: \.0) { rowID, indexed in
                    let (index, media) = indexed
                    CollectionItemRow(
                        item: media,
                        imageURL: dependencies.artworkService.posterURL(for: media, maxWidth: ImageWidth.thumbnail),
                        onSelect: { play(fromRow: rowID, vm: vm, fromBeginning: false) }
                    )
                    .mediaContextMenu(for: media, open: { selectedItem = $0 })
                    .environment(\.playMediaItem, PlayMediaItemAction { _, fromBeginning in
                        play(fromRow: rowID, vm: vm, fromBeginning: fromBeginning)
                    })
                    .focused($focusedItemID, equals: rowID)
                    .onFocusMoveUp(active: correctsUpMove && index == 0) {
                        playButtonFocused = true
                    }
                }
            }
            .padding(.horizontal, metrics.rowInset)
        }
    }
}

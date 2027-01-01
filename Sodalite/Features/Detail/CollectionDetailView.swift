import SwiftUI

struct CollectionDetailView: View {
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
    /// Play resumes a partially watched film; Shuffle always starts its pick from the top.
    @State private var playFromBeginning = true
    /// Value-based focus, keyed by item id: binding a per-row Bool would need a branch inside the
    /// ForEach and hand the focus engine two different view shapes for row one.
    @FocusState private var focusedItemID: String?
    /// Target for the up-move correction below the fold (Sodalite#53 follow-up).
    @FocusState private var playButtonFocused: Bool
    /// Overview box holds focus. The list needs no equivalent flag, focusedItemID already says it.
    @State private var overviewHasFocus = false
    /// Anything below the fold has focus, so the secondary buttons leave the focus engine and an
    /// up-move has only Play left to land on.
    private var belowFoldHasFocus: Bool { overviewHasFocus || focusedItemID != nil }
    /// One shot: re-pushing focus on every appear would yank the viewer back to row one after
    /// every return from a film or a pushed detail page.
    @State private var didFocusFirstRow = false
    @State private var memberFilter: CollectionMembers.Filter = .all
    /// Width the member grid lays out in, for its column count.
    @State private var gridWidth: CGFloat = 0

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
                    .refreshesPage("collection", isUncovered: !showPlayer) { _ in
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
        // A film watched from here (or a Radarr upgrade) changes the members; without these the
        // checkmarks and Play's start index kept the state the page opened with (audit DET-202).
        .onReceive(NotificationCenter.default.publisher(for: .playbackProgressDidChange)) { note in
            let itemID = note.userInfo?[PlaybackProgressKey.itemID] as? String
            let position = note.userInfo?[PlaybackProgressKey.position] as? Duration
            Task { @MainActor in
                await viewModel?.handlePlaybackStop(itemID: itemID, position: position)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryItemDidReplace)) { note in
            guard let staleID = note.userInfo?[LibraryItemReplacementKey.staleID] as? String,
                  let replacement = note.userInfo?[LibraryItemReplacementKey.item] as? MediaItem else { return }
            viewModel?.applyItemReplacement(staleID: staleID, newItem: replacement)
        }
        .navigationDestination(item: $selectedItem) { item in
            DetailRouterView(item: item)
                .detailCoverPush()
        }
        // task(id:), not onChange: the list can already be populated when this view first renders
        // (warm cache), and onChange only sees transitions. No spinner gate here on purpose: isLoading
        // flips at a 500ms snapshot deadline and hasFullDetail can take 10s+ on a slow library, so
        // gating the view on either would reinstate the wait Sodalite#15 removed.
        //
        // The list shows every member while Play has its own queue (films, and each show as its
        // episodes), so focus follows the list's first row, not the queue's.
        .task(id: viewModel?.collectionItems.count) {
            #if os(tvOS)
            guard !didFocusFirstRow, let first = viewModel?.collectionItems.first else { return }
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
                    playbackService: session.backend.playback,
                    streamingQuality: { [dependencies] in dependencies.playbackPreferences.defaultStreamingQuality() },
                    preloadsStreams: { [dependencies, serverID = session.server?.id] in
                        dependencies.streamPreload.preloads(serverID: serverID)
                    },
                    vodSegmentDuration: { [dependencies] in
                        dependencies.playbackPreferences.networkBufferDepth.vodSegmentDuration
                    }
                )
                Task {
                    // loadFullDetail loads collection items internally for .boxSet; a separate loadCollectionItems would be a redundant round trip.
                    await viewModel?.loadFullDetail()
                }
            }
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
                heroTallImageURL: vm.backdropURL(for: vm.item, maxWidth: ImageWidth.tallHero),
                portraitHero: true,
                primary: {
                // Glass panel + action buttons as the bottom-aligned first-page block, matching movie/series detail (Sodalite#15 round 6).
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

                if !vm.collectionItems.isEmpty {
                    // With no overview above it the first row is what sits under the fold, and the
                    // page opens focused on it, so it carries the correction instead.
                    collectionMembers(vm: vm, correctsUpMove: !hasOverview)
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

            if !vm.collectionItems.isEmpty {
                Text("detail.collection.itemCount \(vm.collectionItems.count)")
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

    /// Button row directly below the glass panel, outside the plate,
    /// matching the movie and series detail views.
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

    /// Plays the first unfinished entry and queues the rest behind it. Until Sodalite#53 this
    /// navigated to the first item's detail page, duplicating its own first list row.
    private func primaryActionButton(vm: DetailViewModel) -> some View {
        let queue = vm.collectionPlayQueue
        let start = CollectionPlaybackQueue.startIndex(
            playedFlags: queue.map { vm.isPlayed($0) }
        )
        return GlassActionButton(
            title: "detail.play",
            systemImage: "play.fill",
            isProminent: true,
            subtitle: queue.indices.contains(start)
                ? dependencies.spoilerPolicy(userID: appState.activeUser?.id).displayName(of: queue[start])
                : nil,
            action: {
                guard queue.indices.contains(start) else { return }
                playItem = queue[start]
                playQueue = Array(queue[start...])
                playFromBeginning = false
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
                let queue = vm.collectionPlayQueue.shuffled()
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

    // MARK: - Collection Items

    /// Heading, the Movies / Shows filter where the collection mixes both, then the members as a
    /// list or a grid (`CollectionMembers.usesGrid`).
    private func collectionMembers(vm: DetailViewModel, correctsUpMove: Bool) -> some View {
        let all = vm.collectionItems
        let members = CollectionMembers.visible(all, filter: memberFilter)
        let offersFilter = CollectionMembers.offersFilter(all)
        return VStack(alignment: .leading, spacing: 16) {
            Text("detail.collection.items")
                .font(.title3)
                .fontWeight(.semibold)
                .padding(.horizontal, metrics.rowInset)

            if offersFilter {
                HStack(spacing: 12) {
                    ForEach(CollectionMembers.Filter.allCases) { filter in
                        FilterChip(
                            title: filter.title,
                            count: CollectionMembers.visible(all, filter: filter).count,
                            isSelected: memberFilter == filter
                        ) { memberFilter = filter }
                    }
                }
                .padding(.horizontal, metrics.rowInset)
            }

            if CollectionMembers.usesGrid(all) {
                collectionGrid(CollectionMembers.gridSections(all, filter: memberFilter),
                               correctsUpMove: correctsUpMove && !offersFilter)
            } else {
                collectionList(members, correctsUpMove: correctsUpMove && !offersFilter)
            }
        }
    }

    /// Each section's first row is built eagerly, the rest stays lazy (Sodalite#269). The grid starts
    /// at the fold, so a lazy grid there had not built a single card when the page opened, and the
    /// focus engine found nothing below the buttons: Down did nothing and the opening focus push fell
    /// back to Play. The real row gives it a target; the lazy rest keeps a 600-member list from
    /// loading every poster at once.
    private func collectionGrid(_ sections: [CollectionMembers.GridSection], correctsUpMove: Bool) -> some View {
        let scale = dependencies.appearancePreferences.cardScale
        let spacing = metrics.gridSpacing
        return VStack(alignment: .leading, spacing: 32) {
            ForEach(Array(sections.enumerated()), id: \.element.id) { sectionIndex, section in
                let columnCount = CollectionMembers.columnCount(
                    width: gridWidth,
                    minimum: metrics.gridColumnMinimum(for: section.style, cardScale: scale),
                    spacing: spacing
                )
                let fitWidth = CollectionMembers.columnWidth(width: gridWidth, columns: columnCount, spacing: spacing)
                let split = CollectionMembers.firstRowSplit(section.items, columns: columnCount)
                VStack(alignment: .leading, spacing: 16) {
                    if let title = section.title {
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                    VStack(spacing: spacing) {
                        HStack(alignment: .top, spacing: spacing) {
                            ForEach(Array(split.head.enumerated()), id: \.element.id) { index, member in
                                gridCard(member, style: section.style, fitWidth: fitWidth,
                                         correctsUpMove: correctsUpMove && sectionIndex == 0 && index == 0)
                                    .frame(maxWidth: .infinity)
                            }
                            // Empty slots keep a short first row on the lazy rows' column widths.
                            ForEach(split.head.count..<columnCount, id: \.self) { _ in
                                Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                            }
                        }
                        if !split.tail.isEmpty {
                            LazyVGrid(
                                columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: columnCount),
                                spacing: spacing
                            ) {
                                ForEach(split.tail) { member in
                                    gridCard(member, style: section.style, fitWidth: fitWidth, correctsUpMove: false)
                                }
                            }
                        }
                    }
                }
            }
        }
        // Takes the width it is offered, whatever the cards measure. Without it a phone turned
        // upright would read back the width of the cards it had laid out sideways, and keep it.
        .frame(minWidth: 0, maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            gridWidth = width
        }
        .padding(.horizontal, metrics.rowInset)
    }

    private func gridCard(
        _ member: MediaItem, style: MediaCardStyle, fitWidth: CGFloat?, correctsUpMove: Bool
    ) -> some View {
        Button { selectedItem = member } label: {
            MediaCard(
                item: member,
                imageURL: dependencies.artworkService.posterURL(
                    for: member, maxWidth: ArtworkShape.imageWidth(for: style)),
                style: style,
                isFocused: focusedItemID == member.id,
                fitWidth: fitWidth
            )
        }
        .buttonStyle(GridCardButtonStyle())
        .focused($focusedItemID, equals: member.id)
        .onFocusMoveUp(active: correctsUpMove) {
            playButtonFocused = true
        }
    }

    /// `correctsUpMove` sends the first row's up-move back to Play; only set when no overview box
    /// sits between the row and the button row, which would otherwise become unreachable.
    private func collectionList(_ members: [MediaItem], correctsUpMove: Bool) -> some View {
        Group {
            VStack(spacing: 12) {
                ForEach(Array(members.enumerated()), id: \.element.id) { index, movie in
                    CollectionItemRow(
                        item: movie,
                        imageURL: dependencies.artworkService.posterURL(for: movie, maxWidth: ImageWidth.thumbnail),
                        onSelect: { selectedItem = movie }
                    )
                    .focused($focusedItemID, equals: movie.id)
                    .onFocusMoveUp(active: correctsUpMove && index == 0) {
                        playButtonFocused = true
                    }
                }
            }
            .padding(.horizontal, metrics.rowInset)
        }
    }
}

// MARK: - Collection Item Row

struct CollectionItemRow: View {
    @Environment(\.dependencies) private var dependencies
    @Environment(\.appState) private var appState
    @Environment(\.horizontalSizeClass) private var hSizeClass

    let item: MediaItem
    let imageURL: URL?
    let onSelect: () -> Void

    private var metrics: LayoutMetrics { LayoutMetrics.current(hSizeClass) }

    private var overview: String? {
        guard let overview = item.overview, !overview.isEmpty else { return nil }
        return overview
    }

    private var seriesLine: String? { Self.seriesLine(for: item) }

    /// Three overview lines fill the poster height, so the text block tops out next to it.
    /// Without an overview the block is too short for that and stays centered.
    static func verticalAlignment(hasOverview: Bool) -> VerticalAlignment {
        hasOverview ? .top : .center
    }

    /// `Friends · S3, E15` above an episode's title: a playlist mixes shows, and the episode title
    /// alone does not say which one it belongs to. Nil for everything that is not an episode.
    static func seriesLine(for item: MediaItem) -> String? {
        guard item.kind == .episode, let series = item.seriesName, !series.isEmpty else { return nil }
        return EpisodeMetadataFormatter.label(seriesName: series,
                                              season: item.parentIndexNumber,
                                              episode: item.indexNumber,
                                              title: nil)
    }

    /// The series line costs one overview line, so the text block still ends at the poster.
    static func overviewLineLimit(hasSeriesLine: Bool) -> Int {
        hasSeriesLine ? 2 : 3
    }

    var body: some View {
        Button { onSelect() } label: {
            HStack(alignment: Self.verticalAlignment(hasOverview: overview != nil), spacing: 20) {
                AsyncCachedImage(url: imageURL) { image in
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } placeholder: {
                    Rectangle()
                        .fill(Color.Theme.surface)
                }
                .frame(width: metrics.listPosterSize.width, height: metrics.listPosterSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 6) {
                    if let seriesLine {
                        Text(seriesLine)
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Text(dependencies.spoilerPolicy(userID: appState.activeUser?.id).displayName(of: item))
                        .font(metrics.listTitleFont)
                        .fontWeight(.medium)
                        .lineLimit(1)

                    // Values must stay atomic on the narrow phone row: the flow layout wraps whole
                    // chips to a second line instead of shrinking them past legibility or breaking
                    // mid-token ("7.0" -> "7."/"0", "74 %" -> "74"/"%").
                    FlowLayout(spacing: 10) {
                        if let year = item.productionYear {
                            Text(String(year))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if let runtime = item.runtime {
                            Text(runtime.durationDisplay)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if let score = item.communityRating,
                           dependencies.appearancePreferences.showCommunityRating {
                            HStack(spacing: 3) {
                                Image(systemName: "star.fill")
                                    .foregroundStyle(.yellow)
                                    .font(.caption2)
                                Text(String(format: "%.1f", score))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                        }
                        // RT critic score, fresh/rotten split at 60; only when the server delivers CriticRating.
                        if let critic = item.criticRating,
                           dependencies.appearancePreferences.showCriticRating {
                            HStack(spacing: 3) {
                                Image(critic >= 60 ? "RTFresh" : "RTRotten")
                                    .resizable()
                                    .renderingMode(.original)
                                    .aspectRatio(contentMode: .fit)
                                    .frame(height: 16)
                                Text(verbatim: "\(Int(critic)) %")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                        }
                    }

                    if let overview {
                        Text(overview)
                            .font(metrics.listOverviewFont)
                            .foregroundStyle(.tertiary)
                            .lineLimit(Self.overviewLineLimit(hasSeriesLine: seriesLine != nil))
                    }
                }

                Spacer()

                if item.userState?.played == true {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.Theme.success)
                } else if let pct = item.userState?.playedPercentage, pct > 0 {
                    Text("\(Int(pct))%")
                        .font(.caption)
                        .foregroundStyle(.tint)
                }
            }
            .padding(16)
        }
        .buttonStyle(CollectionRowButtonStyle())
    }
}

struct CollectionRowButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(rowBackground)
            .focusStroke(cornerRadius: 12, isFocused: isFocused)
            .focusResponse(.inline, isFocused: isFocused)
    }

    // Glass material resting background on both platforms so the row text stays readable over a
    // bright poster backdrop (matching the detail bubbles). tvOS layers the focus-driven white
    // brighten on top; on iOS there is no focus engine so the overlay stays invisible.
    private var rowBackground: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(.ultraThinMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .fill(isFocused ? Color.Theme.focusFill : .clear)
            )
    }
}

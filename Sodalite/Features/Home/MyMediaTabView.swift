import SwiftUI

/// Sodalite#270. Home's My Media row as a tab: the same tiles in the profile's order (Customize
/// Home's library list), laid out as a grid, each opening the grid the row's tile opens.
///
/// It asks the servers for their libraries when it is first shown, not at launch: the shells build a
/// tab page the first time it is selected.
struct MyMediaTabView: View {
    @Environment(\.dependencies) private var dependencies
    @Environment(\.appState) private var appState
    @Environment(\.horizontalSizeClass) private var hSizeClass

    /// The browsable libraries, hidden ones included (they decide the "All" tiles and how a
    /// collection library is scoped). nil until the first answer.
    @State private var libraries: [MediaLibrary]?
    @State private var loadFailed = false
    @State private var selectedFilter: FilterDestination?

    private var metrics: LayoutMetrics { LayoutMetrics.current(hSizeClass) }
    private var routes: LibraryGridRoutes { .active(dependencies: dependencies, appState: appState) }
    private var scope: String { appState.profileKey?.storageScope ?? "" }

    /// The tiles in the profile's order, hidden ones left out, the way Home's row draws them.
    private var tiles: [MediaLibrary] {
        guard let libraries else { return [] }
        return LibraryLayout.load(scope: scope)
            .visible(MyMediaLibraries.tiles(libraries), fallbackServerID: routes.sources.first?.serverID ?? "")
    }

    var body: some View {
        ThemeNavigationStack {
            content
                .reservesShellChrome()
                .detailCover(item: $selectedFilter) { filter in
                    FilteredGridView(
                        title: filter.title,
                        query: filter.query,
                        cacheScope: filter.cacheScope,
                        sortScope: filter.sortScope,
                        defaultSort: filter.defaultSort,
                        hidesAudioPlaylists: filter.hidesAudioPlaylists,
                        sources: filter.sources
                    )
                    // A tile of a combined secondary browses that server (Sodalite#85).
                    .environment(\.serverSession, filter.serverID.map { dependencies.sessionRegistry.session(forServerID: $0) })
                }
        }
        .task(id: appState.profileKey) { await load() }
    }

    /// The width comes from a GeometryReader around the scroll view, which takes the space it is
    /// offered and never grows with what it holds. Measured on the scroll view instead, a width
    /// caught mid-transition on tvOS (up to 1785pt for 1760) sized the tiles, the tiles widened the
    /// scroll view, and the page stayed 24pt too wide.
    private var content: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("home.myMedia")
                        .font(.title3)
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, metrics.gridInset)
                        .padding(.top, 20)
                        .padding(.bottom, 16)

                    if libraries == nil && !loadFailed {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 400)
                    } else if tiles.isEmpty {
                        emptyState
                    } else {
                        grid(width: geometry.size.width)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .hidesNavigationBarChrome()
    }

    /// As many columns of the row's tile size as fit, then widened to fill the line. A phone takes
    /// the tiles down to 70 % first, so it gets two columns rather than one.
    private func tileLayout(width pageWidth: CGFloat) -> (size: CGSize, columns: Int) {
        let row = metrics.tileSize(cardScale: dependencies.appearancePreferences.cardScale)
        let width = pageWidth - 2 * metrics.gridInset
        guard width > 0 else { return (row, 1) }
        let minimum = hSizeClass == .compact ? row.width * 0.7 : row.width
        let spacing = metrics.gridSpacing
        let columns = max(1, Int((width + spacing) / (minimum + spacing)))
        let tileWidth = ((width - CGFloat(columns - 1) * spacing) / CGFloat(columns)).rounded(.down)
        return (CGSize(width: tileWidth, height: (tileWidth * row.height / row.width).rounded()), columns)
    }

    private func grid(width: CGFloat) -> some View {
        let (size, columns) = tileLayout(width: width)
        let libraries = libraries ?? []
        return LazyVGrid(
            columns: Array(repeating: GridItem(.fixed(size.width), spacing: metrics.gridSpacing), count: columns),
            spacing: metrics.gridSpacing
        ) {
            ForEach(tiles, id: \.originKey) { library in
                LibraryTile(
                    library: library,
                    label: CustomizeLibraryList.serverLabel(for: library, in: libraries, sources: routes.sources),
                    fixedSize: size
                ) {
                    selectedFilter = routes.library(library, among: MyMediaLibraries.browsable(libraries))
                }
            }
        }
        .padding(.horizontal, metrics.gridInset)
        .padding(.bottom, 40)
        .focusSectionCompat()
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: AppTab.myMedia.systemImage)
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            if loadFailed {
                Text(String(
                    format: String(localized: "home.serverUnreachable.format", defaultValue: "%@ is not reachable right now"),
                    appState.activeServer?.name ?? ""
                ))
                .foregroundStyle(.secondary)
            } else {
                Text("library.empty.message")
                    .foregroundStyle(.secondary)
            }
            if loadFailed {
                Button {
                    Task { await load() }
                } label: {
                    Text("home.retry")
                        .font(.body)
                        .padding(.horizontal, 32)
                        .padding(.vertical, 12)
                }
                .buttonStyle(SettingsTileButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, minHeight: 400)
        .focusSectionCompat()
    }

    /// Home's last feed paints the tiles at once on a combined or single server alike; the fetch
    /// then brings the current list, with a secondary that does not answer in four seconds left out.
    private func load() async {
        let sources = routes.sources
        guard !sources.isEmpty else { return }
        if libraries == nil, let cached = FilterCache.shared.homeFeed(identity: routes.feedIdentity)?.libraries,
           !cached.isEmpty {
            libraries = cached
        }
        loadFailed = false
        guard let result = await CustomizeLibraryList.fetch(sources, secondaryDeadline: .seconds(4)) else {
            if !Task.isCancelled, libraries == nil { loadFailed = true }
            return
        }
        guard !Task.isCancelled else { return }
        libraries = MyMediaLibraries.browsable(result.libraries)
    }
}

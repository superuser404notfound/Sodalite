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

    /// The browsable libraries, hidden ones included (they decide the "All" tiles). nil until the
    /// first answer.
    @State private var libraries: [MediaLibrary]?
    @State private var loadFailed = false
    @State private var selectedFilter: FilterDestination?

    private var metrics: LayoutMetrics { LayoutMetrics.current(hSizeClass) }

    /// What one pass draws, built once per body: the routes walk the session registry and the layout
    /// decodes its stored JSON, and a focus move on tvOS redraws the page.
    private struct Snapshot {
        let routes: LibraryGridRoutes
        /// The tiles in the profile's order, hidden ones left out, the way Home's row draws them.
        let tiles: [MediaLibrary]
        /// The visible libraries, the list Home's tiles open against (`HomeViewModel.myMediaLibraries`),
        /// so a collection library is scoped the same way from either and they share a cache slot.
        let visible: [MediaLibrary]
    }

    private var snapshot: Snapshot {
        let routes = LibraryGridRoutes.active(dependencies: dependencies, appState: appState)
        guard let libraries else { return Snapshot(routes: routes, tiles: [], visible: []) }
        let layout = LibraryLayout.load(scope: appState.profileKey?.storageScope ?? "")
        let fallback = routes.sources.first?.serverID ?? ""
        return Snapshot(
            routes: routes,
            tiles: layout.visible(MyMediaLibraries.tiles(libraries), fallbackServerID: fallback),
            visible: layout.visible(libraries, fallbackServerID: fallback)
        )
    }

    /// The list is fetched again when the profile changes and when the combined servers change, the
    /// signals Home reloads on: a tile of a server that left Combine would open on the wrong session.
    private struct LoadKey: Equatable {
        let profile: ProfileKey?
        let participants: UInt64
    }

    var body: some View {
        ThemeNavigationStack {
            content
                .reservesShellChrome()
                .detailCover(item: $selectedFilter) { filter in
                    FilterDestinationGrid(destination: filter)
                }
        }
        .task(id: LoadKey(profile: appState.profileKey, participants: dependencies.sessionRegistry.participantsRevision)) {
            await load()
        }
    }

    /// The width comes from a GeometryReader around the scroll view, which takes the space it is
    /// offered and never grows with what it holds. Measured on the scroll view instead, a width
    /// caught mid-transition on tvOS (up to 1785pt for 1760) sized the tiles, the tiles widened the
    /// scroll view, and the page stayed 24pt too wide.
    private var content: some View {
        let snapshot = snapshot
        return GeometryReader { geometry in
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
                    } else if snapshot.tiles.isEmpty {
                        emptyState
                    } else {
                        grid(snapshot, width: geometry.size.width)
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

    private func grid(_ snapshot: Snapshot, width: CGFloat) -> some View {
        let (size, columns) = tileLayout(width: width)
        let libraries = libraries ?? []
        let routes = snapshot.routes
        return LazyVGrid(
            columns: Array(repeating: GridItem(.fixed(size.width), spacing: metrics.gridSpacing), count: columns),
            spacing: metrics.gridSpacing
        ) {
            ForEach(snapshot.tiles, id: \.originKey) { library in
                LibraryTile(
                    library: library,
                    label: CustomizeLibraryList.serverLabel(for: library, in: libraries, sources: routes.sources),
                    fixedSize: size
                ) {
                    selectedFilter = routes.library(library, among: snapshot.visible)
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
    /// That feed holds the visible libraries only, so until the fetch lands an "All" tile can be
    /// missing where hidden libraries count towards it, the same first paint Home's row has.
    private func load() async {
        let routes = LibraryGridRoutes.active(dependencies: dependencies, appState: appState)
        let sources = routes.sources
        guard !sources.isEmpty else {
            // No profile yet: the empty state, not a spinner that waits for nothing.
            libraries = libraries ?? []
            return
        }
        if libraries == nil, let identity = routes.feedIdentity,
           let cached = FilterCache.shared.homeFeed(identity: identity)?.libraries, !cached.isEmpty {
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

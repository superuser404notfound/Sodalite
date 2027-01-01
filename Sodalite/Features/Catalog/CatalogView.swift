import SwiftUI

struct CatalogView: View {
    @Environment(\.appState) private var appState
    @Environment(\.dependencies) private var dependencies
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @Environment(\.shellPaysLeadingInset) private var shellPaysLeading
    @Environment(\.shellPageIsShown) private var pageIsShown
    private var metrics: LayoutMetrics { LayoutMetrics.current(hSizeClass) }
    private var leadingInset: CGFloat { metrics.rowLeading(shellPaysLeading: shellPaysLeading) }
    @State private var viewModel: CatalogViewModel?
    @State private var selectedMedia: SeerrMedia?
    @State private var selectedFilter: CatalogFilter?
    @State private var selectedSection: Section = .discover

    private enum Section: Hashable {
        case discover, myRequests, allRequests
    }

    var body: some View {
        ThemeNavigationStack {
            Group {
                if !appState.isSeerrConnected, appState.seerrLink == .notConfigured {
                    notConnectedState
                } else if !appState.isSeerrConnected,
                          let state = appState.seerrLink.blockingState(jellyfin: appState.serverReachability) {
                    ServerUnreachableView(
                        state: state,
                        serverName: "Seerr",
                        onAddExternalAddress: nil,
                        onRetry: { await dependencies.retrySeerrConnection() }
                    )
                } else if let vm = viewModel {
                    VStack(spacing: 0) {
                        Picker("", selection: $selectedSection) {
                            Text("catalog.tab.discover").tag(Section.discover)
                            Text("catalog.tab.myRequests").tag(Section.myRequests)
                            if appState.activeSeerrUser?.canManageRequests == true {
                                Text("catalog.tab.allRequests").tag(Section.allRequests)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.leading, leadingInset)
                        .padding(.trailing, metrics.rowInset)
                        .padding(.top, 20)

                        switch selectedSection {
                        case .discover:
                            CatalogDiscoverView(
                                viewModel: vm,
                                onSelect: { media in selectedMedia = media },
                                onSelectFilter: { filter in selectedFilter = filter }
                            )
                        case .myRequests:
                            CatalogMyRequestsView(
                                viewModel: vm,
                                onSelect: { media in selectedMedia = media },
                                isCovered: selectedMedia != nil
                            )
                        case .allRequests:
                            CatalogAllRequestsView(viewModel: vm)
                        }
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .reservesShellChrome()
            .refreshesPage("catalog", isUncovered: selectedMedia == nil && selectedFilter == nil, reload: refreshPage)
            // Present details as a full-screen cover (over the tab bar) instead of a push, so the bar is never hidden/removed and thus never re-templated gray on return (the tvOS 26 system bug). See detailCover.
            .detailCover(item: $selectedMedia) { media in
                CatalogDetailView(media: media)
            }
            .detailCover(item: $selectedFilter) { filter in
                CatalogFilteredGridView(filter: filter, cacheIdentity: appState.cacheIdentity)
            }
        }
        .onAppear(perform: bootstrap)
        .onChange(of: selectedSection) { _, newValue in
            guard let vm = viewModel else { return }
            switch newValue {
            case .myRequests:
                guard vm.myRequests.isEmpty,
                      let userID = appState.activeSeerrUser?.id else { return }
                Task { await vm.loadMyRequests(userID: userID) }
            case .allRequests:
                guard vm.allRequests.isEmpty else { return }
                Task {
                    await vm.loadAllRequests()
                    await vm.refreshAllRequestsCounts()
                }
            case .discover:
                // The rows were out of sight on the request lists; catch up on what was held.
                refreshDiscoverStatusesIfDue()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .seerrRequestsDidChange)) { _ in
            // Section-switch handlers only load EMPTY lists, so refresh already-loaded ones here; empty lists load on next switch.
            guard let vm = viewModel else { return }
            refreshDiscoverStatusesIfDue(dirty: true)
            if !vm.myRequests.isEmpty, let userID = appState.activeSeerrUser?.id {
                Task { await vm.loadMyRequests(userID: userID) }
            }
            if !vm.allRequests.isEmpty {
                Task {
                    await vm.loadAllRequests()
                    await vm.refreshAllRequestsCounts()
                }
            }
        }
        // A request of the user's moved (e.g. "Ready to watch"); markAllSeen empties the list.
        .onChange(of: dependencies.myRequestsWatcher.unseenEvents) { _, events in
            if !events.isEmpty { refreshDiscoverStatusesIfDue(dirty: true) }
        }
        // A kept tvOS tab page gets no second onAppear (BRW-204), a background round trip neither (Sodalite#117).
        .onChange(of: pageIsShown) { _, _ in refreshDiscoverStatusesIfDue() }
        .onReceive(NotificationCenter.default.publisher(for: AppActivity.didBecomeActive)) { _ in
            refreshDiscoverStatusesIfDue()
        }
        .onReceive(NotificationCenter.default.publisher(for: .playerModalPresenceDidChange)) { _ in
            refreshDiscoverStatusesIfDue()
        }
        // A detail or a filtered grid covers the rows; closing it runs what was held meanwhile.
        .onChange(of: selectedMedia == nil) { _, _ in refreshDiscoverStatusesIfDue() }
        .onChange(of: selectedFilter == nil) { _, _ in refreshDiscoverStatusesIfDue() }
        .onReceive(NotificationCenter.default.publisher(for: .seerrMediaInfoDidChange)) { note in
            guard let media = note.object as? SeerrMedia else { return }
            viewModel?.applyMediaInfo(of: media)
        }
        .onChange(of: appState.activeUser?.id) { _, _ in
            // Profile switch: cached Seerr state (permission-scoped discover, prior-user My Requests) is stale; reset so bootstrap() rebuilds once Seerr reconnects.
            viewModel = nil
            selectedMedia = nil
            selectedFilter = nil
            selectedSection = .discover
        }
        // Two profiles on one server that both have a Seerr stay connected through the switch, so the
        // trigger below never fires and the page kept its spinner.
        .onChange(of: appState.activeSeerrProfile) { _, profile in
            if profile != nil { bootstrap() }
        }
        .onChange(of: appState.isSeerrConnected) { _, connected in
            // Seerr came online after .onAppear already bailed bootstrap (no connection then); without this trigger the user saw an endless spinner until tab-hopping away and back.
            if connected {
                bootstrap()
            } else {
                viewModel = nil
                selectedMedia = nil
                selectedFilter = nil
                selectedSection = .discover
            }
        }
    }

    private func refreshPage(_ reason: PageRefreshReason) async {
        guard let vm = viewModel else { return }
        switch selectedSection {
        case .discover:
            switch reason {
            // The observers above already ask on every way back.
            case .returned: break
            case .idle: await vm.refreshDiscoverStatusesIfDue(hidden: false, idle: true)
            case .asked: await vm.reloadDiscoverInPlace()
            }
        case .myRequests: await vm.refreshMyRequestsInPlace()
        case .allRequests: await vm.refreshAllRequestsInPlace()
        }
    }

    private func refreshDiscoverStatusesIfDue(dirty: Bool = false) {
        guard let vm = viewModel else { return }
        // Home's gate: a player cover counts, PiP alone does not (the Catalog is usable next to it).
        let hidden = !pageIsShown || PlayerModalPresence.isPlayerCoverUp
            || selectedMedia != nil || selectedFilter != nil || selectedSection != .discover
        Task { await vm.refreshDiscoverStatusesIfDue(hidden: hidden, dirty: dirty) }
    }

    private func bootstrap() {
        guard appState.isSeerrConnected else { return }
        if viewModel == nil {
            let vm = CatalogViewModel(
                discoverService: dependencies.seerrDiscoverService,
                requestService: dependencies.seerrRequestService,
                mediaService: dependencies.seerrMediaService,
                cacheIdentity: appState.cacheIdentity,
                libraryCheck: libraryCheck,
                sightings: .shared
            )
            viewModel = vm
            Task { await vm.loadDiscover() }
        } else {
            refreshDiscoverStatusesIfDue()
        }
    }

    /// Reads the user at each check: their permissions can land after the view model was built.
    private var libraryCheck: CatalogViewModel.LibraryCheck? {
        guard let userID = appState.activeUser?.id else { return nil }
        return { [appState, items = dependencies.activeItems] request, title in
            guard let user = appState.activeUser, user.id == userID else { return nil }
            return await SeerrLibraryLookup(
                service: items, userID: userID, seesWholeLibrary: user.seesWholeLibrary
            ).holdsFile(of: request, title: title)
        }
    }

    private var notConnectedState: some View {
        VStack(spacing: 24) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 60))
                .foregroundStyle(.secondary)
            Text("catalog.empty.noServer.title")
                .font(.headline)
            Text("catalog.empty.noServer.description")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 600)

            // Quick-jump into Seerr setup so first-time users have a path forward; pushed inside Catalog's own NavigationStack so back returns to the tab.
            // themedNavigationDestination for the same reason every Settings push carries it: the
            // pushed host paints its own opaque background on iOS, which shows as a black page over
            // the app backdrop.
            NavigationLink {
                SeerrSettingsView()
                    .hidesShellTabBar()
                    .themedNavigationDestination()
            } label: {
                Label {
                    Text(String(
                        localized: "catalog.empty.noServer.setup",
                        defaultValue: "Set up Seerr"
                    ))
                } icon: {
                    Image(systemName: "arrow.right.circle")
                }
                .font(.body)
                .fontWeight(.medium)
                .padding(.horizontal, 32)
                .padding(.vertical, 16)
            }
            .buttonStyle(SettingsTileButtonStyle())
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

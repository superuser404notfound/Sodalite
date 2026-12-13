import SwiftUI

struct SearchView: View {
    @Environment(\.appState) private var appState
    @Environment(\.dependencies) private var dependencies
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @Environment(\.shellPaysLeadingInset) private var shellPaysLeading
    @Environment(\.shellBarInset) private var shellBarInset
    @Environment(\.shellPageFocusRequest) private var pageFocusRequest
    private var metrics: LayoutMetrics { LayoutMetrics.current(hSizeClass) }
    /// The edge the section headings and their rows share with every other tab (Sodalite#140).
    private var leadingInset: CGFloat { metrics.rowLeading(shellPaysLeading: shellPaysLeading) }
    @State private var viewModel: SearchViewModel?
    @State private var prefetchTask: Task<Void, Never>?
    @State private var destination: Destination?
    @State private var recentTerms: [String] = []
    /// Drives the iOS bar's Cancel button: the keyboard covers the tab bar, so without it Return was
    /// the only way out of the field (Sodalite#208).
    @State private var isSearchFieldEditing = false

    private var seerrBrowsingEnabled: Bool {
        SeerrSurfacePolicy.browsingEnabled(
            appState: appState,
            appearance: dependencies.appearancePreferences
        )
    }

    /// One cover for all three result kinds. Stacking a `fullScreenCover` per kind is the shape
    /// where only the last one attached ever presents, and the older path dies without a warning.
    private enum Destination: Identifiable {
        case library(MediaItem)
        /// A result's Play: its detail page, straight into the player.
        case play(MediaItem, fromBeginning: Bool)
        case catalog(SeerrMedia)
        case person(PersonRoute)

        var id: String {
            switch self {
            case .library(let item): "library-\(item.id)"
            case .play(let item, let fromBeginning): "play-\(item.id)-\(fromBeginning)"
            case .catalog(let media): "catalog-\(media.stableKey)"
            case .person(let route): "person-\(route.id)"
            }
        }
    }

    var body: some View {
        ThemeNavigationStack {
            VStack(spacing: 0) {
                #if os(tvOS)
                // SwiftUI's own search, not a UISearchContainerViewController in a representable: on
                // tvOS 26 the system keyboard cannot move inside a SwiftUI host. Its keys move through
                // focus guides of their own, and the host leaves layout guides out of what it hands
                // the focus engine, so every press failed and focus stayed on the first key, with the
                // linear and the grid layout alike (measured in the tvOS 26.5 simulator, also with a
                // bare container in a UIHostingController; tvOS 27 fixed it). `.searchable` is not
                // affected on either version.
                if let vm = viewModel {
                    resultsArea(vm: vm)
                        .searchable(
                            text: Bindable(vm).query,
                            prompt: Text(String(localized: "search.placeholder", defaultValue: "Search"))
                        )
                        .autocorrectionDisabled()
                        .focusSection()
                        .onChange(of: vm.query) { _, _ in
                            vm.scheduleSearch()
                        }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                #else
                searchBar

                if let vm = viewModel {
                    resultsArea(vm: vm)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                #endif
            }
            .reservesShellChrome()
            // Below the cover, so a detail page's own rows do not ask this host for a second one.
            .environment(\.playMediaItem, PlayMediaItemAction { item, fromBeginning in
                destination = .play(item, fromBeginning: fromBeginning)
            })
            // Full-screen cover (over the tab bar) instead of a push: the bar is never hidden/removed, so it is never re-templated gray on return (tvOS 26). See detailCover.
            .detailCover(item: $destination) { destination in
                switch destination {
                case .library(let item):
                    DetailRouterView(item: item)
                case .play(let item, let fromBeginning):
                    DetailRouterView(item: item, autoPlay: true, autoPlayFromBeginning: fromBeginning)
                case .catalog(let media):
                    CatalogDetailView(media: media)
                case .person(let route):
                    PersonDetailView(
                        personID: route.tmdbID,
                        jellyfinPersonID: route.jellyfinPersonID,
                        personName: route.name
                    )
                }
            }
        }
        #if os(tvOS)
        // The bar's room as real padding, so the search starts below it. A safe-area inset outside
        // the stack never reaches the UIKit search, and the one ThemeNavigationStack gives its root
        // would only push the results down, so it is zeroed here.
        .environment(\.shellBarInset, 0)
        .padding(.top, shellBarInset)
        #endif
        .onAppear(perform: bootstrap)
        .onChange(of: destination == nil) { _, closed in
            if !closed { recordRecentTerm() }
        }
        #if os(iOS)
        .onChange(of: appState.requestSearchFieldFocus) { _, _ in
            isSearchFieldEditing = true
        }
        #endif
        // Who takes part changed (Combine servers, a server muted or back): the next search uses it (Sodalite#85).
        .onChange(of: dependencies.sessionRegistry.participantsRevision) { _, _ in
            guard let vm = viewModel, let userID = appState.activeUser?.id else { return }
            vm.sources = dependencies.searchSources(activeUserID: userID)
        }
        // Reactive Seerr hookup: bootstrap captures the flag once, so hitting Search before restoreSession finishes the Seerr part would pin a nil service for the session. Re-sync on change keeps the catalog half live, and it follows the Catalog tab's visibility too (Sodalite#62).
        .onChange(of: seerrBrowsingEnabled) { _, enabled in
            viewModel?.seerrSearchService = enabled ? dependencies.seerrSearchService : nil
            // Re-run the active query so the Seerr half catches up without retyping.
            viewModel?.scheduleSearch()
        }
        .onChange(of: appState.activeUser?.id) { _, newValue in
            // Profile switch: drop the VM so .onAppear rebuilds for the new user (mirrors HomeView); keeping it pins the old userID into /Users/{id}/Items searches, 403ing the new token.
            viewModel = nil
            guard newValue != nil else { return }
            bootstrap()
        }
        // Pre-warm the poster cache on results-change so first focus doesn't pay round-trip + decode. Bounded-concurrency prefetch so it doesn't starve foreground bandwidth.
        // One handler on a combined key: a search sets all three lists in one pass, and three
        // handlers started three prefetches of the same URLs (BRW-203).
        .onChange(of: searchPosterKey) { _, _ in
            prefetchSearchPosters()
        }
    }

    private var searchPosterKey: [String] {
        guard let vm = viewModel else { return [] }
        return vm.jellyfinResults.map(\.originKey) + vm.seerrResults.map(\.stableKey) + vm.peopleResults.map { "p\($0.id)" }
    }

    /// Hand current result poster URLs to `ImageCache.prefetch`; cached URLs are skipped, so only new posters pay network on each results-change.
    private func prefetchSearchPosters() {
        guard let vm = viewModel else { return }
        var urls: [URL] = []
        for item in vm.jellyfinResults {
            if let url = dependencies.artworkService.posterURL(for: item) {
                urls.append(url)
            }
        }
        for media in vm.seerrResults {
            if let url = SeerrImageURL.poster(
                path: media.posterPath, size: .covering(ImageWidth.card)
            ) {
                urls.append(url)
            }
        }
        for person in vm.peopleResults {
            if let url = SeerrImageURL.profile(
                path: person.profilePath,
                size: .covering(metrics.castImageWidth)
            ) {
                urls.append(url)
            }
        }
        guard !urls.isEmpty else { return }
        let auth = ImageAuth.snapshot(dependencies.sessionRegistry)
        // The cancelled run releases its URL claims as it drains; waiting for it keeps the
        // replacement from skipping them (audit review R-BROWSE-1).
        let previous = prefetchTask
        previous?.cancel()
        prefetchTask = Task.detached(priority: .utility) {
            await previous?.value
            await ImageCache.prefetch(urls, auth: auth)
        }
    }

    #if !os(tvOS)
    /// Inline UIKit UITextField bar for iOS. tvOS uses `.searchable`, whose keyboard sits on the
    /// page, so its results stay visible while typing.
    @ViewBuilder
    private var searchBar: some View {
        if let vm = viewModel {
            HStack(spacing: 14) {
                HStack(spacing: 14) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    searchField(vm: vm)
                        .frame(maxWidth: .infinity, maxHeight: 42)
                        .onChange(of: vm.query) { _, _ in
                            vm.scheduleSearch()
                        }

                    if vm.isSearching {
                        ProgressView()
                            .scaleEffect(0.8)
                    }
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.Theme.restFill)
                )

                #if os(iOS)
                if isSearchFieldEditing {
                    // Only drops the keyboard: the field's own clear button already empties the query.
                    Button("common.cancel") {
                        isSearchFieldEditing = false
                    }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                #endif
            }
            .animation(.snappy, value: isSearchFieldEditing)
            .padding(.leading, metrics.screenLeading(shellPaysLeading: shellPaysLeading))
            .padding(.trailing, metrics.screenHInset)
            .padding(.top, 38)
            .padding(.bottom, 18)
        }
    }

    @ViewBuilder
    private func searchField(vm: SearchViewModel) -> some View {
        let placeholder = String(localized: "search.placeholder", defaultValue: "Search")
        #if os(iOS)
        SearchTextField(text: Bindable(vm).query, isEditing: $isSearchFieldEditing, placeholder: placeholder)
        #else
        SearchTextField(text: Bindable(vm).query, placeholder: placeholder)
        #endif
    }
    #endif

    @ViewBuilder
    private func resultsArea(vm: SearchViewModel) -> some View {
        let isEmpty = vm.jellyfinResults.isEmpty && vm.seerrResults.isEmpty && vm.peopleResults.isEmpty
        #if os(tvOS)
        // One scroll view for hits and empty states alike. Once the results host shows a scroll view,
        // UISearchController moves the field and keys into a container that scrolls with it, and when
        // the scroll view goes away again it lays the field out from the top of the screen, ignoring
        // the safe area: the field slid behind the top bar and the line above the keys (measured on an
        // Apple TV: field at y=0 instead of 157 after the hits gave way to an empty state).
        ScrollView(.vertical, showsIndicators: false) {
            if isEmpty {
                emptyState(vm: vm)
                    .containerRelativeFrame(.vertical)
            } else {
                resultsStack(vm: vm)
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .drivesShellBar()
        .background(SearchKeyboardFocuser(request: pageFocusRequest))
        #else
        if isEmpty {
            emptyState(vm: vm)
        } else {
            resultsView(vm: vm)
        }
        #endif
    }

    #if !os(tvOS)
    private func resultsView(vm: SearchViewModel) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            resultsStack(vm: vm)
        }
        // Scrolling the hits is the other way out of the keyboard, and it keeps the query.
        .scrollDismissesKeyboard(.immediately)
        .drivesShellBar()
    }
    #endif

    private func resultsStack(vm: SearchViewModel) -> some View {
        LazyVStack(alignment: .leading, spacing: 40) {
            if !vm.jellyfinResults.isEmpty {
                librarySection(items: vm.jellyfinResults)
            }
            // People sit between the two title rows: what the library already owns stays on top,
            // and the person leads into the catalog titles they belong to.
            if !vm.peopleResults.isEmpty {
                peopleSection(people: vm.peopleResults)
            }
            if !vm.seerrResults.isEmpty {
                catalogSection(items: vm.seerrResults)
            }
            if vm.isSearching {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 40)
            }
        }
        .padding(.vertical, 20)
    }

    private func librarySection(items: [MediaItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(icon: "house.fill", title: "search.section.library", tint: .accentColor)
                .padding(.leading, leadingInset)
                .padding(.trailing, 50)

            RowScrollView(leading: leadingInset, trailing: 50, vertical: 20) {
                LazyHStack(spacing: 30) {
                    ForEach(items) { item in
                        FocusableCard(opensMenuOnHold: true) {
                            destination = .library(item)
                        } content: { isFocused in
                            MediaCard(
                                item: item,
                                imageURL: dependencies.artworkService.imageURL(
                                    itemID: item.id,
                                    serverID: item.serverID,
                                    slot: .primary,
                                    tag: item.artwork.primary?.tag,
                                    maxWidth: ImageWidth.card
                                ),
                                style: .poster,
                                isFocused: isFocused
                            )
                        }
                        .mediaContextMenu(for: item) { destination = .library($0) }
                    }
                }
                .enrichesPosterBadges(items)
            }
            // .focusSection() so vertical nav crosses row boundaries when geometry doesn't line up (right-side catalog card over a one-item library row); else up-press finds nothing overhead and dies.
            .focusSectionCompat()
        }
    }

    /// Reuses the cast strip, so the portraits, focus ring and tier sizing are the ones the detail
    /// pages already ship; only the heading is drawn here to match the neighbouring sections.
    private func peopleSection(people: [SeerrPersonSearchResult]) -> some View {
        let members = people.map { person in
            CastMember(
                id: "person-\(person.id)",
                name: person.name,
                role: person.knownForSummary,
                imageURL: SeerrImageURL.profile(
                    path: person.profilePath,
                    size: .covering(metrics.castImageWidth)
                ),
                personID: person.id,
                jellyfinPersonID: nil
            )
        }

        return VStack(alignment: .leading, spacing: 12) {
            sectionHeader(icon: "person.2.fill", title: "search.section.people", tint: .purple)
                .padding(.leading, leadingInset)
                .padding(.trailing, 50)

            MediaCastRow(title: nil, members: members, inset: leadingInset) { member in
                guard let tmdbID = member.personID else { return }
                destination = .person(PersonRoute(tmdbID: tmdbID, name: member.name))
            }
        }
        .focusSectionCompat()
    }

    private func catalogSection(items: [SeerrMedia]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(icon: "tray.and.arrow.down", title: "search.section.catalog", tint: .orange)
                .padding(.leading, leadingInset)
                .padding(.trailing, 50)

            RowScrollView(leading: leadingInset, trailing: 50, vertical: 20) {
                LazyHStack(spacing: 30) {
                    // stableKey not id: Seerr's multi-search mixes movies and shows, and the bare
                    // TMDB id collides across the two namespaces (Audit 2026-09-25 BROWSE-8), the
                    // same reason PersonDetailView's filmography row keys on it.
                    ForEach(items, id: \.stableKey) { media in
                        FocusableCard {
                            destination = .catalog(media)
                        } content: { isFocused in
                            SeerrMediaCard(media: media, isFocused: isFocused)
                        }
                    }
                }
            }
            .focusSectionCompat()
        }
    }

    private func sectionHeader(icon: String, title: LocalizedStringKey, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.headline)
                .foregroundStyle(tint)
            Text(title)
                .font(.title3)
                .fontWeight(.semibold)
        }
    }

    @ViewBuilder
    private func emptyState(vm: SearchViewModel) -> some View {
        if vm.isSearching {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage = vm.errorMessage {
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 48))
                    .foregroundStyle(.tint)
                Text(errorMessage)
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 500)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if vm.query.trimmingCharacters(in: .whitespaces).count < 2, !recentTerms.isEmpty {
            recentSearches(vm: vm)
        } else if vm.query.trimmingCharacters(in: .whitespaces).count < 2 {
            VStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)
                Text("search.hint.startTyping")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                if !appState.isSeerrConnected {
                    Text("search.hint.connectSeerr")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 500)
                        .padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)
                Text("search.empty.noResults")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The last searches as chips, so a search can start again without the keyboard. Shown in place
    /// of the "start typing" hint while the field holds less than a word (UI round, 2026-12-13).
    private func recentSearches(vm: SearchViewModel) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("search.recent.title")
                .font(.rowHeading)
                .fontWeight(.semibold)
            // Clear sits on its own line under the chips. Down from the keyboard takes the nearest
            // control below, and wherever Clear shared a line with the chips it won from some key,
            // so one click wiped the list (found on an Apple TV).
            FlowLayout(spacing: 16) {
                ForEach(recentTerms, id: \.self) { term in
                    Button {
                        vm.query = term
                    } label: {
                        Label {
                            Text(verbatim: term)
                        } icon: {
                            Image(systemName: "clock.arrow.circlepath")
                        }
                        .font(.callout)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(SettingsTileButtonStyle())
                }
            }
            Button {
                recentStore?.clear()
                recentTerms = []
            } label: {
                Label("search.recent.clear", systemImage: "xmark")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
            }
            .buttonStyle(SettingsTileButtonStyle())
        }
        .padding(.horizontal, leadingInset)
        .padding(.top, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .focusSectionCompat()
    }

    private var recentStore: RecentSearches? {
        appState.profileKey.map { RecentSearches(scope: $0.storageScope) }
    }

    private func loadRecentTerms() {
        recentTerms = recentStore?.terms ?? []
    }

    /// A result was opened, so the term found something worth keeping.
    private func recordRecentTerm() {
        guard let vm = viewModel, let store = recentStore else { return }
        store.record(vm.query)
        recentTerms = store.terms
    }

    private func bootstrap() {
        loadRecentTerms()
        guard viewModel == nil, let userID = appState.activeUser?.id else { return }
        viewModel = SearchViewModel(
            itemService: dependencies.activeItems,
            seerrSearchService: seerrBrowsingEnabled ? dependencies.seerrSearchService : nil,
            userID: userID,
            sources: dependencies.searchSources(activeUserID: userID)
        )
    }
}

#if os(tvOS)
/// Hands focus to the search keyboard when a click on the top bar asks the page for it. SwiftUI has
/// no way to do that on tvOS (`searchFocused` is unavailable there) and the shell's focus reset only
/// reaches SwiftUI views, so a click on the Search tab left focus on the tab. This view sits in the
/// results, which `.searchable` hosts inside its UISearchContainerViewController, so the container
/// is up its responder chain.
private struct SearchKeyboardFocuser: UIViewRepresentable {
    let request: Int

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        guard context.coordinator.handled != request else { return }
        context.coordinator.handled = request
        DispatchQueue.main.async {
            var responder: UIResponder? = view
            while let current = responder, !(current is UISearchContainerViewController) {
                responder = current.next
            }
            guard let container = responder as? UISearchContainerViewController,
                  let system = UIFocusSystem.focusSystem(for: container) else { return }
            system.requestFocusUpdate(to: container.searchController)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(handled: request)
    }

    final class Coordinator {
        var handled: Int
        init(handled: Int) { self.handled = handled }
    }
}
#endif

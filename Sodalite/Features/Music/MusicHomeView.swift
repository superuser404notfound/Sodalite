import SwiftUI

@Observable @MainActor final class MusicHomeViewModel {
    private(set) var albums: [MediaItem] = []
    /// The album grid's fallback list, filled only when the server holds no albums at all.
    private(set) var songs: [MediaItem] = []
    private(set) var isLoading = false
    @ObservationIgnored private var loadGeneration = 0
    /// Set only when the fetch threw. `try? ... ?? []` used to collapse every failure into an empty
    /// array, so a 400, a decode mismatch and a genuinely empty music library all rendered the same
    /// "No albums found" screen and left nothing in the diagnostic log either (Sodalite#88). Empty
    /// and failed are not the same state, the rule Home already follows for its rows.
    private(set) var errorMessage: String?

    /// The error screen is for a viewer with nothing else to look at. A reload that fails while a
    /// grid is already up keeps the grid, so a transient hiccup does not empty the tab. The fallback
    /// track list counts as content for the same reason.
    var displayedError: String? { albums.isEmpty && songs.isEmpty ? errorMessage : nil }

    /// A page of tracks, not a paginated list. High enough that an album-less library arrives whole
    /// in practice, low enough that a 40k-track server does not build a view nobody can scroll; the
    /// service says in the log when it had to cut.
    static let songLimit = 500

    /// `serverID` stamps items a server returned without one, so their artwork and playback route
    /// to the server they came from (Sodalite#85). `quietly` leaves the shown albums up while it reads,
    /// for the page refreshing itself.
    func load(service: MusicBackend, userID: String?, serverID: String? = nil, quietly: Bool = false) async {
        guard let userID else {
            LogTap.shared.note("[music] albums: no active user, nothing requested")
            return
        }
        loadGeneration &+= 1
        let generation = loadGeneration
        // A quiet read over the first one keeps its spinner.
        if !quietly { isLoading = true }
        defer { if generation == loadGeneration { isLoading = false } }
        do {
            let fetched = Self.stamped(try await service.getAlbums(userID: userID), serverID: serverID)
            // The server was switched meanwhile; its load is the one that counts.
            guard generation == loadGeneration else { return }
            if albums != fetched { albums = fetched }
            errorMessage = nil
            LogTap.shared.note("[music] albums: \(fetched.count) returned")
            if fetched.isEmpty {
                await loadSongs(service: service, userID: userID, serverID: serverID)
            } else {
                songs = []
            }
        } catch is CancellationError {
            // A cancelled reload is not an outcome. The next one answers.
        } catch {
            guard generation == loadGeneration else { return }
            errorMessage = ErrorText.user(for: error)
            LogTap.shared.note("[music] albums failed: \(HTTPDiagnostics.describe(error))")
        }
    }

    /// Jellyfin builds `MusicAlbum` from folder boundaries, not from the tracks' `Album` tag, so a
    /// library whose files sit in one flat folder answers the album query with nothing while its
    /// tracks are right there, and every route into music in this app went through an album
    /// (Sodalite#88). Zero albums is the only state that asks this question.
    ///
    /// A failure here does not become the tab's verdict: the server already answered the first
    /// question, and "no albums" stays what it said.
    private func loadSongs(service: MusicBackend, userID: String, serverID: String?) async {
        do {
            let generation = loadGeneration
            let fetched = Self.stamped(try await service.getAllSongs(userID: userID, limit: Self.songLimit), serverID: serverID)
            guard generation == loadGeneration else { return }
            if songs != fetched { songs = fetched }
        } catch is CancellationError {
            // A cancelled reload is not an outcome. The next one answers.
        } catch {
            LogTap.shared.note("[music] all songs failed: \(HTTPDiagnostics.describe(error))")
        }
    }

    static func stamped(_ items: [MediaItem], serverID: String?) -> [MediaItem] {
        guard let serverID, !serverID.isEmpty else { return items }
        return items.map { item in
            var item = item
            if item.serverID == nil { item.serverID = serverID }
            return item
        }
    }
}

struct MusicHomeView: View {
    /// Participants with a music library, active first (Sodalite#85).
    let capableServerIDs: [String]

    @Environment(\.appState) private var appState
    @Environment(\.dependencies) private var dependencies
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @State private var viewModel = MusicHomeViewModel()
    @State private var selectedAlbum: MediaItem?
    @FocusState private var focusedAlbumID: String?
    @State private var rememberedServerID: String?
    /// The profile `rememberedServerID` was read for; nothing loads before it matches, so a stored
    /// secondary is not preceded by a throwaway load from the active server.
    @State private var rememberedLoadedFor: ProfileKey?
    @State private var isServerPickerPresented = false

    private var sources: [MusicSource] {
        dependencies.activeUserID.map { dependencies.musicSources(activeUserID: $0) } ?? []
    }

    private var chosenServerID: String? {
        LiveTVServerChoice.resolve(
            capable: capableServerIDs, available: sources.map(\.serverID), remembered: rememberedServerID)
    }

    /// Before the first probe lands this is the active server, exactly as before Sodalite#85.
    private var source: MusicSource? {
        let all = sources
        return all.first { $0.serverID == chosenServerID } ?? all.first { $0.isActive }
    }

    private var tint: Color {
        dependencies.appearancePreferences.effectiveTint(
            isSupporter: dependencies.storeKitService.isSupporter)
    }

    private func load(quietly: Bool = false) async {
        guard rememberedLoadedFor == appState.profileKey, let source else { return }
        await viewModel.load(service: source.musicService, userID: source.userID, serverID: source.serverID,
                             quietly: quietly)
    }

    var body: some View {
        let metrics = LayoutMetrics.current(hSizeClass)
        ThemeNavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    if MusicSwitcher.isVisible(capable: capableServerIDs), let source {
                        ServerChip(name: source.serverName, tint: tint, isFocusable: true) {
                            isServerPickerPresented = true
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, metrics.gridInset)
                        .padding(.top, hSizeClass == .compact ? 16 : 40)
                    }
                    if dependencies.musicPlaybackCoordinator.currentItem != nil {
                        NowPlayingCard()
                            .padding(.horizontal, metrics.gridInset)
                            .padding(.top, hSizeClass == .compact ? 16 : 40)
                            .animation(.spring(response: 0.35, dampingFraction: 0.85),
                                       value: dependencies.musicPlaybackCoordinator.currentItem?.id)
                    }
                    gridContent
                }
            }
            .drivesShellBar()
            .scrollsUnderShellChrome()
            .hidesNavigationBar()
            .pullsToRefresh()
            .refreshesPage("music", isUncovered: selectedAlbum == nil) { _ in await load(quietly: true) }
            // Full-screen cover (over the tab bar) instead of a push: the bar is never hidden/removed, so it is never re-templated gray on return (tvOS 26). See detailCover.
            .detailCover(item: $selectedAlbum) { album in
                AlbumDetailView(album: album)
            }
        }
        .menuPresentation(isPresented: $isServerPickerPresented) {
            CatalogPickerSheet(
                title: String(localized: "multiServer.picker.header.label"),
                options: MusicSwitcher.options(capable: capableServerIDs, sources: sources),
                selectedID: chosenServerID,
                onSelect: { serverID in
                    dependencies.rememberMusicServer(serverID)
                    rememberedServerID = serverID
                    isServerPickerPresented = false
                },
                onCancel: { isServerPickerPresented = false })
        }
        .task(id: appState.profileKey) {
            rememberedServerID = dependencies.rememberedMusicServerID()
            rememberedLoadedFor = appState.profileKey
        }
        .task(id: source.map { "\($0.serverID)|\($0.userID)|\(rememberedLoadedFor?.storageScope ?? "")" }) {
            await load()
            // Do NOT force focus into the grid: entering a tab should leave focus on the tab bar
            // (descends only on press-down). Auto-setting focusedAlbumID yanked focus into content and
            // disrupted the engine when an album was open; it still tracks the focused card for styling, system-driven.
        }
    }

    @ViewBuilder
    private var gridContent: some View {
        if viewModel.isLoading {
            // .focusable so the tab keeps a focus target while loading; without one tvOS bounces focus to the previous tab.
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 400)
                .focusableSurface()
        } else if let error = viewModel.displayedError {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 40))
                    .foregroundStyle(.secondary)
                Text(error)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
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
            .padding(.horizontal, 40)
            .frame(maxWidth: .infinity, minHeight: 400)
        } else if viewModel.albums.isEmpty, !viewModel.songs.isEmpty {
            songList
        } else if viewModel.albums.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "music.note")
                    .font(.system(size: 40))
                    .foregroundStyle(.tertiary)
                Text("No albums found")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 400)
            .focusableSurface()
        } else {
            let metrics = LayoutMetrics.current(hSizeClass)
            LazyVGrid(columns: [
                GridItem(
                    .adaptive(minimum: metrics.gridColumnMinimum(
                        cardScale: dependencies.appearancePreferences.cardScale)),
                    spacing: metrics.gridSpacing
                )
            ], spacing: gridRowSpacing) {
                ForEach(viewModel.albums) { album in
                    Button {
                        selectedAlbum = album
                    } label: {
                        MediaCard(
                            item: album,
                            imageURL: dependencies.artworkService.posterURL(for: album),
                            style: .square,
                            isFocused: focusedAlbumID == album.id
                        )
                    }
                    .buttonStyle(GridCardButtonStyle())
                    .focused($focusedAlbumID, equals: album.id)
                }
            }
            .padding(.horizontal, metrics.gridInset)
            .padding(.vertical, hSizeClass == .compact ? 24 : 40)
        }
    }

    /// What a library without albums has to offer. Track numbers are deliberately not drawn here:
    /// they come from each file's own tag, so in a list that spans albums they count 1, 1, 2, 3, 2.
    private var songList: some View {
        let metrics = LayoutMetrics.current(hSizeClass)
        let coordinator = dependencies.musicPlaybackCoordinator
        return VStack(alignment: .leading, spacing: hSizeClass == .compact ? 20 : 28) {
            VStack(alignment: .leading, spacing: 8) {
                Text("music.songs.title")
                    .font(.title2)
                    .fontWeight(.bold)
                Text("music.songs.ungrouped")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 16) {
                GlassActionButton(
                    title: "album.detail.play",
                    systemImage: "play.fill",
                    isProminent: true
                ) {
                    coordinator.play(queue: viewModel.songs, startAt: 0, contextTitle: Self.songsTitle)
                }

                GlassActionButton(
                    title: "album.detail.shuffle",
                    systemImage: "shuffle"
                ) {
                    coordinator.play(queue: viewModel.songs.shuffled(), startAt: 0, contextTitle: Self.songsTitle)
                }
            }
            .collapsesActionButtonLabel()

            LazyVStack(spacing: 8) {
                ForEach(Array(viewModel.songs.enumerated()), id: \.element.id) { index, song in
                    TrackRow(
                        song: song,
                        number: nil,
                        isCurrent: coordinator.currentItem?.id == song.id,
                        isPlaying: coordinator.isPlaying,
                        onSelect: {
                            // Tapping the already-playing track just opens the player; don't restart it.
                            if coordinator.currentItem?.id == song.id {
                                coordinator.requestNowPlayingPresentation()
                            } else {
                                coordinator.play(queue: viewModel.songs, startAt: index, contextTitle: Self.songsTitle)
                            }
                        }
                    )
                }
            }
        }
        .padding(.horizontal, metrics.gridInset)
        .padding(.vertical, hSizeClass == .compact ? 24 : 40)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The player's context line, so a track started from here is not titled after an album it has none of.
    private static var songsTitle: String { String(localized: "music.songs.title", defaultValue: "Songs") }

    /// tvOS keeps its 50pt row gap (byte-identical); other tiers track the metrics grid spacing.
    private var gridRowSpacing: CGFloat {
        #if os(tvOS)
        50
        #else
        LayoutMetrics.current(hSizeClass).gridSpacing
        #endif
    }
}

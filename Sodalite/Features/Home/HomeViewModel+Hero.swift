import Foundation

/// Where playback of an item ended. Plex numbers its items from 1 on every server, so in a combined Home the
/// id alone can name two titles. A stop without a server (the offline progress sync) goes by the id.
nonisolated struct PlaybackStop: Equatable, Sendable {
    let itemID: String
    let position: Duration
    var serverID: String?

    func concerns(_ item: MediaItem) -> Bool {
        item.id == itemID && (serverID == nil || item.serverID == nil || serverID == item.serverID)
    }
}

extension HomeViewModel {
    /// Runs with every Home load, so a changed mode in Customize Home lands with the row reload it
    /// already triggers. Discover keeps its picks across reloads of the same mode: a reshuffle on
    /// every return to the tab would swap the banner out from under someone about to tap it. Only what
    /// the server knows about them is fetched again, so Play still says where the viewer stopped.
    func reloadHero() {
        let selection = currentHeroSelection
        recallHero(selection)
        heroTask?.cancel()
        // `refreshIfStale` drops these once the rows are in, which can be before the banner's answer.
        let stops = Array(pendingPositions.values)
        if selection.mode == .discover, heroLoaded == selection, !heroItems.isEmpty {
            heroTask = Task { [weak self] in await self?.refreshHeroPicks(selection, applying: stops) }
            return
        }
        guard selection.mode != .off else {
            heroItems = []
            heroLoaded = selection
            return
        }
        heroTask = Task { [weak self] in await self?.loadHero(selection, applying: stops) }
    }

    /// What the banner shows: the mode, and the libraries left out of it (Sodalite#238).
    struct HeroSelection: Equatable {
        let mode: HomeHeroMode
        let excludedLibraries: Set<String>

        var cacheKey: String {
            FilterCacheKey.Home.hero(mode: mode.rawValue) + HomeHeroLibraries.signature(excludedLibraries)
        }
    }

    var currentHeroSelection: HeroSelection {
        HeroSelection(
            mode: FavoritesAvailability.effective(HomeHeroMode.stored(scope: homeScope), offered: sources.offersFavorites),
            excludedLibraries: HomeHeroLibraries.excluded(scope: homeScope)
        )
    }

    /// The banner's last titles per profile and mode, for this run of the app. Home is rebuilt
    /// when the profile or server changes and when a shell drops a tab page; without this the banner then came back empty, refetched and
    /// faded its art in again, while the rows beside it repainted at once from their feed cache.
    private static var heroMemory: [String: [MediaItem]] = [:]

    private func heroMemoryKey(_ selection: HeroSelection) -> String { "\(homeScope)|\(selection.cacheKey)" }

    /// Puts the remembered titles up before any request, the banner's half of `hydrateFeedFromCache`:
    /// this run's own first, else what the last run stored on disk. The disk copy is painted but not
    /// counted as loaded, so the request still goes out; that is what keeps Discover reshuffling on
    /// every launch, and a changed list then crossfades in rather than the banner popping in late and
    /// pushing the rows down.
    func recallHero(_ selection: HeroSelection? = nil) {
        let selection = selection ?? currentHeroSelection
        guard heroLoaded != selection, selection.mode != .off else { return }
        if let remembered = Self.heroMemory[heroMemoryKey(selection)] {
            heroItems = remembered
            heroLoaded = selection
        } else if heroItems.isEmpty,
                  let stored = FilterCache.shared.homeFilterItems(
                      filterKey: selection.cacheKey, identity: feedIdentity
                  ), !stored.isEmpty {
            heroItems = stored
        }
    }

    /// How many titles the carousel pages through.
    static let heroLimit = 8

    /// Movies and shows across every source, keeping only the ones with a backdrop: a hero without
    /// art is a black slab. Its own query rather than a row's, because that row may be switched off
    /// and asks for none of the overview, genre and rating fields the hero prints. A source that
    /// fails just contributes nothing; the rows report reachability.
    ///
    /// Jellyfin cannot leave a library out of a query, only scope one to a single library. So a
    /// server with a library left out gets one query per library it still allows, and a server
    /// with none left out keeps the single unscoped query (Sodalite#238).
    func loadHero(_ selection: HeroSelection, applying stops: [PlaybackStop] = [], keeping kept: [MediaItem] = []) async {
        let mode = selection.mode
        let query = Self.heroQuery(mode)
        let excluded = selection.excludedLibraries
        // Secondaries are raced like every other fan-out, so a dead one cannot hold the banner for
        // the full request timeout (BRW-R202).
        let outcomes = await SourceFanOut.collect(sources, deadline: secondaryDeadline) { source in
            await Self.heroItems(source: source, query: query, excluded: excluded)
                .map { $0.stamped(serverID: source.serverID) }
        }
        let perSource: [[MediaItem]] = outcomes.compactMap {
            if case .value(let items) = $0 { return items }
            return nil
        }
        guard !Task.isCancelled else { return }
        let candidates = perSource.joined().filter { !$0.artwork.backdrops.isEmpty }
        let ordered: [MediaItem] = switch mode {
        // Undated last.
        case .recentlyAdded: candidates.sorted { ($0.added ?? .distantPast) > ($1.added ?? .distantPast) }
        // Each server shuffled its own; shuffling again mixes the servers of a combined Home.
        case .discover, .favorites: candidates.shuffled()
        case .off: []
        }
        // A reload of a mode already on screen keeps its shuffled picks: Favorites runs this with
        // every Home load, and each new order sent the banner back to its first page.
        let keepsPicks = heroLoaded == selection && mode != .recentlyAdded
        let fresh = if !kept.isEmpty {
            Self.toppedUp(kept, from: ordered, limit: Self.heroLimit)
        } else if keepsPicks {
            Self.keepingPicks(heroItems, from: ordered, limit: Self.heroLimit)
        } else {
            Array(ordered.prefix(Self.heroLimit))
        }
        showHero(Self.withStops(stops, in: fresh), for: selection)
    }

    /// Discover's half of a reload: the picks stay, with what the server now knows about them.
    private func refreshHeroPicks(_ selection: HeroSelection, applying stops: [PlaybackStop]) async {
        let idsByServer = Dictionary(grouping: heroItems, by: { $0.serverID ?? "" }).mapValues { $0.map(\.id) }
        let outcomes = await SourceFanOut.collect(
            sources, deadline: secondaryDeadline
        ) { source -> [MediaItem] in
            guard let ids = idsByServer[source.serverID] else { return [] }
            return await Self.heroPicks(ids, source: source).map { $0.stamped(serverID: source.serverID) }
        }
        guard !Task.isCancelled else { return }
        let answered: [MediaItem] = outcomes.flatMap { outcome -> [MediaItem] in
            if case .value(let items) = outcome { return items }
            return []
        }
        let fresh = Self.refreshedPicks(heroItems, with: Self.withStops(stops, in: answered))
        // A watched title makes room for a new one, or the banner would run down to a single page.
        guard fresh.count == heroItems.count else {
            await loadHero(selection, applying: stops, keeping: fresh)
            return
        }
        showHero(fresh, for: selection)
    }

    nonisolated private static func heroPicks(_ ids: [String], source: HomeSource) async -> [MediaItem] {
        var query = MediaQuery(
            kinds: [.movie, .series], page: .first(ids.count),
            fields: .row.adding(.overview, .genres, .officialRating, .productionYear))
        query.ids = ids
        return (try? await source.libraryService.getItems(userID: source.userID, query: query))?.items ?? []
    }

    /// The shown picks in their order with fresh data. One the server did not answer for stays as it was, and
    /// one watched since leaves, because Discover shows unwatched titles.
    static func refreshedPicks(_ shown: [MediaItem], with answered: [MediaItem]) -> [MediaItem] {
        let fresh = Dictionary(answered.map { ($0.originKey, $0) }, uniquingKeysWith: { first, _ in first })
        return shown.compactMap { item in
            let item = fresh[item.originKey] ?? item
            let state = item.userState
            return state?.played == true && (state?.position ?? .zero) == .zero ? nil : item
        }
    }

    static func toppedUp(_ kept: [MediaItem], from candidates: [MediaItem], limit: Int) -> [MediaItem] {
        let known = Set(kept.map(\.originKey))
        return Array((kept + candidates.filter { !known.contains($0.originKey) }).prefix(limit))
    }

    static func withStops(_ stops: [PlaybackStop], in items: [MediaItem]) -> [MediaItem] {
        items.map { item in
            guard let stop = stops.first(where: { $0.concerns(item) }) else { return item }
            var item = item
            item.setResumePosition(stop.position)
            return item
        }
    }

    private func showHero(_ fresh: [MediaItem], for selection: HeroSelection) {
        // An equal list leaves the banner alone. One with only a new position goes in: the banner keeps its
        // page and its art, which follow the titles.
        if fresh != heroItems || heroLoaded != selection { heroItems = fresh }
        heroLoaded = selection
        rememberHero(fresh, for: selection)
    }

    private func rememberHero(_ items: [MediaItem], for selection: HeroSelection) {
        Self.heroMemory[heroMemoryKey(selection)] = items
        // On the main actor, like the precompute's writes: eight items of JSON.
        FilterCache.shared.setHomeFilterItems(items, filterKey: selection.cacheKey, identity: feedIdentity)
    }

    /// The banner's half of `applyPlaybackPosition`.
    func applyHeroStop(_ stop: PlaybackStop) {
        guard heroItems.contains(where: stop.concerns) else { return }
        heroItems = Self.withStops([stop], in: heroItems)
        if let heroLoaded { rememberHero(heroItems, for: heroLoaded) }
    }

    /// The titles already shown that are still candidates, in their order and with the fresh data,
    /// then new candidates in their given order up to `limit`. A removed favourite drops out.
    static func keepingPicks(_ shown: [MediaItem], from candidates: [MediaItem], limit: Int) -> [MediaItem] {
        let fresh = Dictionary(candidates.map { ($0.originKey, $0) }, uniquingKeysWith: { first, _ in first })
        var picks = shown.compactMap { fresh[$0.originKey] }
        var taken = Set(picks.map(\.originKey))
        for item in candidates where picks.count < limit && !taken.contains(item.originKey) {
            picks.append(item)
            taken.insert(item.originKey)
        }
        return Array(picks.prefix(limit))
    }

    /// One server's candidates. When its library list does not arrive, the server contributes
    /// nothing rather than an unscoped answer that would bring the left-out libraries back.
    nonisolated private static func heroItems(source: HomeSource, query: MediaQuery, excluded: Set<String>) async -> [MediaItem] {
        let service = source.libraryService
        let user = source.userID
        guard excluded.contains(where: { HomeHeroLibraries.key($0, belongsTo: source.serverID) }) else {
            return (try? await service.getItems(userID: user, query: query))?.items ?? []
        }
        guard let libraries = try? await service.getLibraries(userID: user) else { return [] }
        let included = HomeHeroLibraries.included(libraries, serverID: source.serverID, excluded: excluded)
        return await withTaskGroup(of: [MediaItem].self) { group in
            for library in included {
                var scoped = query
                scoped.parent = library.id
                group.addTask { (try? await service.getItems(userID: user, query: scoped))?.items ?? [] }
            }
            var all: [MediaItem] = []
            for await items in group { all += items }
            return all
        }
    }

    static func heroQuery(_ mode: HomeHeroMode) -> MediaQuery {
        var query = MediaQuery(
            kinds: [.movie, .series],
            page: .first(heroLimit * 2),
            fields: .row.adding(.overview, .genres, .officialRating, .productionYear)
        )
        switch mode {
        case .recentlyAdded:
            query.sort = [.dateAdded]
            query.direction = .descending
            // The banner advertises what to watch next, so a title already seen has no place in it
            // (Sodalite#246). A show counts as seen only once every episode is, so one with new
            // episodes stays. The Recently Added rows below keep everything, as Jellyfin intends.
            query.states = [.unplayed]
        case .discover:
            query.sort = [.random]
            query.states = [.unplayed]
        case .favorites:
            query.sort = [.random]
            query.favoriteOnly = true
        case .off:
            break
        }
        return query
    }

    func heroBackdropURL(for item: MediaItem) -> URL? {
        imageService.backdropURL(for: item, maxWidth: ImageWidth.fullBleed)
    }

    /// The upright iPhone's banner crops the backdrop to 4:5 (see `ImageWidth.tallHero`).
    func heroTallBackdropURL(for item: MediaItem) -> URL? {
        imageService.backdropURL(for: item, maxWidth: ImageWidth.tallHero)
    }

    /// The upright iPhone's banner falls back to the poster for a title without a backdrop. 1280 covers the widest iPhone at 3x (440pt is 1320px, cropped at the sides by the 4:5
    /// box); `fullBleed` decoded a 2:3 poster at 1920x2880, 22MB per page, and slowed every swipe.
    func heroPosterURL(for item: MediaItem) -> URL? {
        imageService.posterURL(for: item, maxWidth: 1280)
    }
}

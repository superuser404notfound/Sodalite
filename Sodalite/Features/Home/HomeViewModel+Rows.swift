import SwiftUI

// MARK: - Per-Row Fetching

extension HomeViewModel {

    /// The series an entry below series level belongs to, nil for everything that is already one.
    private func seriesFoldTarget(_ item: MediaItem) -> String? {
        switch item.kind {
        case .episode, .season: item.seriesId
        default: nil
        }
    }

    /// /Items/Latest (GroupItems default) answers with whatever level of the show its grouping
    /// landed on: a bare Episode when a series gained exactly one, the Season a bulk addition went
    /// into (Jellyfin 12 groups per season), or the Series. Replace both sub-series levels with the
    /// parent series (one batched Ids lookup) and dedupe, so a row titled Latest Shows holds shows
    /// and a tap lands on the series page; on lookup failure fall back to the unfolded items rather
    /// than going empty.
    private func foldIntoSeries(_ items: [MediaItem], source: HomeSource) async -> [MediaItem] {
        let seriesIDs = items.compactMap(seriesFoldTarget)
        guard !seriesIDs.isEmpty else { return items }

        let query = MediaQuery(
            ids: Array(Set(seriesIDs)),
            fields: .row
        )
        guard let response = try? await source.libraryService.getItems(userID: source.userID, query: query) else {
            return items
        }
        let seriesByID = Dictionary(
            response.items.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // Fold-local: N seasons or episodes of one series map to N copies of that series item. It is
        // NOT the row's uniqueness guarantee, which lives in HomeRowData's init, because this whole
        // function returns early when the list carries nothing below series level at all.
        var seen = Set<String>()
        var folded: [MediaItem] = []
        for item in items {
            let mapped: MediaItem
            if let seriesID = seriesFoldTarget(item), let series = seriesByID[seriesID] {
                mapped = series
            } else {
                mapped = item
            }
            if seen.insert(mapped.id).inserted {
                folded.append(mapped)
            }
        }
        return folded
    }

    /// One library's Latest list. An empty answer is read again as the library's first page, newest
    /// first: a server that builds its libraries from remote catalogs can switch `/Items/Latest`
    /// off and answer `[]` for every library while `/Items` still lists them. On Jellyfin an empty
    /// Latest means an empty library, so the second read costs one request there and finds nothing.
    func latestInLibrary(
        source: HomeSource, libraryID: String, kinds: [MediaKind]?, limit: Int
    ) async throws -> [MediaItem] {
        let latest = try await source.libraryService.getLatestMedia(
            userID: source.userID, parentID: libraryID, kinds: kinds, limit: limit
        )
        guard latest.isEmpty else { return latest }
        let query = MediaQuery(
            parent: libraryID,
            kinds: kinds,
            sort: [.dateAdded],
            direction: .descending,
            page: .first(limit),
            fields: .row
        )
        return (try? await source.libraryService.getItems(userID: source.userID, query: query).items) ?? []
    }

    /// Latest from several libraries at once, in library order (BRW-210: one after another cost a
    /// round trip per library, or two for a library whose Latest answers empty). A failed library
    /// contributes an empty list.
    func latestLists(
        source: HomeSource, libraryIDs: [String], kinds: [MediaKind]?, limit: Int
    ) async -> [[MediaItem]] {
        let tasks = libraryIDs.map { id in
            Task { @MainActor in
                (try? await self.latestInLibrary(
                    source: source, libraryID: id, kinds: kinds, limit: limit
                )) ?? []
            }
        }
        return await withTaskCancellationHandler {
            var lists: [[MediaItem]] = []
            for task in tasks { lists.append(await task.value) }
            return lists
        } onCancel: {
            tasks.forEach { $0.cancel() }
        }
    }

    /// The source's library list, awaited rather than read off `myMediaLibraries`: the fan-out
    /// fills that field from the same task group, so on the first load of a session it is empty.
    private func homeLibraries(source: HomeSource) async -> [MediaLibrary] {
        if let task = librariesTasks[source.serverID] ?? (source.isActive ? librariesTask : nil),
           let fetched = await task.value {
            return fetched
        }
        return myMediaLibraries.filter { ($0.serverID ?? source.serverID) == source.serverID }
    }

    /// The active server's row, errors read as "no answer", which is what Home has always done.
    func loadRow(config: HomeRowConfig) async -> HomeRowData? {
        (try? await loadRow(config: config, source: sources[0])) ?? nil
    }

    /// One row from one source. Throws, so the combined fan-out can tell a refused token from a
    /// server that is down (Sodalite#85). nil for the row types this does not fetch.
    func loadRow(config: HomeRowConfig, source: HomeSource) async throws -> HomeRowData? {
        do {
            let type = config.type
            let items: [MediaItem]
            // Continue Watching, Next Up and Upcoming stay false: they are queues of what to watch
            // next, built by endpoints a grid cannot page.
            var hasMore = false

            switch type {
            case .continueWatching:
                if HomeRowConfig.mergeContinueWatchingNextUp(scope: homeScope) {
                    // Combined row: resume items, then Next Up. The two fetches ride concurrently
                    // (Sodalite#117): every other row in the fan-out issues one call, so a serial
                    // pair made the row at the TOP of Home the last one to paint, for a full extra
                    // round trip. Next Up already excludes resumables server-side
                    // (EnableResumable=false); the id dedupe is belt-and-suspenders. Next Up
                    // failing must not take resume items down (try?), and resume failing takes the
                    // row down as before, cancelling the Next Up call on the way out.
                    let rewatching = HomeRowConfig.enableRewatchingNextUp(scope: homeScope)
                    async let resumeResponse = source.libraryService.getResumeItems(userID: source.userID, mediaType: "Video", limit: 16)
                    async let nextUpResponse = source.libraryService.getNextUp(userID: source.userID, seriesID: nil, limit: 16, rewatching: rewatching)
                    let resume = HomeMerger.oneTilePerTitle(try await resumeResponse.items)
                    let nextUp = (try? await nextUpResponse)?.items ?? []
                    var seen = Set(resume.map(\.id))
                    items = DroppedSeriesStore.filter(
                        resume + nextUp.filter { seen.insert($0.id).inserted },
                        serverID: source.serverID, scope: homeScope
                    )
                } else {
                    let resume = try await source.libraryService.getResumeItems(userID: source.userID, mediaType: "Video", limit: 16).items
                    items = DroppedSeriesStore.filter(HomeMerger.oneTilePerTitle(resume), serverID: source.serverID, scope: homeScope)
                }

            case .nextUp:
                let rewatching = HomeRowConfig.enableRewatchingNextUp(scope: homeScope)
                let response = try await source.libraryService.getNextUp(userID: source.userID, seriesID: nil, limit: 16, rewatching: rewatching)
                items = DroppedSeriesStore.filter(response.items, serverID: source.serverID, scope: homeScope)

            case .upcoming:
                items = try await loadUpcoming(source: source)

            case .latestMovies:
                // Per movies library, like Latest Shows. Without ParentId, Jellyfin 12 scans the
                // newest Limit*2 items across every library before the type filter applies, so a
                // server whose recent additions are all episodes answers zero movies (Sodalite#231).
                let libraries = await homeLibraries(source: source)
                let allMovieLibraries = libraries.filter { $0.type == .movies }
                let movieLibraries = allMovieLibraries.filter {
                    !libraryLayout.isHidden($0, fallbackServerID: source.serverID)
                }
                if !allMovieLibraries.isEmpty, movieLibraries.isEmpty {
                    items = []
                } else if movieLibraries.isEmpty {
                    items = try await source.libraryService.getLatestMedia(
                        userID: source.userID,
                        parentID: nil,
                        kinds: [.movie],
                        limit: 16
                    )
                    hasMore = items.count >= 16
                } else {
                    let lists = await latestLists(
                        source: source, libraryIDs: movieLibraries.map(\.id), kinds: [.movie], limit: 16
                    )
                    let merged = HomeMerger.merge(lists, type: .latestMovies, mergedContinueWatching: false, limit: .max)
                    items = Array(merged.prefix(16))
                    hasMore = lists.contains { $0.count >= 16 } || merged.count > items.count
                }

            case .latestShows:
                // Per-library fan-out, not one typed aggregate: IncludeItemTypes=Series,Episode filters before grouping, so episode bursts from a few shows crowd out everything else (device reports 2026-06-11). ParentId-only queries group reliably (Sodalite#12). Round-robin interleave approximates global recency (a grouped entry carries the SERIES' DateCreated, not the new episode's, so it can't sort).
                //
                // Awaited rather than read off `myMediaLibraries`, which the fan-out fills from the
                // same task and therefore cannot have filled yet on the first load of a session:
                // the row took the fallback below every launch and only looked right from the
                // second load on. On Jellyfin 12 the two shapes are not even the same query, they
                // reach different server implementations. With ParentId the server groups per
                // series in SQL and answers one entry per show; without it, the untyped path scans
                // the newest Limit*2 items across every library and groups them in memory, so one
                // bulk import fills the window and the row collapses to the few series inside it.
                let libraries = await homeLibraries(source: source)
                let allShowLibraries = libraries.filter { $0.type == .tvshows }
                let showLibraries = allShowLibraries.filter {
                    !libraryLayout.isHidden($0, fallbackServerID: source.serverID)
                }
                if !allShowLibraries.isEmpty, showLibraries.isEmpty {
                    // Every shows library is hidden; the aggregate below would bring them back.
                    items = []
                } else if showLibraries.isEmpty {
                    // No shows library, or getLibraries failed: fall back to the typed aggregate, imperfect but better than empty.
                    let latest = try await source.libraryService.getLatestMedia(
                        userID: source.userID,
                        parentID: nil,
                        kinds: [.series, .episode],
                        limit: 64
                    )
                    let folded = await foldIntoSeries(latest, source: source)
                    items = Array(folded.prefix(16))
                    hasMore = latest.count >= 64 || folded.count > items.count
                } else {
                    let lists = await latestLists(
                        source: source, libraryIDs: showLibraries.map(\.id), kinds: nil, limit: 16
                    )
                    var merged: [MediaItem] = []
                    let deepest = lists.map(\.count).max() ?? 0
                    for index in 0..<deepest {
                        for list in lists where index < list.count {
                            merged.append(list[index])
                        }
                    }
                    let folded = await foldIntoSeries(merged, source: source)
                    items = Array(folded.prefix(16))
                    hasMore = lists.contains { $0.count >= 16 } || folded.count > items.count
                }

            case .allMovies:
                let query = MediaQuery(
                    kinds: [.movie],
                    sort: [.title],
                    direction: .ascending,
                    page: .first(30),
                    fields: .row
                )
                let response = try await source.libraryService.getItems(userID: source.userID, query: query)
                items = response.items
                hasMore = Self.leftMore(response, requested: query.page.limit)

            case .allSeries:
                let query = MediaQuery(
                    kinds: [.series],
                    sort: [.title],
                    direction: .ascending,
                    page: .first(30),
                    fields: .row
                )
                let response = try await source.libraryService.getItems(userID: source.userID, query: query)
                items = response.items
                hasMore = Self.leftMore(response, requested: query.page.limit)

            case .favorites, .favoriteMovies, .favoriteShows:
                guard source.offersFavorites else { return nil }
                let kinds: [MediaKind] = switch type {
                case .favoriteMovies: [.movie]
                case .favoriteShows: [.series]
                default: [.movie, .series, .boxSet]
                }
                let query = MediaQuery(
                    kinds: kinds,
                    sort: [.title],
                    direction: .ascending,
                    page: .first(30),
                    favoriteOnly: true,
                    fields: .row
                )
                let response = try await source.libraryService.getItems(userID: source.userID, query: query)
                items = response.items
                hasMore = Self.leftMore(response, requested: query.page.limit)

            case .favoriteEpisodes:
                guard source.offersFavorites else { return nil }
                // Series/season/episode sort keeps several favorites of one show adjacent; no
                // foldIntoSeries here, the individual episode is the point of the row.
                let query = MediaQuery(
                    kinds: [.episode],
                    sort: [.seriesTitle, .parentIndex, .index],
                    direction: .ascending,
                    page: .first(30),
                    favoriteOnly: true,
                    fields: .row
                )
                let response = try await source.libraryService.getItems(userID: source.userID, query: query)
                items = response.items
                hasMore = Self.leftMore(response, requested: query.page.limit)

            case .topRatedMovies:
                let query = MediaQuery(
                    kinds: [.movie],
                    sort: [.communityRating],
                    direction: .descending,
                    page: .first(20),
                    fields: .row
                )
                let response = try await source.libraryService.getItems(userID: source.userID, query: query)
                items = response.items
                hasMore = Self.leftMore(response, requested: query.page.limit)

            case .topRatedShows:
                let query = MediaQuery(
                    kinds: [.series],
                    sort: [.communityRating],
                    direction: .descending,
                    page: .first(20),
                    fields: .row
                )
                let response = try await source.libraryService.getItems(userID: source.userID, query: query)
                items = response.items
                hasMore = Self.leftMore(response, requested: query.page.limit)

            case .recentlyAdded:
                let query = MediaQuery(
                    kinds: [.movie, .series],
                    sort: [.dateAdded],
                    direction: .descending,
                    page: .first(20),
                    fields: .row
                )
                let response = try await source.libraryService.getItems(userID: source.userID, query: query)
                items = response.items
                hasMore = Self.leftMore(response, requested: query.page.limit)

            case .recentlyReleasedMovies:
                let response = try await source.libraryService.getItems(
                    userID: source.userID,
                    query: HomeReleaseRowQuery.movies(now: Date(), limit: 20)
                )
                items = HomeReleaseRowQuery.airedOnly(response.items)
                hasMore = Self.leftMore(response, requested: 20)

            case .recentlyReleasedShows:
                // Episodes folded onto their series, so a show that aired last night ranks by that
                // episode rather than by the date the show first started (see HomeReleaseRowQuery).
                let response = try await source.libraryService.getItems(
                    userID: source.userID,
                    query: HomeReleaseRowQuery.episodes(now: Date(), limit: 64)
                )
                let aired = HomeReleaseRowQuery.airedOnly(response.items)
                let folded = await foldIntoSeries(aired, source: source)
                items = Array(folded.prefix(16))
                hasMore = Self.leftMore(response, requested: 64) || folded.count > items.count

            case .collections:
                let query = MediaQuery(
                    kinds: [.boxSet],
                    sort: [.title],
                    direction: .ascending,
                    page: .first(30),
                    fields: .row
                )
                let response = try await source.libraryService.getItems(userID: source.userID, query: query)
                items = response.items
                hasMore = Self.leftMore(response, requested: query.page.limit)

            case .playlists:
                guard source.offersPlaylists else { return nil }
                // Over-fetch: audio playlists are dropped below, and Jellyfin has no server-side
                // filter for them that is reliable across versions (MediaType on a Playlist is a
                // computed property, so `MediaTypes=` cannot be counted on).
                let query = MediaQuery(
                    kinds: [.playlist],
                    sort: [.title],
                    direction: .ascending,
                    page: .first(60),
                    fields: .row
                )
                let response = try await source.libraryService.getItems(userID: source.userID, query: query)
                let video = response.items.filter { !$0.isAudioPlaylist }
                items = Array(video.prefix(30))
                // The page and the total count audio playlists too, which the grid hides, so a full
                // page says more only once the row itself is full.
                hasMore = video.count > items.count || (items.count == 30 && Self.leftMore(response, requested: query.page.limit))

            case .libraryLatest:
                // Per-library Latest scoped by parentID alone. Deliberately NO IncludeItemTypes: it would filter before GroupItems grouping, collapsing an episodes-only library to one tile (Sodalite#12, DrHurt "latest in Series - French only loads 1 item"). ParentId already constrains the library, so the type hint the aggregate rows need (they drop ParentId) is the bug here.
                guard let libraryID = config.libraryID else { return nil }
                if config.libraryType == .boxsets {
                    let query = Self.collectionShelfQuery(libraryID: libraryID)
                    let response = try await source.libraryService.getItems(userID: source.userID, query: query)
                    items = response.items
                    hasMore = Self.leftMore(response, requested: query.page.limit)
                    break
                }
                // Over-fetch + post-fold cap (latestShows rationale): the fold can dedupe a series against its own episodes, shrinking the row below 16.
                let latest = try await latestInLibrary(
                    source: source, libraryID: libraryID, kinds: nil, limit: 24
                )
                let folded = await foldIntoSeries(latest, source: source)
                items = Array(folded.prefix(16))
                hasMore = latest.count >= 24 || folded.count > items.count

            case .serverSection:
                // Only the server that offered it answers, and only while it still lists the section.
                guard let sectionID = config.serverSectionID, config.serverSectionOwner == source.serverID else { return nil }
                let response = try await source.libraryService.serverSectionItems(id: sectionID, limit: 16)
                items = response.items
                // No grid to open: a section is the server's list, not a query Sodalite can repeat.
                hasMore = false

            case .myMedia, .genres, .discoverProviders, .traktWatchlist, .traktLists:
                return nil
            }

            return HomeRowData(
                type: type,
                items: items,
                libraryID: type == .serverSection ? config.serverSectionID : config.libraryID,
                libraryName: type == .serverSection ? config.serverSectionTitle : config.libraryName,
                serverID: source.serverID,
                collectionType: config.collectionType,
                hasMore: hasMore
            )
        }
    }

    /// A full page, or a total past what came back. The page test is the one that holds everywhere:
    /// a server that builds its lists from remote catalogs reports a total that ends at the page it
    /// just sent.
    nonisolated static func leftMore(_ response: Page<MediaItem>, requested: Int?) -> Bool {
        if let requested, response.items.count >= requested { return true }
        // No total from the server leaves the page test alone.
        return (response.total ?? 0) > response.items.count
    }

    /// A collection shelf: the library's own folders in the order the server gives them. No SortBy,
    /// because a server that builds shelves curates that order. Recursive stays on: a box set's
    /// members are linked, not nested, so the scope still answers with the folders alone, and a
    /// non-recursive query is what marks a home-video folder walk to the grid.
    static func collectionShelfQuery(libraryID: String, limit: Int = 30) -> MediaQuery {
        MediaQuery(parent: libraryID, page: .first(limit), fields: .row)
    }

    func loadTagRow(type: HomeRowType) async -> HomeTagRowData? {
        do {
            let tags: [NamedItem]
            // Which source probes each genre: the first one that lists it (Sodalite#85).
            var owners: [String: HomeSource] = [:]
            switch type {
            case .genres:
                let genreScope = HomeGenreScope.stored(scope: homeScope)
                if sources.count > 1 {
                    let deadline = secondaryDeadline
                    var lists: [Int: [NamedItem]?] = [:]
                    await withTaskGroup(of: (Int, [NamedItem]?).self) { group in
                        for (index, source) in sources.enumerated() {
                            let run: @MainActor @Sendable () async -> [NamedItem]? = {
                                try? await source.libraryService.getGenres(userID: source.userID)
                            }
                            let isActive = source.isActive
                            group.addTask {
                                (index, isActive ? await run() : await Deadline.race(deadline) { await run() } ?? nil)
                            }
                        }
                        for await (index, list) in group { lists[index] = list }
                    }
                    guard let activeGenres = lists[0] ?? nil else { return nil }
                    var seen = Set<String>()
                    var union: [NamedItem] = []
                    for (index, source) in sources.enumerated() {
                        let list = index == 0 ? activeGenres : ((lists[index] ?? nil) ?? [])
                        for genre in GenreFilter.homeTiles(list, scope: genreScope) where seen.insert(GenreFilter.identity(genre.name)).inserted {
                            union.append(genre)
                            owners[genre.id] = source
                        }
                    }
                    tags = GenreFilter.capped(union)
                } else {
                    let allGenres = try await libraryService.getGenres(userID: userID)
                    tags = GenreFilter.homeTiles(allGenres, scope: genreScope)
                }
            default:
                return nil
            }

            let probeLimit = GenreTilePick.candidateCount
            let probeFields = GenreTilePick.fields(.row)
            let probes: [(String, [MediaItem])] = await withTaskGroup(
                of: (String, [MediaItem]).self,
                returning: [(String, [MediaItem])].self
            ) { group in
                // Bounded fan-out: at most maxConcurrent backdrop queries at a time, not all ~15-20 up front, so a genre-heavy library doesn't burst the HTTPClient limiter on first load.
                var iter = tags.makeIterator()
                let maxConcurrent = 6

                func enqueue(_ tag: NamedItem) {
                    let owner = owners[tag.id]
                    group.addTask {
                        let query = MediaQuery(
                            kinds: [.movie, .series],
                            sort: [.random],
                            page: .first(probeLimit),
                            genres: [tag.name],
                            fields: probeFields
                        )
                        let service = owner?.libraryService ?? self.libraryService
                        let user = owner?.userID ?? self.userID
                        let items = (try? await service.getItems(userID: user, query: query).items) ?? []
                        return (tag.id, items)
                    }
                }

                for _ in 0..<maxConcurrent {
                    guard let next = iter.next() else { break }
                    enqueue(next)
                }
                var results: [(String, [MediaItem])] = []
                for await result in group {
                    results.append(result)
                    if let next = iter.next() { enqueue(next) }
                }
                return results
            }

            // Build cards on MainActor (image URL construction needs it)
            let picks = GenreTilePick.pick(tags: tags, candidates: Dictionary(uniqueKeysWithValues: probes))
            let ignored = picks.values.filter { $0?.id == nil }.count
            if ignored > 0 {
                LogTap.shared.note("[home] Genres filter not applied by the server for \(ignored) of \(picks.count) genre tiles")
            }
            // Only surface genres that actually have movie/series content; the per-genre probe above
            // comes back empty for those, so drop them instead of rendering dead tiles.
            let cardData: [TagCardData] = tags.compactMap { tag in
                guard let pick = picks[tag.id] else { return nil }
                let backdropURL = pick.flatMap { item in
                    imageService.backdropURL(for: item, maxWidth: ImageWidth.wideCard)
                        ?? imageService.posterURL(for: item, maxWidth: ImageWidth.wideCard)
                }
                return TagCardData(id: tag.id, name: tag.name, backdropURL: backdropURL)
            }

            return HomeTagRowData(type: type, tags: cardData)
        } catch {
            return nil
        }
    }
}

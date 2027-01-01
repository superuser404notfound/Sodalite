import Foundation
import Observation

@Observable
final class DetailViewModel {
    var item: MediaItem
    var isFavorite: Bool
    var isPlayed: Bool
    /// The viewer's own 0 to 10 rating of the top-level item, nil when unrated.
    var rating: Double?
    /// A rating write is in flight, so a detail refetch landing meanwhile must not put the old value back.
    private var isWritingRating = false
    /// Bumped by every favourite / watched write. A detail response that started before the bump
    /// describes the old state and must not overwrite the optimistic value (audit DET-207).
    private var favoriteWrites = 0
    private var playedWrites = 0
    private var positionWrites = 0
    /// Marks on episodes and seasons: counted when one starts and when it is through.
    private var episodeWrites = 0
    private var episodeWritesInFlight = 0
    private var isWritingFavorite = false
    private var queuedFavorite: Bool?
    private var queuedPlayed: Bool?
    private var isWritingPlayed = false
    /// Played overrides keyed by item/episode/season ID; live-updates the watched badge without mutating the immutable MediaItem (same "pass state to the card" pattern as isFocused/isCurrent).
    var playedOverrides: [String: Bool] = [:]
    /// Favorite overrides keyed by episode ID; same reason as playedOverrides, the heart badge has to update without mutating the item.
    var favoriteOverrides: [String: Bool] = [:]
    /// Rating overrides keyed by episode ID, for the same reason; an inner nil is a cleared rating.
    var ratingOverrides: [String: Double?] = [:]
    var seasons: [MediaItem] = [] {
        didSet {
            loadSelectedSeasonExtras()
            rebuildSeasonTabs()
            // The first season's list can land before the seasons do, and only now does its tab
            // know its number.
            Task { [weak self] in await self?.loadSeerrEpisodesForSelection() }
        }
    }
    var episodes: [MediaItem] = []
    /// Cache-miss episode fetch for the selected season in flight; drives the skeleton row instead of a blank ("grey then everything at once" slow-CDN symptom).
    var isLoadingEpisodes = false
    /// Season list still loading (no tabs yet); drives the skeleton season bar + episode row so the structure paints at the snapshot deadline instead of a blank gap on a slow CDN.
    var isLoadingSeasons = false
    var collectionItems: [MediaItem] = []
    /// What a collection's Play and Shuffle queue: its films, with each show standing for its
    /// episodes (Sodalite#266). Empty until the members, and for a show its episodes, have loaded.
    var collectionPlayQueue: [MediaItem] = []
    var currentEpisodeID: String?
    /// Full next-up episode, populated when getNextUp lands; lets the play button render "S1E5 · 12:34" + resume bar before loadEpisodes fills `episodes` (else a flicker on the first focused tile).
    var nextUpEpisode: MediaItem?
    var similarItems: [MediaItem] = []
    /// Extras from the item's clips/extras folders (Sodalite#179). Fetched only when the detail reports a SpecialFeatureCount.
    var specialFeatures: [MediaItem] = []
    /// Every local trailer, for the Trailers & Extras row (Sodalite#195). Fetched only when the detail reports a LocalTrailerCount.
    var localTrailers: [MediaItem] = []
    /// Similar titles the server does NOT have, from Jellyseerr. Empty unless the catalog is connected and visible, the item carries a TMDB id, and something survives the dedupe.
    var catalogSimilar: [SeerrMedia] = []
    /// TMDB, IMDb and RT scores from Jellyseerr for a movie or series; nil until they land or when there is no ratings service.
    var externalRatings: ExternalRatings?
    /// A ratings fetch is out, so the metadata line holds the server's star back. Capped by a deadline so a slow Seerr cannot keep it hidden.
    var isAwaitingExternalRatings = false
    var selectedSeasonID: String? {
        didSet { loadSelectedSeasonExtras() }
    }
    /// The show as Seerr (TMDB) knows it; nil without Seerr, a TMDB id or an answer.
    private(set) var seerrTVDetail: SeerrTVDetail? {
        didSet { rebuildSeasonTabs() }
    }
    /// The TMDB id `seerrTVDetail` was read for. The page's own item can still be the Home snapshot
    /// without provider ids when Seerr answers.
    @ObservationIgnored private var seerrTMDBID: Int?
    /// The show's seasons as Seerr lists them.
    var seerrSeasons: [SeerrSeason] { seerrTVDetail?.seasons ?? [] }
    /// Seerr's episodes per season number, filled when a season is first shown.
    private(set) var seerrEpisodes: [Int: [SeerrEpisode]] = [:]
    @ObservationIgnored private var seerrEpisodesInFlight: Set<Int> = []
    /// A season's own extras, from the `extras` folder inside its folder (Sodalite#243), keyed by season id.
    /// Filled per season on first selection; a failed fetch leaves no entry, so the next selection retries.
    private(set) var seasonExtras: [String: [MediaItem]] = [:]
    @ObservationIgnored private var seasonExtrasInFlight: Set<String> = []
    var isLoading = false
    /// True once full-detail settles (success or failure). isLoading can flip false at the snapshot deadline while the detail roundtrip is still in flight, so views key overview/secondary placeholders on this to reserve space (Sodalite#15).
    var hasFullDetail = false
    /// Carries the id it was fetched for; see `PrefetchedPlaybackInfo`. Every writer below is a place
    /// where the play target moved without the prefetch following it (Sodalite#71).
    var cachedPlaybackInfo: PrefetchedPlaybackInfo?

    /// Server reported at least one local trailer; drives the Trailer button's visibility.
    var hasLocalTrailer: Bool {
        (item.localTrailerCount ?? 0) > 0
    }

    /// The YouTube trailers the page embeds when the server has no local one (Sodalite#195). A local
    /// trailer is usually the same film's trailer, so it wins rather than sitting beside its double.
    /// On tvOS they open in the YouTube app, so they stay hidden where that app is not installed.
    var remoteTrailers: [YouTubeTrailer] {
        guard !hasLocalTrailer, YouTubeTrailerPlayback.isAvailable else { return [] }
        return item.youTubeTrailers
    }

    /// The one the Trailer button plays.
    var remoteTrailer: YouTubeTrailer? { remoteTrailers.first }

    var hasTrailer: Bool { hasLocalTrailer || remoteTrailer != nil }

    /// Whether the Trailers & Extras row has anything to show.
    var hasTrailersOrExtras: Bool {
        !localTrailers.isEmpty || !remoteTrailers.isEmpty || !specialFeatures.isEmpty
    }

    /// Season the tab bar currently has selected; the season synopsis box reads its overview.
    var selectedSeason: MediaItem? {
        selectedSeasonID.flatMap { id in seasons.first(where: { $0.id == id }) }
    }

    /// The season bar: the library's seasons plus those only Seerr knows. Stored, because a
    /// render reads it from half a dozen places.
    private(set) var seasonTabs: [SeasonTabEntry] = []

    private func rebuildSeasonTabs() {
        seasonTabs = SeerrSeasonSchedule.tabs(library: seasons, seerr: seerrSeasons)
    }

    /// The tab on screen, library season or not.
    var selectedSeasonTab: SeasonTabEntry? {
        selectedSeasonID.flatMap { id in seasonTabs.first(where: { $0.id == id }) }
    }

    /// The season number on screen, read off the library season or the Seerr tab.
    private var selectedSeasonNumber: Int? {
        guard let tab = selectedSeasonTab else { return nil }
        return tab.announcedSeasonNumber ?? tab.librarySeason?.indexNumber
    }

    /// Seerr's episodes for the season on screen that the library does not hold, as cards.
    func extraEpisodes(now: Date = Date(), calendar: Calendar = .current) -> [(item: MediaItem, still: URL?)] {
        guard let tab = selectedSeasonTab, let number = selectedSeasonNumber,
              let listed = seerrEpisodes[number] else { return [] }
        // A held season's list is only final once its library episodes are in.
        if !tab.isAnnounced, isLoadingEpisodes { return [] }
        return SeerrSeasonSchedule.extraEpisodes(
            seerr: listed, library: tab.isAnnounced ? [] : episodes,
            isAnnouncedSeason: tab.isAnnounced, now: now, calendar: calendar
        ).map { (SeerrSeasonSchedule.item(for: $0, seasonNumber: number, series: item), SeerrSeasonSchedule.stillURL(for: $0)) }
    }

    /// Extras of the season on screen; empty while they load and for a season without any.
    var selectedSeasonExtras: [MediaItem] {
        selectedSeasonID.flatMap { seasonExtras[$0] } ?? []
    }

    private let itemService: ItemsBackend
    private let libraryService: LibraryBackend?
    private let playbackService: MediaPlaybackBackend?
    /// The rung a play from this page would start on (Sodalite#87), read per prefetch so a network
    /// change between two prefetches is followed.
    private let streamingQuality: @MainActor () -> StreamingQuality
    /// The server's "Preload Video" switch (Sodalite#277), read per warm so a change in Settings
    /// counts from the next page on.
    private let preloadsStreams: @MainActor () -> Bool
    private let vodSegmentDuration: @MainActor () -> Double?
    private let imageService: ArtworkService
    /// nil when Seerr is not connected, or when the caller does not want a catalog row (collections, playlists).
    private let seerrMediaService: SeerrMediaServiceProtocol?
    /// Jellyseerr for the named scores; nil without a connection or with both rating switches off. Separate from
    /// `seerrMediaService` because hiding the Catalog tab removes catalog content, and a score is not catalog content.
    private let ratingsService: SeerrMediaServiceProtocol?
    private let userID: String
    /// Episode the detail was opened from (vs the series tile); loadSeasons lands on its season instead of running next-up logic.
    private let initialEpisode: MediaItem?
    /// In-flight season-prefetch task, cancelled on deinit so a disappearing view doesn't keep self alive.
    private var prefetchTask: Task<Void, Never>?
    /// Separate slot from prefetchTask: when shared, loadSeasons scheduling startSeasonPrefetch right after prefetchPlaybackInfo cancelled the PlaybackInfo fetch immediately, leaving cachedPlaybackInfo nil and the play button paying the full round trip.
    private var playbackInfoPrefetchTask: Task<Void, Never>?

    /// Per-season episode cache; an already-visited (or prefetched) season tab switches in instantly instead of a round trip.
    private var episodesCache: [String: [MediaItem]] = [:]

    /// Per-episode full-detail cache. The list is slim (no MediaStreams/MediaSources), so an episode opened into episode mode fetches full detail once for the TechInfoBox.
    private var episodeDetailCache: [String: MediaItem] = [:]

    isolated deinit {
        prefetchTask?.cancel()
        playbackInfoPrefetchTask?.cancel()
    }

    /// Set by the detail view when Trakt is connected, so watched and rating changes reach Trakt
    /// the moment they are made.
    @ObservationIgnored var trakt: TraktService?

    init(
        item: MediaItem,
        itemService: ItemsBackend,
        imageService: ArtworkService,
        userID: String,
        libraryService: LibraryBackend? = nil,
        playbackService: MediaPlaybackBackend? = nil,
        seerrMediaService: SeerrMediaServiceProtocol? = nil,
        ratingsService: SeerrMediaServiceProtocol? = nil,
        initialEpisode: MediaItem? = nil,
        streamingQuality: @escaping @MainActor () -> StreamingQuality = { .original },
        preloadsStreams: @escaping @MainActor () -> Bool = { true },
        vodSegmentDuration: @escaping @MainActor () -> Double? = { nil }
    ) {
        self.streamingQuality = streamingQuality
        self.preloadsStreams = preloadsStreams
        self.vodSegmentDuration = vodSegmentDuration
        self.item = item
        self.isFavorite = item.userState?.favorite ?? false
        self.isPlayed = item.userState?.played ?? false
        self.rating = item.userState?.rating
        self.itemService = itemService
        self.libraryService = libraryService
        self.playbackService = playbackService
        self.imageService = imageService
        self.seerrMediaService = seerrMediaService
        self.ratingsService = ratingsService
        self.userID = userID
        self.initialEpisode = initialEpisode
    }

    /// First local trailer to play, or nil; fetched on Trailer-button tap so the endpoint is hit on demand.
    func loadTrailer() async -> MediaItem? {
        if let loaded = localTrailers.first { return loaded }
        let trailers = try? await itemService.getLocalTrailers(userID: userID, itemID: item.id)
        return trailers?.first
    }

    func loadFullDetail() async {
        // Episode deep-links arrive with the full episode in hand, enough to paint the first frame, so skip the loading gate and let seasons/cast/similar fade in (the episode path's "grey then everything at once" on slow CDNs). No next-up resolution runs here, so it's safe from the series-path repaint storm.
        isLoading = (initialEpisode == nil)

        let itemID = item.id
        let itemType = item.kind
        let favoriteWritesAtStart = favoriteWrites
        let playedWritesAtStart = playedWrites

        // Avoid `async let`: @MainActor service calls crossing back into this non-isolated @Observable crash the task-local allocator with swift_task_dealloc_specific SIGABRT "freed pointer was not the last allocation". Task{}.value keeps each call on its own allocator while staying parallel.
        let detailTask = Task { try? await itemService.getItemDetail(userID: userID, itemID: itemID) }

        // Series content depends only on the item ID (already in hand), so run it parallel with the detail fetch and the play button's "Fortsetzen + S1E5 · 12:34" subtitle arrives with the rest of the panel.
        let seriesContentTask: Task<Void, Never>? = (itemType == .series) ? Task {
            await loadSeasons()
        } : nil
        let collectionContentTask: Task<Void, Never>? = (itemType == .boxSet) ? Task {
            await loadCollectionItems()
        } : nil
        let playlistContentTask: Task<Void, Never>? = (itemType == .playlist) ? Task {
            await loadPlaylistItems()
        } : nil

        // Similar items sit below the fold; fire without awaiting so they don't gate isLoading flipping false. Row appears progressively when the response lands.
        let snapshotTmdbID = item.tmdbID
        // Seerr's seasons wait only for the detail (for its TMDB id), not for the similar row.
        if itemType == .series {
            Task { [weak self] in
                let detail = await detailTask.value
                await self?.loadSeerrSeasons(tmdbID: detail?.tmdbID ?? snapshotTmdbID)
            }
        }
        Task { [weak self] in
            guard let self else { return }
            // With "external content in suggestions" on, the server mixes guide programs and channel trailers
            // into this list; neither is a library item, so the tap lands on a page whose Play fails with 400.
            let similar = try? await itemService.getSimilarItems(itemID: itemID, userID: userID, limit: 20)
            let libraryItems = Array((similar?.items ?? []).filter { $0.kind != .unknown }.prefix(12))
            if similar != nil {
                await MainActor.run { self.similarItems = libraryItems }
            }
            // The catalog half waits for the detail fetch: the snapshot a Home row navigated with often
            // carries no ProviderIds, and the TMDB id is read off the fetched detail rather than off
            // self.item so it cannot race the outer assignment.
            let detail = await detailTask.value
            await self.loadCatalogSimilar(
                tmdbID: detail?.tmdbID ?? snapshotTmdbID,
                itemType: itemType,
                excluding: libraryItems
            )
        }

        if let mediaType = Self.seerrMediaType(for: itemType), ratingsService != nil {
            isAwaitingExternalRatings = true
            Task { [weak self] in
                // Same reason as the catalog row: the TMDB id comes off the fetched detail.
                let detail = await detailTask.value
                await self?.loadExternalRatings(tmdbID: detail?.tmdbID ?? snapshotTmdbID, mediaType: mediaType)
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                self?.isAwaitingExternalRatings = false
            }
        }

        // Snapshot-paint deadline (500ms): if the fetches haven't settled, flip isLoading=false and paint from the navigating-row MediaItem snapshot. Fast servers complete first and keep the quiet single-render path; slow CDN libraries (10+ s, Sodalite#12) stop showing the 30 s spinner and fade content in as fetches settle. Tradeoff: a brief field-fill repaint vs the hard wall (Sodalite#15).
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, self.isLoading else { return }
            self.isLoading = false
        }

        if let detail = await detailTask.value {
            item = detail
            applyFetchedUserState(detail, favoriteWrites: favoriteWritesAtStart, playedWrites: playedWritesAtStart)
            if (detail.localTrailerCount ?? 0) > 0 {
                loadLocalTrailers(for: itemID)
            }
            if (detail.specialFeatureCount ?? 0) > 0 {
                loadSpecialFeatures(for: itemID)
            }
        }
        // Settled either way: on failure nothing more arrives, so placeholders must stop reserving space.
        hasFullDetail = true

        if itemType != .series && itemType != .boxSet && itemType != .playlist {
            prefetchPlaybackInfo(for: itemID, resumingAt: item.userState?.position)
        }

        // Wait on the parallel chains so isLoading flips false once every section has data (no-op if the deadline above already flipped it).
        await seriesContentTask?.value
        await collectionContentTask?.value
        await playlistContentTask?.value

        isLoading = false
    }

    /// Same shape as the extras, which the trailers share a row with.
    private func loadLocalTrailers(for itemID: String) {
        Task { [weak self] in
            guard let self else { return }
            guard let trailers = try? await itemService.getLocalTrailers(userID: userID, itemID: itemID) else { return }
            await MainActor.run { if self.localTrailers != trailers { self.localTrailers = trailers } }
        }
    }

    /// Below the fold like the similar row, so it lands progressively instead of gating isLoading.
    private func loadSpecialFeatures(for itemID: String) {
        Task { [weak self] in
            guard let self else { return }
            guard let extras = try? await itemService.getSpecialFeatures(userID: userID, itemID: itemID) else { return }
            await MainActor.run { if self.specialFeatures != extras { self.specialFeatures = extras } }
        }
    }

    /// Runs on every change of the selection or the season list, because either can land first: an
    /// episode deep link selects its season before getSeasons has said whether it has extras.
    private func loadSelectedSeasonExtras() {
        guard let season = selectedSeason, (season.specialFeatureCount ?? 0) > 0,
              seasonExtras[season.id] == nil, !seasonExtrasInFlight.contains(season.id) else { return }
        let seasonID = season.id
        seasonExtrasInFlight.insert(seasonID)
        Task { [weak self] in
            guard let self else { return }
            let extras = try? await itemService.getSpecialFeatures(userID: userID, itemID: seasonID)
            seasonExtrasInFlight.remove(seasonID)
            if let extras { seasonExtras[seasonID] = extras }
        }
    }

    /// TMDB score from the title's Seerr detail, RT and IMDb from the ratings endpoint, both best-effort.
    private func loadExternalRatings(tmdbID: Int?, mediaType: SeerrMediaType) async {
        defer { isAwaitingExternalRatings = false }
        guard let ratingsService, let tmdbID else { return }
        let voteTask = Task { () -> Double? in
            switch mediaType {
            case .movie: try? await ratingsService.movieDetail(tmdbID: tmdbID).voteAverage
            case .tv: try? await ratingsService.tvDetail(tmdbID: tmdbID).voteAverage
            case .person, .unknown: nil
            }
        }
        let ratingsTask = Task { try? await ratingsService.ratings(mediaType: mediaType, tmdbID: tmdbID) }
        let vote = await voteTask.value
        let ratings = await ratingsTask.value
        let result = ExternalRatings(
            tmdb: vote,
            imdb: ratings?.imdb?.criticsScore,
            rottenTomatoes: ratings?.rt?.criticsScore
        )
        if result != ExternalRatings() { externalRatings = result }
    }

    /// Catalog counterpart of the similar row: what Jellyseerr suggests and the server does not have.
    /// Recommendations first with a fallback to similar, the same order and reasoning as CatalogDetailView.
    /// Inert without a Seerr service (not connected, or the caller hid the catalog), without a TMDB id,
    /// and for anything that is not a movie or a series.
    private func loadCatalogSimilar(tmdbID: Int?, itemType: MediaKind, excluding libraryItems: [MediaItem]) async {
        guard let seerrMediaService,
              let tmdbID,
              let mediaType = Self.seerrMediaType(for: itemType) else { return }

        let candidates = await SeerrLibraryDedupe.suggestions(
            service: seerrMediaService, mediaType: mediaType, tmdbID: tmdbID)
        // Second net against the library row right above it: Jellyseerr's own sync can be stale or
        // unconfigured, and the same title in both rows is the thing this split was meant to end.
        let result = SeerrLibraryDedupe.removing(candidates, matching: libraryItems)
        await MainActor.run { self.catalogSimilar = result }
    }

    /// Seerr's season list, then the episodes of the season on screen. Inert without the catalog
    /// service (not connected, or the Catalog tab hidden as a parental measure) or a TMDB id.
    private func loadSeerrSeasons(tmdbID: Int?) async {
        guard let seerrMediaService, let tmdbID,
              let detail = try? await seerrMediaService.tvDetail(tmdbID: tmdbID) else { return }
        await MainActor.run {
            seerrTMDBID = tmdbID
            seerrTVDetail = detail
        }
        await loadSeerrEpisodesForSelection()
    }

    /// After a request: Seerr's season states moved, the seasons and episodes did not.
    func refreshSeerrDetail() async {
        guard let seerrMediaService, let tmdbID = seerrTMDBID,
              let detail = try? await seerrMediaService.tvDetail(tmdbID: tmdbID) else { return }
        await MainActor.run { seerrTVDetail = detail }
    }

    /// A season's request state for the request panel. Seerr's "available" for a season the
    /// library holds none of is stale (the files are gone), so it reads as deleted and can be asked
    /// for again, the same reconcile the catalog page makes.
    func seerrSeasonStatus(_ seasonNumber: Int) -> SeerrMediaStatus? {
        SeerrSeasonSchedule.requestStatus(
            seerr: SeerrSeasonStatusResolver.status(seasonNumber: seasonNumber, mediaInfo: seerrTVDetail?.mediaInfo),
            libraryHoldsSeason: seasons.contains(where: { $0.indexNumber == seasonNumber })
        )
    }

    /// The seasons a request can name: Seerr's, without specials.
    var requestableSeerrSeasons: [SeerrSeason] { seerrSeasons.filter { $0.seasonNumber > 0 } }

    /// Fetches Seerr's episodes for the season on screen once; a failure leaves no entry, so the
    /// next selection asks again.
    func loadSeerrEpisodesForSelection() async {
        guard let seerrMediaService, let tmdbID = seerrTMDBID, !seerrSeasons.isEmpty,
              let number = selectedSeasonNumber,
              seerrSeasons.contains(where: { $0.seasonNumber == number }),
              seerrEpisodes[number] == nil, !seerrEpisodesInFlight.contains(number) else { return }
        seerrEpisodesInFlight.insert(number)
        let season = try? await seerrMediaService.tvSeasonDetail(tmdbID: tmdbID, seasonNumber: number)
        await MainActor.run {
            seerrEpisodesInFlight.remove(number)
            if let season { seerrEpisodes[number] = season.episodes ?? [] }
            // A Seerr-only season shows its skeleton until this answer, whoever asked for it.
            if isAnnouncedSeasonSelected, selectedSeasonNumber == number { isLoadingEpisodes = false }
        }
    }

    /// A tab of the season bar was picked. A library season loads from the server, one only Seerr
    /// knows from Seerr.
    func selectSeasonTab(_ tab: SeasonTabEntry) async {
        if let season = tab.librarySeason {
            await loadEpisodes(seasonID: season.id)
            return
        }
        if !isAnnouncedSeasonSelected, !episodes.isEmpty { playFallbackEpisodes = episodes }
        selectedSeasonID = tab.id
        episodes = []
        isLoadingEpisodes = seerrEpisodes[tab.announcedSeasonNumber ?? -1] == nil
        await loadSeerrEpisodesForSelection()
        // A fetch of this season already in flight clears the skeleton when it lands.
        if selectedSeasonID == tab.id, let number = tab.announcedSeasonNumber,
           !seerrEpisodesInFlight.contains(number) {
            isLoadingEpisodes = false
        }
    }

    /// The library episodes Play falls back on while a Seerr-only season is on screen, so the
    /// button keeps a target instead of spinning.
    private(set) var playFallbackEpisodes: [MediaItem] = []

    /// The episodes Play may pick from: the season on screen, or the last library season shown.
    var playableEpisodes: [MediaItem] {
        isAnnouncedSeasonSelected ? playFallbackEpisodes : episodes
    }

    /// True while the tab on screen is a season the library does not hold.
    var isAnnouncedSeasonSelected: Bool { selectedSeasonTab?.isAnnounced == true }

    private static func seerrMediaType(for type: MediaKind) -> SeerrMediaType? {
        switch type {
        case .movie: .movie
        case .series: .tv
        default: nil
        }
    }

    func loadSeasons() async {
        guard item.kind == .series else { return }

        // Skeleton the season bar while getSeasons is in flight (the view shows the real section whenever seasons is non-empty, so the flip can't leave a skeleton over real content).
        isLoadingSeasons = true
        defer { isLoadingSeasons = false }

        // Three fetches keyed off the series ID: getSeasons (tabs), getNextUp (resume target), loadEpisodes (needs a season ID, which next-up supplies, so wait only on next-up, not on getSeasons).
        let seasonsTask = Task { try? await itemService.getSeasons(seriesID: item.id, userID: userID) }

        // Opened from a specific episode: land on its season and select it, skipping next-up selection. The view sets selectedEpisode = initialEpisode.
        // A card that names its season by number only (Silo) waits for the season list to find it.
        var initialSeasonID = initialEpisode?.seasonId
        if let initialEpisode, initialSeasonID == nil, initialEpisode.parentIndexNumber != nil,
           let seasonsResponse = await seasonsTask.value {
            seasons = seasonsResponse.items
            initialSeasonID = EpisodeSuccession.seasonID(of: initialEpisode, in: seasons)
        }
        if let initialEpisode, let seasonID = initialSeasonID {
            selectedSeasonID = seasonID
            await loadEpisodes(seasonID: seasonID)
            currentEpisodeID = initialEpisode.id
            let landed = episodes.first { $0.id == initialEpisode.id } ?? initialEpisode
            prefetchPlaybackInfo(for: landed.id, resumingAt: landed.userState?.position)
            if let seasonsResponse = await seasonsTask.value {
                seasons = seasonsResponse.items
            }
            startSeasonPrefetch()
            return
        }

        // Next Up and the episode played last, side by side; SeriesLanding picks between them.
        let landingTask: Task<MediaItem?, Never>? = libraryService.map { libService in
            let seriesID = item.id
            let userID = userID
            return Task { @MainActor [weak self] in
                async let nextUp = try? await libService.getNextUp(userID: userID, seriesID: seriesID, limit: 1)
                async let lastPlayed = try? await libService.lastPlayedEpisode(userID: userID, seriesID: seriesID)
                let (next, last) = await (nextUp?.items.first, lastPlayed ?? nil)
                guard let self else { return next }
                return await self.landingEpisode(nextUp: next, lastPlayed: last, seasonsTask: seasonsTask)
            }
        }

        // On landing resolve: publish nextUpEpisode + fire loadEpisodes for its season parallel to the still-pending getSeasons, else the round-trips serialise into the critical path.
        let earlyEpisodesTask: Task<Void, Never>? = landingTask.map { task in
            Task { @MainActor [weak self] in
                guard let self,
                      let nextEp = await task.value else { return }
                LogTap.shared.note("[EpisodeRow] landing \(nextEp.id)")
                self.nextUpEpisode = nextEp
                // A season the viewer already picked while Next Up was out stays (audit DET-204).
                // Play still targets Next Up either way, so its id and PlaybackInfo are set regardless.
                var landingSeasonID = nextEp.seasonId
                if landingSeasonID == nil, nextEp.parentIndexNumber != nil,
                   let response = await seasonsTask.value {
                    landingSeasonID = EpisodeSuccession.seasonID(of: nextEp, in: response.items)
                }
                if let seasonID = landingSeasonID, self.selectedSeasonID == nil {
                    self.selectedSeasonID = seasonID
                    await self.loadEpisodes(seasonID: seasonID)
                }
                if landingSeasonID != nil {
                    self.currentEpisodeID = nextEp.id
                    self.prefetchPlaybackInfo(for: nextEp.id, resumingAt: nextEp.userState?.position)
                }
            }
        }

        // getSeasons is the slowest of the three (full metadata per season image tag).
        let seasonsResponse = await seasonsTask.value
        if let seasonsResponse {
            seasons = seasonsResponse.items
        }

        // Let the early-episodes task settle before the no-next-up fallback.
        await earlyEpisodesTask?.value

        // Fallback: no next-up means no watch history. Land on season 1 with episodes loaded so there's something to focus into.
        if nextUpEpisode == nil, episodes.isEmpty,
           let firstSeasonID = seasons.first?.id {
            selectedSeasonID = firstSeasonID
            await loadEpisodes(seasonID: firstSeasonID)
            if let firstEp = episodes.first {
                prefetchPlaybackInfo(for: firstEp.id, resumingAt: firstEp.userState?.position)
            }
        }

        startSeasonPrefetch()
    }

    /// Re-fetch seasons after a deletion. Unlike loadSeasons(), skips next-up/initial-episode selection: keeps the surviving selected season (else first remaining). Drops the whole episode cache (deleted seasons leave stale entries).
    func refreshSeasons() async {
        guard item.kind == .series else { return }

        episodesCache.removeAll()

        guard let response = try? await itemService.getSeasons(seriesID: item.id, userID: userID) else {
            return
        }
        seasons = response.items
        let survivingSeasonIDs = Set(seasons.map(\.id))

        // The season Next Up was pointing at is gone: without this, Play kept the deleted episode
        // as its target (prefetched PlaybackInfo included) and launched a file the server just
        // removed (Audit 2026-09-25 BROWSE-7).
        if let nextUpSeasonID = nextUpEpisode?.seasonId, !survivingSeasonIDs.contains(nextUpSeasonID) {
            if currentEpisodeID == nextUpEpisode?.id { currentEpisodeID = nil }
            if cachedPlaybackInfo?.itemID == nextUpEpisode?.id { cachedPlaybackInfo = nil }
            nextUpEpisode = nil
        }

        // Keep the selected season if it survived, else the first remaining.
        let survivingSelection = selectedSeasonID.flatMap { id in
            seasons.first(where: { $0.id == id })?.id
        }
        if let seasonID = survivingSelection ?? seasons.first?.id {
            await loadEpisodes(seasonID: seasonID)
        } else {
            // Every season was deleted: nothing left to show.
            selectedSeasonID = nil
            episodes = []
        }
    }

    /// Re-fetch the resume position after playback so the Play button shows where the user stopped, not the launch spot (issue #24). Driven by .playbackProgressDidChange (posted once Jellyfin confirms PlaybackStopped). Lighter than loadFullDetail(): never touches isLoading so returning from the player doesn't reflash the spinner.
    func refreshResumePosition() async {
        // All observed-state assignments hop onto MainActor explicitly: with isLoading untouched (by design) the @Observable mutation is the only re-render trigger, and a continuation after a @MainActor service await resumes off-main on this non-isolated class, where an @Observable mutation doesn't reliably invalidate the view (issue #24 follow-up: model updated but Play-button timestamp stayed stale). loadFullDetail() escapes this only because it also flips isLoading.
        switch item.kind {
        case .series:
            // Series Play resumes the next-up/current EPISODE, so position lives on the episode's user state. Refresh next-up + the on-screen season + drop the episode detail cache so an open panel re-enriches fresh.
            async let nextUpPage = try? await libraryService?.getNextUp(userID: userID, seriesID: item.id, limit: 1)
            async let lastPlayedEpisode = try? await libraryService?.lastPlayedEpisode(userID: userID, seriesID: item.id)
            let (nextUpItem, lastPlayed) = await (nextUpPage?.items.first, lastPlayedEpisode ?? nil)
            let landing = await landingEpisode(nextUp: nextUpItem, lastPlayed: lastPlayed, seasonsTask: nil)
            let seasonEpisodes: (seasonID: String, items: [MediaItem])?
            if let seasonID = selectedSeasonID, !isAnnouncedSeasonSelected,
               let response = try? await itemService.getEpisodes(seriesID: item.id, seasonID: seasonID, userID: userID) {
                seasonEpisodes = (seasonID, response.items)
            } else {
                seasonEpisodes = nil
            }
            await MainActor.run {
                episodeDetailCache.removeAll()
                if let next = landing {
                    nextUpEpisode = next
                    currentEpisodeID = next.id
                }
                if let seasonEpisodes {
                    episodesCache[seasonEpisodes.seasonID] = seasonEpisodes.items
                    // The viewer may have picked another season while the two requests ran (audit DET-203).
                    if selectedSeasonID == seasonEpisodes.seasonID {
                        episodes = seasonEpisodes.items
                    }
                }
            }
        default:
            let favoriteWritesAtStart = favoriteWrites
            let playedWritesAtStart = playedWrites
            if let detail = try? await itemService.getItemDetail(userID: userID, itemID: item.id) {
                await MainActor.run {
                    item = detail
                    applyFetchedUserState(detail, favoriteWrites: favoriteWritesAtStart, playedWrites: playedWritesAtStart)
                }
            }
        }
    }

    /// The open page reading itself again (`PageRefresh`): everything that can change on the server
    /// while someone looks at it, without a spinner and without moving what is selected.
    ///
    /// A mark, a favourite or a playback stop that lands while the answers are on their way is newer
    /// than they are, so those answers are dropped; the next round has it.
    @MainActor
    func refreshInPlace() async {
        guard hasFullDetail else { return }
        let writes = stateWrites
        let detail = try? await itemService.getItemDetail(userID: userID, itemID: item.id)
        guard writes == stateWrites else { return }
        if let detail {
            if detail != item { item = detail }
            applyFetchedUserState(detail, favoriteWrites: favoriteWrites, playedWrites: playedWrites)
            if (detail.localTrailerCount ?? 0) > 0 || !localTrailers.isEmpty { loadLocalTrailers(for: detail.id) }
            if (detail.specialFeatureCount ?? 0) > 0 || !specialFeatures.isEmpty { loadSpecialFeatures(for: detail.id) }
        }
        switch item.kind {
        case .series: await refreshSeriesInPlace()
        case .boxSet: await loadCollectionItems(inPlace: true)
        case .playlist: await loadPlaylistItems()
        default: break
        }
    }

    /// Everything a write of ours or a playback stop changes on this page.
    private var stateWrites: [Int] { [favoriteWrites, playedWrites, positionWrites, episodeWrites] }

    private func beginEpisodeWrite() {
        episodeWrites += 1
        episodeWritesInFlight += 1
    }

    private func endEpisodeWrite() {
        episodeWrites += 1
        episodeWritesInFlight -= 1
    }

    /// The server has answered after every mark was through, so its state counts again. A mark left
    /// standing would hide what another device did since.
    private func dropSettledMarks(_ ids: [String]) {
        guard episodeWritesInFlight == 0 else { return }
        for id in ids {
            playedOverrides[id] = nil
            favoriteOverrides[id] = nil
            ratingOverrides[id] = nil
        }
    }

    @MainActor
    private func refreshSeriesInPlace() async {
        let writes = stateWrites
        let seriesID = item.id
        let seasonID = isAnnouncedSeasonSelected ? nil : selectedSeasonID
        // Tasks, not `async let`, for the reason loadFullDetail gives.
        let seasonsTask = Task { try? await itemService.getSeasons(seriesID: seriesID, userID: userID).items }
        let episodesTask = Task { () -> [MediaItem]? in
            guard let seasonID else { return nil }
            return try? await itemService.getEpisodes(seriesID: seriesID, seasonID: seasonID, userID: userID).items
        }
        let nextUpTask = Task { try? await libraryService?.getNextUp(userID: userID, seriesID: seriesID, limit: 1).items.first }
        let lastPlayedTask = Task { try? await libraryService?.lastPlayedEpisode(userID: userID, seriesID: seriesID) }
        let freshSeasons = await seasonsTask.value
        let freshEpisodes = await episodesTask.value
        let nextUp = await nextUpTask.value ?? nil
        let lastPlayed = await lastPlayedTask.value ?? nil
        let landing = await landingEpisode(nextUp: nextUp, lastPlayed: lastPlayed, seasonsTask: nil)
        guard writes == stateWrites else { return }

        if let freshSeasons, freshSeasons != seasons {
            // The season on screen is gone: the deletion path knows where to land instead.
            if let selectedSeasonID, !isAnnouncedSeasonSelected, !freshSeasons.contains(where: { $0.id == selectedSeasonID }) {
                await refreshSeasons()
                return
            }
            // Only a season the server changed is read again when picked; the rest stay warm.
            for season in freshSeasons where season != seasons.first(where: { $0.id == season.id }) {
                episodesCache[season.id] = nil
            }
            seasons = freshSeasons
            startSeasonPrefetch()
        }
        if let freshSeasons { dropSettledMarks(freshSeasons.map(\.id)) }
        if let seasonID, let freshEpisodes {
            dropSettledMarks(freshEpisodes.map(\.id))
            episodesCache[seasonID] = freshEpisodes
            let known = Dictionary(freshEpisodes.map { ($0.id, $0.userState) }, uniquingKeysWith: { first, _ in first })
            episodeDetailCache = episodeDetailCache.filter { id, cached in known[id].map { $0 == cached.userState } ?? true }
            if selectedSeasonID == seasonID, episodes != freshEpisodes { episodes = freshEpisodes }
        }
        // Play moves on only when it stood on Next Up: a page opened on one episode stays on it.
        if let landing, currentEpisodeID == nil || currentEpisodeID == nextUpEpisode?.id {
            if nextUpEpisode != landing { nextUpEpisode = landing }
            currentEpisodeID = landing.id
        }
        await refreshSeerrDetail()
    }

    /// After a metadata edit: takes the server's new values while the page keeps standing.
    func reloadAfterMetadataEdit() async {
        guard let detail = try? await itemService.getItemDetail(userID: userID, itemID: item.id) else { return }
        await MainActor.run { item = detail }
    }

    /// The episode as the server has it after a metadata edit, with the season's list read again
    /// so its row shows the new title too. nil when the read failed.
    func reloadEpisodeAfterMetadataEdit(_ episode: MediaItem) async -> MediaItem? {
        let detail = try? await itemService.getItemDetail(userID: userID, itemID: episode.id)
        var list: Page<MediaItem>?
        let seasonID = EpisodeSuccession.seasonID(of: episode, in: seasons)
        if let seasonID {
            list = try? await itemService.getEpisodes(seriesID: item.id, seasonID: seasonID, userID: userID)
        }
        await MainActor.run {
            episodeDetailCache[episode.id] = detail
            if let seasonID, let list {
                episodesCache[seasonID] = list.items
                if selectedSeasonID == seasonID { episodes = list.items }
            }
        }
        return detail
    }

    /// Takes favourite, watched and rating from a fetched detail unless a write of ours overtook the
    /// request. Fresh watched data also retires the mark this page made on the item itself.
    private func applyFetchedUserState(_ detail: MediaItem, favoriteWrites favoriteStamp: Int, playedWrites playedStamp: Int) {
        if !isWritingFavorite, favoriteStamp == favoriteWrites {
            isFavorite = detail.userState?.favorite ?? false
        }
        if !isWritingPlayed, playedStamp == playedWrites {
            isPlayed = detail.userState?.played ?? false
            playedOverrides[detail.id] = nil
        }
        if !isWritingRating { rating = detail.userState?.rating }
    }

    /// Where the page lands (`SeriesLanding`). The successor of a finished episode can sit in the next
    /// season, which needs the season list; on the first load that is still in flight, so it is
    /// awaited only then.
    @MainActor
    private func landingEpisode(
        nextUp: MediaItem?, lastPlayed: MediaItem?,
        seasonsTask: Task<Page<MediaItem>?, Never>?
    ) async -> MediaItem? {
        await SeriesLanding.target(nextUp: nextUp, lastPlayed: lastPlayed) { finished in
            if self.seasons.isEmpty, let response = await seasonsTask?.value {
                self.seasons = response.items
            }
            // An announced episode the TVDB plugin lists has no file to play.
            guard let next = await self.successor(of: finished), !next.isVirtual else { return nil }
            return next
        }
    }

    /// The episode after `episode` in disc order, crossing into the next season (Sodalite#230). Reads
    /// the season lists the page already holds and fetches only a list it has never loaded.
    func successor(of episode: MediaItem) async -> MediaItem? {
        guard let seasonID = EpisodeSuccession.seasonID(of: episode, in: seasons),
              EpisodeSuccession.canAdvance(from: episode) else { return nil }
        // A season list that failed to load says nothing about the season being over.
        guard let list = await seasonEpisodes(seasonID: seasonID) else { return nil }
        if let next = EpisodeSuccession.next(after: episode, in: list) { return next }
        guard let nextSeason = EpisodeSuccession.season(after: seasonID, in: seasons),
              let list = await seasonEpisodes(seasonID: nextSeason.id) else { return nil }
        return EpisodeSuccession.first(in: list)
    }

    private func seasonEpisodes(seasonID: String) async -> [MediaItem]? {
        if let cached = episodesCache[seasonID] { return cached }
        return try? await itemService.getEpisodes(seriesID: item.id, seasonID: seasonID, userID: userID).items
    }

    /// Patch in-memory resume position for `itemID` straight from the playback-stop payload (issue #24). Deterministic counterpart to refreshResumePosition(): patches the resume position on every in-memory copy rather than racing the server commit / ETag cache (re-fetch left the movie button stale ~10% and the episode button stale every time). Patches all holders (movie, next-up/current episode, loaded list, cached). @MainActor + synchronous so the @Observable mutation reliably re-renders.
    @MainActor
    func applyPlaybackPosition(itemID: String, position: Duration) {
        positionWrites += 1
        func patch(_ candidate: inout MediaItem) {
            guard candidate.id == itemID else { return }
            candidate.setResumePosition(position)
        }
        patch(&item)
        if item.id == itemID { isPlayed = item.userState?.played ?? isPlayed }
        // Playback writes the real state, so a mark made on this page no longer describes it
        // (audit DET-206).
        playedOverrides[itemID] = nil
        if var next = nextUpEpisode { patch(&next); nextUpEpisode = next }
        for index in episodes.indices { patch(&episodes[index]) }
        for index in collectionItems.indices { patch(&collectionItems[index]) }
        for index in collectionPlayQueue.indices { patch(&collectionPlayQueue[index]) }
        // Sodalite#295. `rereadExtra` then brings what the server made of the stop.
        for index in localTrailers.indices { patch(&localTrailers[index]) }
        for index in specialFeatures.indices { patch(&specialFeatures[index]) }
        for (key, var list) in seasonExtras {
            for index in list.indices { patch(&list[index]) }
            seasonExtras[key] = list
        }
        for (key, var list) in episodesCache {
            for index in list.indices { patch(&list[index]) }
            episodesCache[key] = list
        }
        if var cached = episodeDetailCache[itemID] {
            patch(&cached)
            episodeDetailCache[itemID] = cached
        }
    }

    /// A playback stop for `itemID` arrived (`.playbackProgressDidChange`): patch from the payload,
    /// reconcile with the server, patch again so a stale cached refetch cannot put the old position
    /// back (issue #24). Every detail page goes through this (audit DET-R204). `beforeRefresh` is
    /// the series page's advance past a finished episode; `patchView` re-applies the position to
    /// copies the page holds itself.
    @MainActor
    func handlePlaybackStop<T>(
        itemID: String?, position: Duration?, seriesID: String? = nil,
        patchView: () -> Void = {},
        beforeRefresh: () async -> T
    ) async -> T {
        // A stop for another show says nothing about this page.
        if let seriesID, item.kind == .series, seriesID != item.id {
            return await beforeRefresh()
        }
        func patch() {
            if let itemID, let position { applyPlaybackPosition(itemID: itemID, position: position) }
            patchView()
        }
        patch()
        let result = await beforeRefresh()
        await refreshResumePosition()
        patch()
        if let itemID { await rereadExtra(itemID) }
        return result
    }

    /// Takes a trailer or extra from the server again after its playback stopped (Sodalite#295). Most run
    /// under five minutes, and Jellyfin keeps no position for those but marks them watched, so the patch
    /// alone left a progress bar the server knows nothing of. A failed read keeps the patch.
    @MainActor
    private func rereadExtra(_ itemID: String) async {
        func has(_ list: [MediaItem]) -> Bool { list.contains { $0.id == itemID } }
        func take(_ fetched: [MediaItem]?, into list: inout [MediaItem]) {
            guard let fresh = fetched?.first(where: { $0.id == itemID }),
                  let index = list.firstIndex(where: { $0.id == itemID }) else { return }
            list[index] = fresh
        }
        if has(localTrailers) {
            let fetched = try? await itemService.getLocalTrailers(userID: userID, itemID: item.id)
            take(fetched, into: &localTrailers)
        }
        if has(specialFeatures) {
            let fetched = try? await itemService.getSpecialFeatures(userID: userID, itemID: item.id)
            take(fetched, into: &specialFeatures)
        }
        for seasonID in seasonExtras.filter({ has($0.value) }).map(\.key) {
            let fetched = try? await itemService.getSpecialFeatures(userID: userID, itemID: seasonID)
            take(fetched, into: &seasonExtras[seasonID, default: []])
        }
    }

    @MainActor
    func handlePlaybackStop(itemID: String?, position: Duration?, seriesID: String? = nil) async {
        await handlePlaybackStop(itemID: itemID, position: position, seriesID: seriesID, beforeRefresh: {})
    }

    /// A *arr upgrade rewrote the file behind an episode: Jellyfin ids items by path, so the library holds
    /// a NEW item and the id sitting in these lists is a corpse that fails playback again on the next tap.
    /// Swap it in place across the same holders `applyPlaybackPosition` patches; the player already has the
    /// authoritative replacement, so this needs no re-fetch.
    @MainActor
    func applyItemReplacement(staleID: String, newItem: MediaItem) {
        func swap(_ candidate: inout MediaItem) {
            guard candidate.id == staleID else { return }
            candidate = newItem
        }
        swap(&item)
        if var next = nextUpEpisode { swap(&next); nextUpEpisode = next }
        for index in episodes.indices { swap(&episodes[index]) }
        for index in collectionItems.indices { swap(&collectionItems[index]) }
        for index in collectionPlayQueue.indices { swap(&collectionPlayQueue[index]) }
        for (key, var list) in episodesCache {
            for index in list.indices { swap(&list[index]) }
            episodesCache[key] = list
        }
        // Overrides and the enriched copy described the file that is gone; the replacement carries its own
        // server-side state.
        episodeDetailCache[staleID] = nil
        playedOverrides[staleID] = nil
        favoriteOverrides[staleID] = nil
        ratingOverrides[staleID] = nil
        if currentEpisodeID == staleID { currentEpisodeID = newItem.id }
        // The replacement is a different file, so the response fetched for the id that died describes
        // neither it nor its successor.
        if cachedPlaybackInfo?.itemID == staleID { cachedPlaybackInfo = nil }
    }

    func loadEpisodes(seasonID: String) async {
        selectedSeasonID = seasonID
        Task { [weak self] in await self?.loadSeerrEpisodesForSelection() }

        if let cached = episodesCache[seasonID] {
            episodes = cached
            isLoadingEpisodes = false
            // Keep warming, re-anchored on the season now on screen.
            startSeasonPrefetch()
            return
        }

        // Cache miss the user is waiting on: cancel the background prefetch first so it isn't holding HTTPClient slots this foreground fetch needs (the "switching to season 2 takes forever" regression).
        prefetchTask?.cancel()

        // Drop the prior season's list and show skeletons so the wrong season's episodes don't sit under the newly selected tab.
        episodes = []
        isLoadingEpisodes = true

        do {
            let response = try await itemService.getEpisodes(seriesID: item.id, seasonID: seasonID, userID: userID)
            episodesCache[seasonID] = response.items
            // A newer selection may have superseded this in-flight fetch (fast tab-mashing): keep the cache entry but don't clobber the on-screen season, and let the superseding call own the prefetch restart.
            guard selectedSeasonID == seasonID else { return }
            episodes = response.items
            isLoadingEpisodes = false
        } catch {
            guard selectedSeasonID == seasonID else { return }
            isLoadingEpisodes = false
        }

        // Foreground done: resume warming the remaining seasons, nearest first.
        startSeasonPrefetch()
    }

    /// (Re)start the background season prefetch, cancelling any prior run; called after the foreground season settles so prefetch trails the user instead of hogging the request budget.
    private func startSeasonPrefetch() {
        guard item.kind == .series, seasons.count > 1 else { return }
        prefetchTask?.cancel()
        prefetchTask = Task { [weak self] in await self?.prefetchRemainingSeasons() }
    }

    /// Warm the per-season episode cache for unopened seasons. Two properties learned from the regression where blanket prefetch starved the user-driven switch on slow CDNs:
    /// 1. Nearest-first: warm by distance from the on-screen season so the likely next pick is ready first.
    /// 2. Sequential + cancellable: one in-flight request leaves the HTTPClient budget free, and a cancel lands after at most one request, not a whole fan-out.
    func prefetchRemainingSeasons() async {
        guard item.kind == .series else { return }

        // Yield the network to the foreground first-paint fetch first.
        try? await Task.sleep(for: .milliseconds(300))
        if Task.isCancelled { return }

        let seriesID = item.id
        let uid = userID
        let service = itemService

        let order = seasons.map(\.id)
        let anchor = selectedSeasonID.flatMap { order.firstIndex(of: $0) } ?? 0
        let pending = order.enumerated()
            .filter { episodesCache[$0.element] == nil }
            .sorted { abs($0.offset - anchor) < abs($1.offset - anchor) }
            .map(\.element)

        for seasonID in pending {
            if Task.isCancelled { return }
            // A foreground switch may have cached this season meanwhile.
            guard episodesCache[seasonID] == nil else { continue }
            guard let response = try? await service.getEpisodes(seriesID: seriesID, seasonID: seasonID, userID: uid) else { continue }
            if Task.isCancelled { return }
            episodesCache[seasonID] = response.items
        }
    }

    /// Full episode detail (MediaStreams/MediaSources) for an episode opened into episode mode; the slim list lacks it. Cached per episode, falls back to the slim item on fetch failure.
    func enrichedEpisode(for episode: MediaItem) async -> MediaItem {
        if let cached = episodeDetailCache[episode.id] { return cached }
        guard let detail = try? await itemService.getItemDetail(userID: userID, itemID: episode.id) else {
            return episode
        }
        episodeDetailCache[episode.id] = detail
        return detail
    }

    /// `inPlace` shows nothing before every page is in, or a long collection would shrink to its first
    /// page under someone scrolled down in it.
    func loadCollectionItems(inPlace: Bool = false) async {
        guard item.kind == .boxSet else { return }

        // The first page paints at once and Play works from it; a long collection fills in behind.
        // A page that fails keeps what had landed, list and queue alike.
        let members = (try? await pageCollection(CollectionMembers.query(collectionID: item.id), onPage: {
            if inPlace { return }
            self.collectionItems = $0
            self.collectionPlayQueue = CollectionPlaybackQueue.playable($0)
        })) ?? collectionItems
        if inPlace, members != collectionItems {
            collectionItems = members
            collectionPlayQueue = CollectionPlaybackQueue.playable(members)
        }

        // Until the episodes land, and if they never do, Play has the films.
        guard CollectionPlaybackQueue.expandsShows(members),
              let expanded = try? await pageCollection(CollectionMembers.playbackQuery(collectionID: item.id))
        else { return }
        collectionPlayQueue = CollectionPlaybackQueue.arranged(expanded, like: members)
    }

    /// Pages a collection query to its end. `onPage` sees the list after every page.
    private func pageCollection(
        _ base: MediaQuery, onPage: ([MediaItem]) -> Void = { _ in }
    ) async throws -> [MediaItem] {
        var query = base
        var items: [MediaItem] = []
        var seen = Set<String>()
        while true {
            query.page = .offset(start: items.count, limit: CollectionMembers.pageSize)
            let page = try await itemService.getCollectionItems(userID: userID, query: query).items
            let fresh = page.filter { seen.insert($0.id).inserted }
            items += fresh
            onPage(items)
            // A page of nothing new is a server ignoring StartIndex: stop rather than spin.
            if fresh.isEmpty || CollectionMembers.isLastPage(received: page.count, loaded: items.count) { break }
        }
        return items
    }

    func loadPlaylistItems() async {
        guard item.kind == .playlist else { return }

        do {
            let pageSize = 200
            var items: [MediaItem] = []
            while true {
                let page = try await itemService.getPlaylistItems(
                    playlistID: item.id, userID: userID, startIndex: items.count, limit: pageSize)
                items += page.items
                if page.items.count < pageSize || page.total.map({ items.count >= $0 }) == true { break }
            }
            if collectionItems != items { collectionItems = items }
        } catch {
            // Leave collectionItems empty; the view shows its empty state.
        }
    }

    func toggleFavorite() async {
        // A press while a write is out is not lost: the heart flips now and the last wanted value
        // goes out when the running write ends (audit review R-DET-6).
        if isWritingFavorite {
            isFavorite.toggle()
            queuedFavorite = isFavorite
            return
        }
        var confirmed = isFavorite
        isFavorite.toggle()
        var target = isFavorite
        isWritingFavorite = true
        defer { isWritingFavorite = false }
        while true {
            favoriteWrites += 1
            do {
                try await itemService.setFavorite(userID: userID, itemID: item.id, isFavorite: target)
                confirmed = target
                NotificationCenter.default.post(name: .homeFavoritesDidChange, object: nil)
            } catch {
                queuedFavorite = nil
                isFavorite = confirmed
                return
            }
            guard let next = queuedFavorite else { return }
            queuedFavorite = nil
            if next == confirmed { return }
            target = next
        }
    }

    /// nil clears the rating. Optimistic like the favorite toggle, rolled back if the server refuses.
    func setRating(_ newValue: Double?) async {
        let oldValue = rating
        guard newValue != oldValue else { return }
        rating = newValue
        isWritingRating = true
        defer { isWritingRating = false }
        do {
            try await itemService.setRating(userID: userID, itemID: item.id, rating: newValue)
            trakt?.ratingChanged(for: item, rating: newValue)
        } catch {
            rating = oldValue
        }
    }

    /// Effective rating of an episode: in-session override wins over the server snapshot.
    func rating(of item: MediaItem) -> Double? {
        if let override = ratingOverrides[item.id] { return override }
        return item.userState?.rating
    }

    /// nil clears the episode's rating. Optimistic, rolled back if the server refuses.
    func setEpisodeRating(_ episode: MediaItem, rating newValue: Double?) async {
        guard newValue != rating(of: episode) else { return }
        let oldValue = ratingOverrides[episode.id]
        ratingOverrides[episode.id] = .some(newValue)
        beginEpisodeWrite()
        defer { endEpisodeWrite() }
        do {
            try await itemService.setRating(userID: userID, itemID: episode.id, rating: newValue)
            trakt?.ratingChanged(for: episode, rating: newValue)
        } catch {
            ratingOverrides[episode.id] = oldValue
        }
    }

    /// What a page shows for an item: the server snapshot with this session's own writes on top.
    /// The one place Play, Resume, the checkmarks and the hearts read, so the pages cannot drift
    /// (audit DET-R203).
    struct EffectiveState: Equatable {
        var isPlayed: Bool
        var position: Duration
        var isFavorite: Bool
    }

    func effectiveState(of candidate: MediaItem) -> EffectiveState {
        let isTop = candidate.id == item.id
        let override = playedOverrides[candidate.id]
        return EffectiveState(
            isPlayed: override ?? (isTop ? isPlayed : (candidate.userState?.played ?? false)),
            // Marking played or unplayed makes the server drop the resume position, so the old one
            // is not part of the effective state (audit DET-205).
            position: override != nil ? .zero : (candidate.userState?.position ?? .zero),
            isFavorite: favoriteOverrides[candidate.id] ?? (isTop ? isFavorite : (candidate.userState?.favorite ?? false))
        )
    }

    /// The item with this session's played mark applied to its user state, for handing to the player,
    /// which reads the resume position off the item (audit DET-205).
    func resolvedForPlayback(_ candidate: MediaItem) -> MediaItem {
        guard let override = playedOverrides[candidate.id] else { return candidate }
        return Self.marked(candidate, played: override)
    }

    /// The item as the server holds it after a mark: played flag set, resume position gone.
    private static func marked(_ candidate: MediaItem, played: Bool) -> MediaItem {
        var copy = candidate
        var state = copy.userState ?? .none
        state.position = .zero
        state.playedPercentage = played ? 100 : 0
        state.played = played
        copy.applyUserState(state)
        return copy
    }

    /// Effective favorite state: in-session override wins over the server snapshot.
    func isFavorite(_ item: MediaItem) -> Bool {
        effectiveState(of: item).isFavorite
    }

    /// Toggle a single episode. `isFavorite` is the desired new state.
    func setEpisodeFavorite(_ episode: MediaItem, isFavorite: Bool) async {
        let oldValue = favoriteOverrides[episode.id]
        favoriteOverrides[episode.id] = isFavorite
        beginEpisodeWrite()
        defer { endEpisodeWrite() }

        do {
            try await itemService.setFavorite(
                userID: userID, itemID: episode.id, isFavorite: isFavorite)
            NotificationCenter.default.post(name: .homeFavoritesDidChange, object: nil)
        } catch {
            favoriteOverrides[episode.id] = oldValue
        }
    }

    /// Effective played state: in-session override wins over the server snapshot.
    func isPlayed(_ item: MediaItem) -> Bool {
        effectiveState(of: item).isPlayed
    }

    /// Did the viewer mark this watched or unwatched in THIS session? A narrower question than
    /// ``isPlayed(_:)``, and the only one the resume indicator may ask. Either mark makes the server
    /// drop the item's resume position, so the capsule has to go before the refetch; a `played` that
    /// arrived FROM the server alongside a position is a re-watch and keeps its capsule.
    func wasMarkedPlayedInSession(_ item: MediaItem) -> Bool {
        playedOverrides[item.id] != nil
    }

    /// Toggle the top-level item (movie or whole series).
    func togglePlayed() async {
        // Same last-press-wins rule as the favourite (audit review R-DET-6).
        if isWritingPlayed {
            isPlayed.toggle()
            playedOverrides[item.id] = isPlayed
            queuedPlayed = isPlayed
            return
        }
        var confirmed = isPlayed
        var confirmedOverride = playedOverrides[item.id]
        isPlayed.toggle()
        playedOverrides[item.id] = isPlayed
        var target = isPlayed
        isWritingPlayed = true
        defer { isWritingPlayed = false }
        while true {
            playedWrites += 1
            do {
                try await itemService.setPlayed(userID: userID, itemID: item.id, isPlayed: target)
                // The item copy takes the mark too, so a later playback patch cannot flip isPlayed
                // back to what the page opened with (audit review R-DET-4).
                item = Self.marked(item, played: target)
                confirmed = target
                confirmedOverride = target
                trakt?.playedChanged(for: item, played: target)
                NotificationCenter.default.post(name: .homePlayedDidChange, object: nil)
                // Marking watched drops the item out of Resume and advances Next Up, so both
                // shelf sections are stale.
                TopShelfRefresher.invalidate()
            } catch {
                queuedPlayed = nil
                isPlayed = confirmed
                playedOverrides[item.id] = confirmedOverride
                return
            }
            guard let next = queuedPlayed else { return }
            queuedPlayed = nil
            if next == confirmed { return }
            target = next
        }
    }

    /// Toggle a single episode. `isPlayed` is the desired new state.
    func setEpisodePlayed(_ episode: MediaItem, isPlayed: Bool) async {
        let oldValue = playedOverrides[episode.id]
        playedOverrides[episode.id] = isPlayed
        beginEpisodeWrite()
        defer { endEpisodeWrite() }

        do {
            try await itemService.setPlayed(userID: userID, itemID: episode.id, isPlayed: isPlayed)
            trakt?.playedChanged(for: episode, played: isPlayed)
            NotificationCenter.default.post(name: .homePlayedDidChange, object: nil)
            // Marking watched drops the item out of Resume and advances Next Up, so both
            // shelf sections are stale.
            TopShelfRefresher.invalidate()
        } catch {
            playedOverrides[episode.id] = oldValue
        }
    }

    /// Toggle a whole season. The server cascades to children; we also flip the override for every loaded episode of that season so badges update live.
    func setSeasonPlayed(seasonID: String, isPlayed: Bool) async {
        var affected = Set((episodesCache[seasonID] ?? []).map(\.id))
        if selectedSeasonID == seasonID {
            affected.formUnion(episodes.map(\.id))
        }

        // Roll back only the keys this call set, so a toggle made meanwhile survives (audit DET-207).
        let touched = affected.union([seasonID])
        let previous = Dictionary(uniqueKeysWithValues: touched.map { ($0, playedOverrides[$0]) })
        for id in touched { playedOverrides[id] = isPlayed }
        beginEpisodeWrite()
        defer { endEpisodeWrite() }

        do {
            try await itemService.setPlayed(userID: userID, itemID: seasonID, isPlayed: isPlayed)
            if item.kind == .series, let number = seasons.first(where: { $0.id == seasonID })?.indexNumber {
                trakt?.playedChanged(for: item, played: isPlayed, seasonNumber: number)
            }
            NotificationCenter.default.post(name: .homePlayedDidChange, object: nil)
            // Marking watched drops the item out of Resume and advances Next Up, so both
            // shelf sections are stale.
            TopShelfRefresher.invalidate()
        } catch {
            for (id, old) in previous where playedOverrides[id] == isPlayed { playedOverrides[id] = old }
        }
    }

    // MARK: - Playback Info Pre-fetch

    /// `position` is where the play button would resume, so the warm covers that place too.
    func prefetchPlaybackInfo(for itemID: String, resumingAt position: Duration? = nil) {
        guard let playbackService else { return }
        // Cancel any older prefetch, only the latest item matters.
        playbackInfoPrefetchTask?.cancel()
        // Drop the previous target's response before the new one is in flight: the play button can fire
        // inside that window, and a response that names a different item is worse than none.
        cachedPlaybackInfo = nil
        playbackInfoPrefetchTask = Task { [weak self] in
            guard let self else { return }
            let quality = self.streamingQuality()
            let offer = try? await playbackService.offer(PlaybackRequest(
                itemID: itemID, userID: self.userID,
                capabilities: .aetherEngine(maxStreamingBitrate: quality.maxStreamingBitrate), purpose: .stream
            ))
            if Task.isCancelled { return }
            self.cachedPlaybackInfo = offer.map {
                PrefetchedPlaybackInfo(itemID: itemID, quality: quality, offer: $0)
            }
            // AetherEngine#551: the offer is already in hand and the route builders are pure, so
            // warming the source the play button would open costs no further round trip. This is the
            // cheapest warm in the app, and the one with the shortest odds: the viewer is looking at
            // the page whose play button opens exactly this.
            guard let offer, let playbackService = self.playbackService,
                  let source = PlaybackStreamSelection.defaultSource(in: offer) else { return }
            await PlaybackStreamSelection.warm(source, using: playbackService, preloads: self.preloadsStreams(),
                                               resumingAt: position, vodSegmentDuration: self.vodSegmentDuration())
        }
    }

    func posterURL(for item: MediaItem) -> URL? {
        imageService.posterURL(for: item)
    }

    /// High-resolution poster for the full-bleed portrait hero: a phone screen at 3x, which is
    /// wider than any card and so has no family in `ImageWidth`. The card width fills it visibly
    /// upscaled.
    func heroPosterURL(for item: MediaItem) -> URL? {
        imageService.posterURL(for: item, maxWidth: 1290)
    }

    /// The series poster while `item` may still be the stub an episode link opens on: the stub has
    /// no image tags, but the episode names its series' primary image, and that is the same URL the
    /// loaded series produces, so the hero does not swap pictures when the series arrives.
    func seriesHeroPosterURL(for item: MediaItem, episode: MediaItem?) -> URL? {
        if let url = heroPosterURL(for: item) { return url }
        guard let episode else { return nil }
        return imageService.url(episode.artwork.seriesPrimary, serverID: episode.serverID, maxWidth: 1290)
    }

    func backdropURL(for item: MediaItem, maxWidth: Int = ImageWidth.fullBleed) -> URL? {
        imageService.backdropURL(for: item, maxWidth: maxWidth)
    }
}

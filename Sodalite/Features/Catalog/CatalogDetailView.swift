import SwiftUI

struct CatalogDetailView: View {
    let media: SeerrMedia
    @Environment(\.appState) private var appState
    @Environment(\.dependencies) private var dependencies
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @Environment(\.verticalSizeClass) private var vSizeClass

    @State private var movieDetail: SeerrMovieDetail?
    @State private var tvDetail: SeerrTVDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?

    /// The request in the making: seasons, options, submit. Owned here so it survives the sheet being
    /// opened and closed again, and so the page can read `didSubmit` for its post-request CTA.
    @State private var draft: SeerrRequestDraft
    /// Withdrawing an existing request is the page's own action, not the draft's, and so is its error.
    @State private var showCancelRequestConfirm = false
    @State private var isCancellingRequest = false
    /// Admin re-send of a request whose Radarr/Sonarr handover failed (Sodalite#210).
    @State private var isRetryingRequest = false
    /// Error of the page's own request actions, withdraw and retry.
    @State private var requestActionError: String?

    /// Currently-viewed season; independent of the request set so the user can browse episodes without requesting.
    @State private var viewedSeasonNumber: Int?
    /// Per-season episode cache, lazily populated and kept for the view's lifetime.
    @State private var seasonEpisodes: [Int: [SeerrEpisode]] = [:]
    /// Per-season in-flight markers driving the episode-strip spinner.
    @State private var loadingSeasons: Set<Int> = []

    /// Jellyfin ground-truth reconcile of Seerr's cached availability. Seerr's mediaInfo.status stays "available" after a Radarr/Sonarr deletion until its ~6h availability-sync runs; Sodalite is the Jellyfin client, so it cross-checks the library directly and overrides stale "available" with .deleted. .unknown = trust Seerr (no Jellyfin user, lookup failed, or Seerr never claimed availability).
    @State private var titlePresence: JellyfinPresence = .unknown
    /// The first Jellyfin cross-check has answered (or could not run). Until then a processing movie or
    /// season may already be in the library, so the page does not call it "No source found".
    @State private var presenceChecked = false
    /// When this page last read the movie, or each season, with queue entries: a queue that just emptied is
    /// most likely an import, not a failed search.
    @State private var queueLastSeen: Date?
    @State private var seasonQueueLastSeen: [Int: Date] = [:]
    /// Per-season episode-file presence in Jellyfin (seasonNumber -> hasFiles); nil until the reconcile runs for a present series. A Seerr-available season absent here (or false) was deleted server-side.
    @State private var jellyfinSeasonHasFiles: [Int: Bool]?

    /// Recommendations (falling back to similar), loaded in parallel with the detail so the screen paints first.
    @State private var recommendations: [SeerrMedia] = []
    /// Rotten Tomatoes critics score, best-effort from Seerr's ratings endpoint; nil on older server / no RT data.
    @State private var rtCriticsScore: Int?
    @State private var imdbRating: Double?
    @State private var navigateToMedia: SeerrMedia?
    @State private var selectedCastMember: CastMember?
    /// TMDB collection this movie belongs to; nil for standalone movies and for every series (Sodalite#52).
    @State private var navigateToCollection: SeerrCollectionRef?

    /// The trailer playing: the embedded player on iOS and macOS, the YouTube app on tvOS.
    @State private var youTubeTrailer: YouTubeTrailer?

    /// The request sheet: seasons, options and the confirm, all in one panel (Sodalite#132).
    @State private var showRequestSheet = false

    /// First-screen focus. Seeded to `.request` once loaded so no focus lands below the fold and triggers an on-open auto-scroll (old tab-bar-stuck-hidden bug).
    @FocusState private var focusedField: DetailFocus?
    /// Overview box below the fold holds focus: Withdraw request leaves the focus engine for that
    /// time so an up-move can only land on the request button (Sodalite#53 follow-up).
    @State private var overviewHasFocus = false
    private enum DetailFocus: Hashable { case request }

    init(media: SeerrMedia) {
        self.media = media
        _draft = State(initialValue: SeerrRequestDraft(mediaType: media.mediaType, tmdbID: media.id))
    }

    /// Result of the Jellyfin library cross-check. .unknown degrades to trusting Seerr; never a false .absent.
    private enum JellyfinPresence: Equatable { case unknown, present, absent }

    private var metrics: LayoutMetrics { LayoutMetrics.current(hSizeClass) }
    private var isPhonePortrait: Bool {
        #if os(iOS)
        hSizeClass == .compact && vSizeClass != .compact
        #else
        false
        #endif
    }

    var body: some View {
        ZStack {
            DetailBackdrop(
                imageURL: SeerrImageURL.backdrop(path: backdropPath),
                posterFallbackURL: SeerrImageURL.poster(path: posterPath, size: .w780)
            )
                .id(backdropPath ?? "empty")
                .ignoresSafeArea()

            content
        }
        .ignoresSafeArea(when: !isPhonePortrait)
        .hidesToolbarBackground()
        .hidesShellTabBar()
        .navigationDestination(item: $navigateToMedia) { media in
            CatalogDetailView(media: media)
                .detailCoverPush()
        }
        .navigationDestination(item: $selectedCastMember) { member in
            PersonDetailView(personID: member.personID, personName: member.name)
                .detailCoverPush()
        }
        .navigationDestination(item: $navigateToCollection) { collection in
            // Hand over the Radarr options this screen already resolved: re-deriving them there is two more round
            // trips against a live Radarr, and the request button is the first focused element on that page, so its
            // sheet regularly opened before they landed and silently offered no options at all.
            CatalogCollectionView(
                collection: collection,
                serviceDetails: draft.options.details,
                profileID: draft.options.profileID,
                rootFolder: draft.options.rootFolder,
                implicitOptions: draft.options.implicit
            )
                .detailCoverPush()
        }
        .youTubeTrailerPresentation($youTubeTrailer)
        .menuPresentation(isPresented: $showRequestSheet, panel: .plain) {
            SeerrRequestSheet(
                draft: draft,
                title: displayTitle,
                subtitle: displayYear,
                status: { seasonStatus(number: $0) },
                onSubmitted: {
                    showRequestSheet = false
                    // My Requests / the admin queue hold their rows until told; without this the new request
                    // sits invisible in those lists until an app restart.
                    NotificationCenter.default.post(name: .seerrRequestsDidChange, object: nil)
                    Task { await refreshDetailAfterRequest() }
                },
                onCancel: { showRequestSheet = false }
            )
        }
        .onChange(of: isLoading) { _, loading in
            // Focus the action button so nothing below the fold auto-scrolls; defer dodges the focus-commit race (as MovieDetailView).
            if loading == false {
                deferOnMain(by: 0.1) { focusedField = .request }
            }
        }
        .task { await load() }
        .task(id: isLiveRefreshing) {
            guard isLiveRefreshing else { return }
            await liveRefreshLoop()
        }
        .onChange(of: shownMediaInfo) { _, info in
            // The card this page was opened from keeps the state it was loaded with otherwise.
            var updated = media
            updated.mediaInfo = info
            NotificationCenter.default.post(name: .seerrMediaInfoDidChange, object: updated)
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            errorState(message: errorMessage)
        } else {
            // Same shape as MovieDetailView: hero + bottom-aligned primary block fill screen one, rest scrolls below the fold; default focus stays in the visible block so opening never auto-scrolls (left the tab bar stuck hidden on mid-scroll back-out).
            DetailContentOverlay(
                heroImageURL: SeerrImageURL.backdrop(path: backdropPath),
                heroPosterURL: SeerrImageURL.poster(path: posterPath, size: .w780),
                heroTallImageURL: SeerrImageURL.backdrop(path: backdropPath, size: .original),
                portraitHero: true,
                hero: {
                heroTitle
            }, primary: {
                primaryBlock
            }) {
                trailingBody
            }
        }
    }

    private func errorState(message: String) -> some View {
        // tvOS Menu pops the nav level only with something focusable; a text-only error screen would exit the app instead. Retry/Back buttons claim focus and give a recovery path.
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: hSizeClass == .compact ? 32 : 40))
                .foregroundStyle(.secondary)
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 600)
            HStack(spacing: 16) {
                Button {
                    Task { await load() }
                } label: {
                    Text("home.retry")
                        .padding(.horizontal, 24)
                        .padding(.vertical, 10)
                }
                .buttonStyle(SettingsTileButtonStyle())
                Button {
                    dismiss()
                } label: {
                    Text("common.back")
                        .padding(.horizontal, 24)
                        .padding(.vertical, 10)
                }
                .buttonStyle(SettingsTileButtonStyle())
            }
        }
        .frame(maxWidth: .infinity)
        .screenContentInset()
    }

    // MARK: - Hero + primary block (first screen)

    @ViewBuilder
    private var heroTitle: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isPhonePortrait {
                // On the narrow phone the year + status badge would steal the title's line and squeeze it
                // into a sliver that hard-wraps and truncates. Give the title the full width and drop the
                // year/badge onto their own row beneath it.
                VStack(alignment: .leading, spacing: 8) {
                    Text(displayTitle)
                        .font(.largeTitle)
                        .fontWeight(.bold)
                        .fixedSize(horizontal: false, vertical: true)
                    heroTitleMeta
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(displayTitle)
                        .font(.largeTitle)
                        .fontWeight(.bold)
                    heroTitleMeta
                    Spacer(minLength: 0)
                }
            }
            // The time left sits under the title rather than in the badge, so the badge stays short.
            if let downloadRemainingProgress {
                SeerrDownloadRemaining(progress: downloadRemainingProgress)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // No extra horizontal padding: DetailContentOverlay's hero slot already insets by 50, lining up with the bubble and request button.
    }

    /// The download whose time left goes under the title: only while the badge itself shows the download.
    private var downloadRemainingProgress: SeerrDownloadProgress? {
        guard let status = mediaStatus, status == .processing || status == .partiallyAvailable,
              let progress = downloadProgress, progress.phase == .downloading else { return nil }
        return progress
    }

    @ViewBuilder
    private var heroTitleMeta: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            if let year = displayYear {
                Text(year)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            if let status = mediaStatus, status != .unknown {
                SeerrStatusBadge(status: status, progress: downloadProgress, wait: titleWait)
            }
        }
    }

    private var primaryBlock: some View {
        VStack(alignment: .leading, spacing: 24) {
            metadataBubble
            requestActionRow
        }
        .padding(.horizontal, metrics.rowInset)
    }

    /// Metadata in a frosted bubble (matching Home detail views); left edge at the primary padding (50), aligned with hero title and request button.
    private var metadataBubble: some View {
        VStack(alignment: .leading, spacing: 12) {
            SeerrMetadataRow(
                rating: metadataRating,
                runtimeMinutes: metadataRuntime,
                year: nil,
                certification: metadataCertification,
                rtCriticsScore: rtCriticsScore,
                imdbRating: imdbRating
            )
            if !genres.isEmpty {
                Text(genres.map(\.name).joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(isPhonePortrait ? 16 : 30)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(.ultraThinMaterial)
        )
    }

    @ViewBuilder
    private var requestActionRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            if draft.didSubmit {
                // Post-request CTA: nothing else focusable, so give a back-to-catalog action (else tvOS Menu exits the app).
                GlassActionButton(
                    title: "catalog.request.sent",
                    systemImage: "checkmark.circle.fill",
                    action: { dismiss() }
                )
                .focused($focusedField, equals: .request)
            } else if media.mediaType == .movie || media.mediaType == .tv {
                // Side by side wherever there is width (tvOS, iPad, phone landscape), matching the movie and series
                // detail rows; only the narrow phone portrait stacks them full width.
                if isPhonePortrait {
                    VStack(spacing: 12) { requestButtons }
                } else {
                    HStack(spacing: 16) { requestButtons }
                }

                if showsFailedHint {
                    Label("catalog.request.failed.hint", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let requestActionError {
                    Text(requestActionError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .confirmationDialog(
            "catalog.request.cancel.confirm.title",
            isPresented: $showCancelRequestConfirm,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                Task { await cancelOpenRequests() }
            } label: {
                Text("catalog.request.cancel.confirm.action")
            }
            Button(role: .cancel) { } label: {
                Text("common.cancel")
            }
        } message: {
            Text("catalog.request.cancel.confirm.message")
        }
    }

    @ViewBuilder
    private var requestButtons: some View {
        GlassActionButton(
            title: "catalog.button.request",
            systemImage: "tray.and.arrow.down",
            isProminent: true,
            action: { openRequestSheet() }
        )
        .focused($focusedField, equals: .request)
        .frame(maxWidth: isPhonePortrait ? .infinity : nil)

        if canRetryFailedRequests {
            GlassActionButton(
                title: "home.retry",
                systemImage: "arrow.clockwise",
                isLoading: isRetryingRequest,
                action: { Task { await retryFailedRequests() } }
            )
            .frame(maxWidth: isPhonePortrait ? .infinity : nil)
            .focusSuppressed(overviewHasFocus && openRequests.isEmpty)
        }

        if let trailer {
            GlassActionButton(
                title: "detail.trailer",
                systemImage: "play.rectangle",
                action: { youTubeTrailer = trailer }
            )
            .frame(maxWidth: isPhonePortrait ? .infinity : nil)
            .focusSuppressed(overviewHasFocus)
        }

        if dependencies.trakt.isConnected, let watchlistTarget {
            TraktWatchlistButton(target: watchlistTarget)
                .frame(maxWidth: isPhonePortrait ? .infinity : nil)
                .focusSuppressed(overviewHasFocus)
        }

        // Only offered while a request is actually open. Jellyseerr never revisits a request once it stops moving (its availability sync looks at available titles only), so a title pulled out of Sonarr elsewhere keeps reporting a pipeline state with no way to clear it from here.
        if !openRequests.isEmpty {
            GlassActionButton(
                title: "catalog.request.cancel",
                systemImage: "xmark.circle",
                isDestructive: true,
                isLoading: isCancellingRequest,
                action: { showCancelRequestConfirm = true }
            )
            .frame(maxWidth: isPhonePortrait ? .infinity : nil)
            .focusSuppressed(overviewHasFocus)
        }
    }

    /// Open requests on the currently loaded detail; drives both the cancel action's visibility and what it deletes.
    private var openRequests: [SeerrRequest] {
        let info = movieDetail?.mediaInfo ?? tvDetail?.mediaInfo
        return (info?.requests ?? []).filter(\.isOpen)
    }

    /// Requests whose Radarr/Sonarr handover failed. Jellyseerr keeps no reason for it, the cause is only in its server log, so the page can say what happened and, for an admin, send them again.
    private var failedRequests: [SeerrRequest] {
        let info = movieDetail?.mediaInfo ?? tvDetail?.mediaInfo
        return (info?.requests ?? []).filter { $0.status == .failed }
    }

    /// A failure behind a title that has since arrived is history.
    private var showsFailedHint: Bool {
        !failedRequests.isEmpty && mediaStatus != .available
    }

    /// `POST /request/{id}/retry` needs MANAGE_REQUESTS, the same right the admin queue is gated on.
    private var canRetryFailedRequests: Bool {
        showsFailedHint && appState.activeSeerrUser?.canManageRequests == true
    }

    /// Re-sends every failed request; Jellyseerr flips each back to approved and hands it to Radarr/Sonarr again.
    private func retryFailedRequests() async {
        isRetryingRequest = true
        defer { isRetryingRequest = false }
        requestActionError = nil
        do {
            for request in failedRequests {
                try await dependencies.seerrRequestService.retryRequest(requestID: request.id)
            }
        } catch {
            requestActionError = ErrorText.user(for: error)
        }
        // Also after a partial failure: the requests already re-sent are approved now, and a second press on stale state would only earn a 409 for them.
        NotificationCenter.default.post(name: .seerrRequestsDidChange, object: nil)
        await refreshDetailAfterRequest()
    }

    /// Deletes every open request for this title, then refreshes so the chips drop their pipeline state.
    /// Jellyseerr rejects this with 403 for a user who may not touch the request; that message is surfaced rather than swallowed, since the row stays visible and the user would otherwise retry forever.
    private func cancelOpenRequests() async {
        isCancellingRequest = true
        defer { isCancellingRequest = false }
        requestActionError = nil
        do {
            for request in openRequests {
                try await dependencies.seerrRequestService.deleteRequest(requestID: request.id)
            }
            // My Requests / the admin queue hold their rows until told; without this the removed request sits in the list until an app restart.
            NotificationCenter.default.post(name: .seerrRequestsDidChange, object: nil)
            await refreshDetailAfterRequest()
        } catch {
            requestActionError = ErrorText.user(for: error)
        }
    }

    /// One button, one meaning: the sheet owns the season selection, the options and the confirm.
    /// It used to scroll the page to the season chips on the first press and submit on the second,
    /// which is what Sodalite#132 reported.
    private func openRequestSheet() {
        if let seasons = availableSeasons, !seasons.isEmpty {
            draft.seed(seasons: seasons, status: { seasonStatus(number: $0) })
        }
        // A failure from a previous attempt is history the moment the sheet is opened again.
        draft.error = nil
        showRequestSheet = true
    }

    // MARK: - Trailing (scrolls below the fold)

    private var trailingBody: some View {
        VStack(alignment: .leading, spacing: 24) {
            if let overview, !overview.isEmpty {
                // Up out of the box lands on the row's last button, here Withdraw request, unless it
                // is corrected: the engine resolves it from the box's centre (Sodalite#53).
                ExpandableTextBox(
                    text: overview,
                    onFocusMovedUp: { focusedField = .request },
                    onFocusChanged: { overviewHasFocus = $0 }
                )
            }

            // The stub rides along on `/movie/{id}`, so the entry point costs no extra request; the parts are fetched only once the collection is opened.
            if let collection = movieDetail?.collection {
                SeerrCollectionBanner(collection: collection) {
                    navigateToCollection = collection
                }
            }

            if media.mediaType == .tv, let seasons = availableSeasons, !seasons.isEmpty {
                seasonSelection(seasons: seasons)
            }

            if !castMembers.isEmpty {
                MediaCastRow(members: castMembers) { member in
                    if member.personID != nil {
                        selectedCastMember = member
                    }
                }
                .padding(.horizontal, -metrics.rowInset)
            }

            if !regionWatchProviders.isEmpty {
                SeerrWatchProvidersRow(providers: regionWatchProviders)
                    .padding(.horizontal, -metrics.rowInset)
            }

            if !recommendations.isEmpty {
                SeerrHorizontalMediaRow(
                    title: "detail.moreLikeThis",
                    items: recommendations,
                    onItemSelected: { navigateToMedia = $0 }
                )
                .padding(.horizontal, -metrics.rowInset)
            }
        }
        .padding(.horizontal, metrics.rowInset)
    }

    /// Browsing, not requesting: the chips pick which season's episodes to show, and the status badge
    /// says where that season stands. Picking WHAT to request moved into the request sheet, which is
    /// where the confirm button lives (Sodalite#132).
    private func seasonSelection(seasons: [SeerrSeason]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("catalog.seasons.title")
                .font(.title3)
                .fontWeight(.semibold)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(seasons) { season in
                            CatalogSeasonTab(
                                season: season,
                                isViewed: viewedSeasonNumber == season.seasonNumber,
                                availabilityStatus: seasonStatus(season),
                                wait: seasonWait(number: season.seasonNumber),
                                action: { selectSeasonForViewing(season) }
                            )
                            .id(season.seasonNumber)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }
                .focusSectionCompat()
                .onChange(of: viewedSeasonNumber) { _, newValue in
                    guard let newValue else { return }
                    withAnimation { proxy.scrollTo(newValue, anchor: .center) }
                }
            }

            if let viewed = viewedSeasonNumber,
               let season = seasons.first(where: { $0.seasonNumber == viewed }) {
                seasonDetailBlock(season: season)
            }
        }
    }

    @ViewBuilder
    private func seasonDetailBlock(season: SeerrSeason) -> some View {
        let n = season.seasonNumber
        let episodes = seasonEpisodes[n]

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text(seasonHeading(season: season))
                    .font(.title3)
                    .fontWeight(.semibold)
                // Informational, and it never gates anything: a season deleted server-side reports stale
                // availability, so every season stays requestable in the sheet whatever this says.
                if let badge = seasonBadge(season) {
                    Label { badge.text } icon: { Image(systemName: badge.icon) }
                        .font(.caption)
                        .foregroundStyle(badge.color)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)

            // Same box as the series overview above: a season synopsis is regularly longer than the
            // three lines a plain Text could show, so it gets the identical focusable / tappable
            // full-text overlay instead of a truncation the user cannot open.
            if let overview = season.overview, !overview.isEmpty {
                ExpandableTextBox(text: overview)
                    .padding(.horizontal, 4)
            }

            if loadingSeasons.contains(n) && (episodes?.isEmpty ?? true) {
                HStack {
                    ProgressView()
                    Spacer()
                }
                // Reserve the height the card row will actually take, so the swap from spinner to cards doesn't jump.
                .frame(height: SeerrEpisodeCard.size(
                    compact: hSizeClass == .compact,
                    cardScale: dependencies.appearancePreferences.cardScale
                ).height + (hSizeClass == .compact ? 58 : 40))
                .padding(.horizontal, 20)
            } else if let episodes, !episodes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: hSizeClass == .compact ? metrics.itemSpacing : 24) {
                        ForEach(episodes) { ep in
                            FocusableCard(action: {}) { focused in
                                SeerrEpisodeCard(episode: ep, isFocused: focused)
                            }
                            .id("\(n)-\(ep.episodeNumber)")
                        }
                    }
                    .padding(.horizontal, 20)
                    // Room for the focused card's scale (1.04) + drop shadow (radius 14, y 6) the ScrollView would otherwise clip.
                    .padding(.top, 16)
                    .padding(.bottom, 24)
                }
                .focusSectionCompat()
            } else if !loadingSeasons.contains(n) {
                Text("catalog.seasons.noEpisodes")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
            }
        }
        .padding(.top, 4)
    }

    /// What a Processing season with an empty queue waits for, else its status.
    private func seasonBadge(_ season: SeerrSeason) -> (text: Text, icon: String, color: Color)? {
        if let wait = seasonWait(number: season.seasonNumber) {
            return (Text(verbatim: wait.text), wait.systemImage, wait.color)
        }
        return seasonStatus(season).map { (Text($0.seasonLabelKey), $0.systemImage, $0.color) }
    }

    private func seasonHeading(season: SeerrSeason) -> String {
        let label = String(localized: "catalog.season", defaultValue: "Season")
        if let name = season.name, !name.isEmpty, name != "\(label) \(season.seasonNumber)" {
            return "\(label) \(season.seasonNumber) · \(name)"
        }
        return "\(label) \(season.seasonNumber)"
    }

    private func selectSeasonForViewing(_ season: SeerrSeason) {
        let n = season.seasonNumber
        viewedSeasonNumber = n
        guard seasonEpisodes[n] == nil, !loadingSeasons.contains(n) else { return }
        Task { await loadSeasonEpisodes(seasonNumber: n) }
    }

    private func loadSeasonEpisodes(seasonNumber: Int) async {
        guard let tvID = tvDetail?.id else { return }
        loadingSeasons.insert(seasonNumber)
        defer { loadingSeasons.remove(seasonNumber) }
        do {
            let detail = try await dependencies.seerrMediaService.tvSeasonDetail(
                tmdbID: tvID,
                seasonNumber: seasonNumber
            )
            seasonEpisodes[seasonNumber] = detail.episodes ?? []
            // The listing can be what makes a season read "No source found": ask the library now rather than
            // at the next refresh.
            if !presenceChecked { Task { await reconcileAvailability() } }
        } catch {
            // Best-effort: leave the cache empty so "no episodes" renders; a banner would compete with the request-error label.
        }
    }

    // MARK: - Derived

    private var displayTitle: String {
        movieDetail?.title ?? tvDetail?.name ?? media.displayTitle
    }

    private var displayYear: String? {
        movieDetail?.displayYear ?? tvDetail?.displayYear ?? media.displayYear
    }

    /// TMDB's first YouTube trailer, or a teaser when there is none. Nil on a tvOS without the
    /// YouTube app, which is the only way it can play there.
    private var trailer: YouTubeTrailer? {
        guard YouTubeTrailerPlayback.isAvailable else { return nil }
        return (movieDetail?.relatedVideos ?? tvDetail?.relatedVideos ?? []).youTubeTrailers.first
    }

    /// Nil until the detail has loaded, so the button never sends a title without its IMDb and TVDB ids.
    private var watchlistTarget: TraktWatchlistTarget? {
        guard movieDetail != nil || tvDetail != nil else { return nil }
        return TraktWatchlistTarget(
            seerrType: media.mediaType,
            tmdbID: media.id,
            externalIDs: movieDetail?.externalIds ?? tvDetail?.externalIds,
            title: displayTitle,
            year: displayYear.flatMap(Int.init)
        )
    }

    private var overview: String? {
        movieDetail?.overview ?? tvDetail?.overview ?? media.overview
    }

    private var genres: [SeerrGenre] {
        movieDetail?.genres ?? tvDetail?.genres ?? []
    }

    private var backdropPath: String? {
        movieDetail?.backdropPath ?? tvDetail?.backdropPath ?? media.backdropPath
    }

    /// Same fetched-first order as `backdropPath`. Reading it off `media` alone left the hero blank for the whole visit when the screen was entered from My Requests, which navigates with a bare tmdb-id stub: the phone-portrait hero shows the poster ONLY, so the stub's nil poster was the entire hero.
    private var posterPath: String? {
        movieDetail?.posterPath ?? tvDetail?.posterPath ?? media.posterPath
    }

    private var currentMediaInfo: SeerrMediaInfo? {
        movieDetail?.mediaInfo ?? tvDetail?.mediaInfo ?? media.mediaInfo
    }

    private var downloadProgress: SeerrDownloadProgress? {
        shownMediaInfo?.downloadProgress
    }

    /// Upcoming or nothing found, for a Processing title with an empty queue: the movie itself, or the
    /// series' Processing seasons taken together (`SeerrWait.combined`).
    private var titleWait: SeerrWait? {
        guard media.mediaType == .tv else {
            let wait = shownMediaInfo?.movieWait(homeRelease: movieDetail?.homeRelease, queueLastSeen: queueLastSeen)
            return wait == .notFound && !presenceChecked ? nil : wait
        }
        guard let tvDetail else { return nil }
        return tvDetail.mediaInfo?.seriesWait(show: tvDetail, seasonWait: seasonWait(number:))
    }

    private var aSeasonMayBeNotFound: Bool {
        guard let tvDetail, let info = tvDetail.mediaInfo else { return false }
        return (tvDetail.seasons ?? []).contains {
            info.seasonWait($0.seasonNumber, show: tvDetail, episodes: seasonEpisodes[$0.seasonNumber]) == .notFound
        }
    }

    /// Upcoming or nothing found, for a Processing season with nothing of it in the queue. "No source
    /// found" waits for the Jellyfin check: Sonarr's import can reach the library before Seerr's scan.
    private func seasonWait(number n: Int) -> SeerrWait? {
        guard let tvDetail,
              let wait = tvDetail.mediaInfo?.seasonWait(
                  n, show: tvDetail, episodes: seasonEpisodes[n], queueLastSeen: seasonQueueLastSeen[n]
              )
        else { return nil }
        if wait == .notFound, !presenceChecked || jellyfinSeasonHasFiles?[n] == true { return nil }
        return wait
    }

    /// Seerr still has the movie in flight but Jellyfin already plays it: Seerr only catches up at its
    /// next library scan, minutes later, and keeps the last queue reading until then.
    private var isInLibraryAheadOfSeerr: Bool {
        media.mediaType == .movie && titlePresence == .present
            && currentMediaInfo?.displayStatus == .processing
    }

    /// What the page shows, and what it hands back to the cards.
    private var shownMediaInfo: SeerrMediaInfo? {
        isInLibraryAheadOfSeerr ? currentMediaInfo?.markedAvailable : currentMediaInfo
    }

    /// Re-read the detail while the title is on its way, so the badge follows the download and turns
    /// available without leaving the page. Stops in the background and once the title settles.
    private var isLiveRefreshing: Bool {
        guard scenePhase == .active, !isLoading else { return false }
        return mediaStatus == .processing || downloadProgress != nil
    }

    private func liveRefreshLoop() async {
        while !Task.isCancelled {
            let delay = downloadProgress != nil ? MyRequestsLiveRefresh.fallbackDelay : MyRequestsLiveRefresh.settleDelay
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await refreshDetailAfterRequest()
        }
    }

    private var mediaStatus: SeerrMediaStatus? {
        let info = shownMediaInfo
        let seerr = info?.displayStatus
        // Jellyfin ground truth: the whole title is gone, so override Seerr's stale "available" badge with .deleted.
        if (seerr == .available || seerr == .partiallyAvailable), titlePresence == .absent {
            return .deleted
        }
        return seerr
    }

    private var availableSeasons: [SeerrSeason]? {
        tvDetail?.seasons?.filter { $0.seasonNumber > 0 }
    }

    private var deviceRegion: String {
        Locale.current.region?.identifier ?? "US"
    }

    private var metadataRating: Double? {
        movieDetail?.voteAverage ?? tvDetail?.voteAverage ?? media.voteAverage
    }

    /// Runtime in minutes. Movies only; TV omits it in SP1.
    private var metadataRuntime: Int? {
        movieDetail?.runtime
    }

    private var metadataCertification: String? {
        movieDetail?.certification(region: deviceRegion)
            ?? tvDetail?.certification(region: deviceRegion)
    }

    private var castMembers: [CastMember] {
        let cast = movieDetail?.credits?.cast ?? tvDetail?.credits?.cast ?? []
        return cast.prefix(15).map { member in
            CastMember(
                id: "\(member.id)",
                name: member.name,
                role: member.character,
                imageURL: SeerrImageURL.profile(
                    path: member.profilePath,
                    size: .covering(metrics.castImageWidth)
                ),
                personID: member.id,
                jellyfinPersonID: nil
            )
        }
    }

    /// Flatrate providers for the device region, falling back to US then the first region; empty when none.
    private var regionWatchProviders: [SeerrWatchProvider] {
        let regions = movieDetail?.watchProviders ?? tvDetail?.watchProviders ?? []
        guard !regions.isEmpty else { return [] }
        let pick = regions.first { $0.iso31661 == deviceRegion }
            ?? regions.first { $0.iso31661 == "US" }
            ?? regions.first
        return pick?.flatrate ?? []
    }

    /// Informational status for the season, or nil if untracked. Never gates requesting (status is display-only); a deleted/declined season must still be re-requestable.
    /// Layers Seerr's cached status with the Jellyfin ground-truth override: a stale "available" is downgraded to .deleted when the season's episode files are actually gone from the library.
    private func seasonStatus(_ season: SeerrSeason) -> SeerrMediaStatus? {
        seasonStatus(number: season.seasonNumber)
    }

    /// By number, because the request sheet asks that way: it holds season numbers, not the models.
    private func seasonStatus(number n: Int) -> SeerrMediaStatus? {
        let seerr = SeerrSeasonStatusResolver.status(seasonNumber: n, mediaInfo: tvDetail?.mediaInfo)
        // Jellyfin ground truth: override Seerr's stale available/partially-available with .deleted when the show is gone entirely (titlePresence absent) or this specific season has no episode files, so the user sees it's gone (and can re-request).
        if seerr == .available || seerr == .partiallyAvailable {
            if titlePresence == .absent { return .deleted }
            if let hasFiles = jellyfinSeasonHasFiles, hasFiles[n] != true {
                return .deleted
            }
        }
        return seerr
    }

    // MARK: - Actions

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        // Fire-and-forget (not async let): detail render must not block on best-effort Radarr/Sonarr config that only feeds optional dropdowns.
        Task {
            await draft.options.load(
                service: dependencies.seerrServiceConfigService,
                mediaType: media.mediaType
            )
        }
        Task { await loadRecommendations() }
        Task { await loadRatings() }

        do {
            switch media.mediaType {
            case .movie:
                show(try await dependencies.seerrMediaService.movieDetail(tmdbID: media.id))
                // Background: reconcile Seerr's cached availability against the Jellyfin library; patches the badge after first paint, never blocks.
                Task { await reconcileAvailability() }
                return
            case .tv:
                let detail = try await dependencies.seerrMediaService.tvDetail(tmdbID: media.id)
                show(detail)
                Task { await reconcileAvailability() }
                // Default to the lowest real season (skip specials/season 0) synchronously so the episode block has content the instant loading ends.
                let realSeasons = (detail.seasons ?? [])
                    .filter { $0.seasonNumber > 0 }
                    .map(\.seasonNumber)
                    .sorted()
                if let first = realSeasons.first {
                    viewedSeasonNumber = first
                    // Strictly lazy (one season up front). Fanning out one tvSeasonDetail per season fired 30+ parallel HTTP/2 streams at remote Jellyseerr, saturating the pool and starving TMDB artwork loads.
                    Task { await loadSeasonEpisodes(seasonNumber: first) }
                }
                return
            case .person, .unknown:
                return
            }
        } catch {
            errorMessage = ErrorText.user(for: error)
        }
    }

    /// Every reading counts as a sighting, also one identical to the last (a paused download).
    private func show(_ detail: SeerrMovieDetail) {
        movieDetail = detail
        if detail.mediaInfo?.downloadProgress != nil { queueLastSeen = .now }
    }

    private func show(_ detail: SeerrTVDetail) {
        tvDetail = detail
        for n in detail.seasonsInQueue { seasonQueueLastSeen[n] = .now }
    }

    /// Cross-checks Seerr's cached availability against the Jellyfin library (the playability ground truth). Runs only when Seerr claims available/partially-available; degrades to .unknown (trust Seerr) on any lookup failure, never a false "deleted". For series it also builds the per-season episode-file map so individually deleted seasons surface even when the show is otherwise present.
    private func reconcileAvailability() async {
        let seerrStatus = movieDetail?.mediaInfo?.status ?? tvDetail?.mediaInfo?.status
        // Nothing to ask about yet, so nothing was checked: a season that reads "No source found" later
        // still waits for its own lookup.
        if media.mediaType == .tv, seerrStatus == .processing, !aSeasonMayBeNotFound { return }
        defer { presenceChecked = true }
        guard let userID = appState.activeUser?.id else { return }
        // A movie or season in flight may already be imported: the library answers before Seerr's next scan
        // does. A series is only looked up when a season would otherwise read "No source found".
        let mayHaveLanded = seerrStatus == .processing && (media.mediaType == .movie || aSeasonMayBeNotFound)
        guard seerrStatus == .available || seerrStatus == .partiallyAvailable || mayHaveLanded else { return }

        let service = dependencies.activeItems
        switch media.mediaType {
        case .movie:
            do {
                let item: MediaItem
                switch try await resolveLibraryItem(userID: userID, kinds: [.movie]) {
                case .found(let found): item = found
                case .gone:
                    titlePresence = .absent
                    return
                case .unresolved:
                    // Not proven gone: leave Seerr's own status standing.
                    titlePresence = .unknown
                    return
                }
                // Jellyfin lists a movie only once its file is imported, and the title search carries no media
                // sources (nil). A detail read does, and an empty list there is a leftover item without a file.
                if mayHaveLanded {
                    titlePresence = (item.versions.map { !$0.isEmpty } ?? true) ? .present : .absent
                    return
                }
                // Present only if the matched item carries a real media source; a shell with no file counts as gone.
                titlePresence = (item.versions?.isEmpty == false) ? .present : .absent
            } catch {
                titlePresence = .unknown
            }
        case .tv:
            do {
                let series: MediaItem
                switch try await resolveLibraryItem(userID: userID, kinds: [.series]) {
                case .found(let found): series = found
                case .gone:
                    titlePresence = .absent
                    return
                case .unresolved:
                    titlePresence = .unknown
                    return
                }
                titlePresence = .present
                // childCount rides on the seasons endpoint's ChildCount field (seasonListFields, and it has to be that exact field); a season Jellyfin lists with zero episode files, or doesn't list at all, was deleted.
                let seasons = try await service.getSeasons(seriesID: series.id, userID: userID).items
                var hasFiles: [Int: Bool] = [:]
                for season in seasons {
                    guard let n = season.indexNumber else { continue }
                    hasFiles[n] = (season.childCount ?? 0) > 0
                }
                jellyfinSeasonHasFiles = hasFiles
            } catch {
                titlePresence = .unknown
            }
        case .person, .unknown:
            break
        }
    }

    private enum LibraryLookup {
        case found(MediaItem)
        /// Proven deleted.
        case gone
        /// Not found, which is not the same as gone.
        case unresolved
    }

    /// Jellyseerr's own `jellyfinMediaId` first: it is an exact link, written by the scan that decided this title is available. A 404 on it is real proof the item is gone, which no provider-id guess can give, but only for a user who could see it (`seesWholeLibrary`): a restricted profile gets the same 404 for an item outside its reach.
    /// Only when Seerr carries no link (Overseerr, or an unmatched title) does it fall back to the id-verified title search.
    private func resolveLibraryItem(userID: String, kinds: [MediaKind]) async throws -> LibraryLookup {
        let service = dependencies.activeItems
        let info = movieDetail?.mediaInfo ?? tvDetail?.mediaInfo
        if let linkedID = info?.jellyfinMediaId, !linkedID.isEmpty {
            do {
                return .found(try await service.getItemDetail(userID: userID, itemID: linkedID))
            } catch let error as APIError where error.isNotFound {
                return appState.activeUser?.seesWholeLibrary == true ? .gone : .unresolved
            }
        }
        let match = try await service.findByProviderIDs(
            userID: userID,
            tmdbID: media.id,
            tvdbID: tvDetail?.externalIds?.tvdbId,
            imdbID: tvDetail?.externalIds?.imdbId ?? movieDetail?.externalIds?.imdbId,
            kinds: kinds,
            searchTerm: tvDetail?.name ?? movieDetail?.title ?? media.displayTitle
        )
        return match.map(LibraryLookup.found) ?? .unresolved
    }

    private func loadRecommendations() async {
        // Titles the server already has are dropped: this row is the catalog, and what is on the
        // server belongs on its own detail page, not behind a request button (Vincent, 2026-08-17).
        // A wall of owned recommendations, or a failing endpoint, falls through to similar.
        recommendations = await SeerrLibraryDedupe.suggestions(
            service: dependencies.seerrMediaService, mediaType: media.mediaType, tmdbID: media.id)
    }

    private func loadRatings() async {
        // Nothing to draw, nothing to ask for (Sodalite#127). IMDb counts as a community score.
        let prefs = dependencies.appearancePreferences
        let wantsIMDb = prefs.showCommunityRating && media.mediaType == .movie
        guard prefs.showCriticRating || wantsIMDb else { return }
        // Best-effort: the endpoint 404s when Seerr found neither score, leave the badges absent then.
        guard let ratings = try? await dependencies.seerrMediaService.ratings(
            mediaType: media.mediaType, tmdbID: media.id
        ) else { return }
        if let score = ratings.rt?.criticsScore { rtCriticsScore = score }
        if let score = ratings.imdb?.criticsScore { imdbRating = score }
    }

    /// Light refresh after a successful request: replaces only the mediaInfo-carrying detail (badges/chips pick up pending state); tab selection and episode lists stay untouched. NOT load(): that flips the full-screen loading state and re-runs config/recommendations.
    private func refreshDetailAfterRequest() async {
        do {
            switch media.mediaType {
            case .movie:
                show(try await dependencies.seerrMediaService.movieDetail(tmdbID: media.id))
            case .tv:
                show(try await dependencies.seerrMediaService.tvDetail(tmdbID: media.id))
            case .person, .unknown:
                break
            }
            // Re-reconcile so the Jellyfin presence verdict matches the refreshed mediaInfo; background so it doesn't extend the submit spinner, self-guards on Seerr still claiming availability.
            Task { await reconcileAvailability() }
        } catch {
            // Badges stay stale until the next open; not worth an alert.
        }
    }
}

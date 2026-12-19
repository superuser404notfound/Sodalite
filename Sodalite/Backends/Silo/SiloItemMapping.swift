import Foundation

// Silo's catalog shapes turned into the Domain. The only place that knows both.

nonisolated extension MediaKind {
    /// Silo's `type`. `video` is Silo's word for movies and shows together, which no single item is.
    init(silo type: String?) {
        switch type {
        case "movie": self = .movie
        case "series": self = .series
        case "season": self = .season
        case "episode": self = .episode
        default: self = .unknown
        }
    }
}

nonisolated enum SiloMapping {
    /// Silo sends 0 for a length it does not know (measured on unmatched episodes).
    static func minutes(_ value: Int?) -> Duration? {
        guard let value, value > 0 else { return nil }
        return .seconds(value * 60)
    }

    static func seconds(_ value: Double?) -> Duration? {
        guard let value, value > 0 else { return nil }
        return .milliseconds(Int64((value * 1000).rounded()))
    }

    /// A bare day (`2022-03-11`, how Silo writes release and air dates) reads as that day's UTC
    /// midnight, the instant Jellyfin sends for the same premiere.
    static func date(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        if raw.count == 10, !raw.contains("T") { return ISODateParser.parse(raw + "T00:00:00Z") }
        return ISODateParser.parse(raw)
    }

    static func nonEmpty(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw
    }

    static func externalIDs(tmdb: String?, tvdb: String?, imdb: String?) -> ExternalIDs {
        ExternalIDs(tmdb: nonEmpty(tmdb), tvdb: nonEmpty(tvdb), imdb: nonEmpty(imdb))
    }

    /// Silo's names are its ids: a genre or a studio is filtered by name.
    static func named(_ names: [String]?) -> [NamedItem]? {
        names?.map { NamedItem(id: $0, name: $0) }
    }

    static func placeholders(_ pairs: [(ArtworkSlot, String?)]) -> [ArtworkSlot: ArtworkPlaceholder] {
        var result: [ArtworkSlot: ArtworkPlaceholder] = [:]
        for (slot, raw) in pairs {
            if let placeholder = SiloArtworkResolver.placeholder(raw) { result[slot] = placeholder }
        }
        return result
    }

    /// The viewer's state of one item. Silo splits it: the card's `user_state`, the detail's or a
    /// season's `user_data` rollup, the card's own `position_seconds` and the detail's rating.
    static func userState(
        state: SiloUserStateDTO?, rollup: SiloWatchRollupDTO?, position: Double?, duration: Double?,
        rating: Int?, isContainer: Bool
    ) -> UserState? {
        guard state != nil || rollup != nil || position != nil || rating != nil else { return nil }
        let resume = seconds(position ?? rollup?.positionSeconds) ?? .zero
        let length = duration ?? rollup?.durationSeconds
        var percentage: Double?
        if resume > .zero, let length, length > 0 {
            percentage = min(100, (position ?? rollup?.positionSeconds ?? 0) / length * 100)
        }
        let played = state?.played ?? rollup?.played ?? false
        let watched = state?.watchedCount ?? rollup?.watchedCount
        return UserState(
            played: played,
            favorite: state?.isFavorite ?? false,
            position: resume,
            playedPercentage: percentage,
            // A show's watched count is its episodes, not plays of the show.
            playCount: isContainer ? 0 : (watched ?? (played ? 1 : 0)),
            lastPlayed: nil,
            rating: rating.flatMap { $0 > 0 ? Double($0) : nil },
            unplayedCount: state?.unplayedCount ?? rollup?.unplayedCount
        )
    }
}

extension SiloCatalogPageDTO {
    /// The next page's cursor only while Silo says there is one.
    nonisolated func toPage() -> Page<MediaItem> {
        let next = page?.hasMore == true ? page?.nextCursor : nil
        return Page(items: (items?.values ?? []).map { $0.toMediaItem() }, total: total, nextCursor: next)
    }
}

extension SiloOverlaySummaryDTO {
    /// Kept when empty too: the card then has no pills, and the badge store asks nothing more about
    /// it, since a Silo detail carries no streams to read them from.
    nonisolated func toFormatSummary() -> FormatSummary {
        FormatSummary(
            lines: Self.lines(resolution),
            isInterlaced: resolution?.lowercased().hasSuffix("i") == true,
            dynamicRange: Self.dynamicRange(hdr),
            hasAtmos: audio?.localizedCaseInsensitiveContains("atmos") == true
        )
    }

    /// "2160p", "1080i", "576p". Silo writes "4K" and "UHD" as "2160p" already.
    private nonisolated static func lines(_ label: String?) -> Int? {
        guard let label = label?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        if label == "4k" || label == "uhd" { return 2160 }
        let digits = label.prefix { $0.isNumber }
        guard !digits.isEmpty, let value = Int(digits), value > 0 else { return nil }
        return value
    }

    /// "DV" alone or with its base layer ("DV HDR10", "DV HDR10+", "DV HLG"), else the base layer's
    /// name. A bare "HDR" (a file flagged HDR without a probed type) gets no pill, as on Jellyfin.
    private nonisolated static func dynamicRange(_ label: String?) -> DynamicRange? {
        guard let label = label?.trimmingCharacters(in: .whitespaces).uppercased(), !label.isEmpty else { return nil }
        if label.hasPrefix("DV") {
            return label.contains("HDR10+") ? .dolbyVisionHDR10Plus : .dolbyVision
        }
        switch label {
        case "HDR10+": return .hdr10Plus
        case "HDR10": return .hdr10
        case "HLG": return .hlg
        default: return nil
        }
    }
}

extension SiloFileVersionDTO {
    nonisolated func toMediaVersion() -> MediaVersion {
        MediaVersion(
            id: fileId.value,
            name: SiloMapping.nonEmpty(editionRaw),
            path: SiloMapping.nonEmpty(filePath),
            container: SiloMapping.nonEmpty(container),
            size: fileSize.flatMap { $0 > 0 ? $0 : nil },
            bitrate: bitrate.flatMap { $0 > 0 ? $0 * 1000 : nil }
        )
    }
}

extension SiloCatalogItemDTO {
    nonisolated func toMediaItem() -> MediaItem {
        let kind = MediaKind(silo: type)
        let fileVersions = versions?.values.map { $0.toMediaVersion() }
        let firstFileLength = versions?.values.first?.duration
        let backdrops = (backdropUrls?.isEmpty == false ? backdropUrls : [backdropUrl].compactMap { $0 })?
            .compactMap(SiloArtworkResolver.ref) ?? []
        let people = (cast?.values.compactMap { $0.toPerson(kind: "Actor", role: $0.character) } ?? [])
            + (crew?.values.compactMap { $0.toPerson(kind: $0.job, role: nil) } ?? [])
        return MediaItem(
            id: contentId,
            name: title ?? "",
            sortName: SiloMapping.nonEmpty(sortTitle),
            originalTitle: SiloMapping.nonEmpty(originalTitle),
            overview: SiloMapping.nonEmpty(overview),
            kind: kind,
            seriesName: SiloMapping.nonEmpty(seriesTitle),
            seriesId: SiloMapping.nonEmpty(seriesId),
            parentIndexNumber: seasonNumber,
            indexNumber: episodeNumber,
            productionYear: year,
            communityRating: ratingImdb ?? ratingTmdb,
            criticRating: ratingRtCritic.map(Double.init),
            officialRating: SiloMapping.nonEmpty(contentRating),
            // An unmatched movie has no runtime; the file's length stands in.
            runtime: SiloMapping.minutes(runtime) ?? SiloMapping.seconds(durationSeconds)
                ?? SiloMapping.seconds(firstFileLength),
            premiere: SiloMapping.date(premiereStamp),
            premiereDay: DateComponents(calendarDayOf: premiereStamp),
            seriesStatus: SiloMapping.nonEmpty(showStatus).map(SeriesStatus.init(silo:)),
            genres: genres,
            taglines: SiloMapping.nonEmpty(tagline).map { [$0] },
            artwork: ArtworkSet(
                primary: SiloArtworkResolver.ref(posterUrl),
                backdrops: backdrops,
                thumb: SiloArtworkResolver.ref(thumbUrl),
                logo: SiloArtworkResolver.ref(logoUrl),
                banner: SiloArtworkResolver.ref(bannerUrl),
                parentBackdrops: [SiloArtworkResolver.ref(seriesBackdropUrl)].compactMap { $0 },
                seriesPrimary: SiloArtworkResolver.ref(seriesPosterUrl),
                placeholders: SiloMapping.placeholders([(.primary, posterThumbhash), (.backdrop, backdropThumbhash)])
            ),
            // Every image Silo has comes with the answer, so a missing logo means there is none.
            reportsImages: true,
            userState: SiloMapping.userState(
                state: userState, rollup: userData, position: positionSeconds, duration: durationSeconds,
                rating: userRating, isContainer: kind == .series || kind == .season
            ),
            versions: fileVersions,
            people: cast == nil && crew == nil ? nil : people,
            studios: SiloMapping.named(studios),
            recursiveItemCount: episodeCount,
            added: SiloMapping.date(addedAt),
            childCount: seasonCount,
            localTrailerCount: extrasCount { $0.isTrailer },
            specialFeatureCount: extrasCount { !$0.isTrailer },
            externalIDs: SiloMapping.externalIDs(tmdb: tmdbId, tvdb: tvdbId, imdb: imdbId),
            playTargetID: SiloMapping.nonEmpty(playContentId),
            formatSummary: overlaySummary?.toFormatSummary()
        )
    }

    private nonisolated var premiereStamp: String? {
        SiloMapping.nonEmpty(releaseDate) ?? SiloMapping.nonEmpty(firstAirDate) ?? SiloMapping.nonEmpty(airDate)
    }

    /// Only a detail answers it (it always lists `versions`), and a detail without `extras` has none.
    private nonisolated func extrasCount(_ matching: (SiloExtraDTO) -> Bool) -> Int? {
        if let extras { return extras.values.filter(matching).count }
        return versions == nil ? nil : 0
    }

    /// The trailers among the detail's extras, then the rest, each as a playable video.
    nonisolated var trailerItems: [MediaItem] {
        (extras?.values ?? []).filter(\.isTrailer).map { $0.toMediaItem() }
    }

    nonisolated var specialFeatureItems: [MediaItem] {
        (extras?.values ?? []).filter { !$0.isTrailer }.map { $0.toMediaItem() }
    }
}

extension SiloCreditDTO {
    /// A credit without a person id has no page to open, so it is left out.
    nonisolated func toPerson(kind: String?, role: String?) -> Person? {
        guard let personId = SiloMapping.nonEmpty(personId), let name = SiloMapping.nonEmpty(name) else { return nil }
        return Person(id: personId, name: name, role: SiloMapping.nonEmpty(role), kind: SiloMapping.nonEmpty(kind),
                      artwork: SiloArtworkResolver.ref(photoUrl))
    }
}

extension SiloExtraDTO {
    nonisolated var isTrailer: Bool { kind?.lowercased() == "trailer" }

    nonisolated func toMediaItem() -> MediaItem {
        MediaItem(
            id: contentId,
            name: title ?? "",
            kind: .video,
            runtime: SiloMapping.seconds(durationSeconds),
            artwork: ArtworkSet(
                primary: SiloArtworkResolver.ref(stillUrl),
                placeholders: SiloMapping.placeholders([(.primary, stillThumbhash)])
            ),
            reportsImages: true,
            versions: fileId.map { [MediaVersion(id: $0.value)] }
        )
    }
}

extension SiloSeasonDTO {
    nonisolated func toMediaItem(seriesID: String, seriesName: String?) -> MediaItem {
        MediaItem(
            id: contentId,
            name: title ?? "",
            overview: SiloMapping.nonEmpty(overview),
            kind: .season,
            seriesName: seriesName,
            seriesId: seriesID,
            indexNumber: seasonNumber,
            premiere: SiloMapping.date(airDate),
            artwork: ArtworkSet(
                primary: SiloArtworkResolver.ref(posterUrl),
                placeholders: SiloMapping.placeholders([(.primary, posterThumbhash)])
            ),
            reportsImages: true,
            userState: SiloMapping.userState(state: nil, rollup: userData, position: nil, duration: nil,
                                             rating: nil, isContainer: true),
            childCount: episodeCount,
            playTargetID: SiloMapping.nonEmpty(playContentId)
        )
    }
}

extension SiloEpisodeDTO {
    nonisolated func toMediaItem(seriesID: String, seasonID: String) -> MediaItem {
        MediaItem(
            id: contentId,
            name: title ?? "",
            overview: SiloMapping.nonEmpty(overview),
            kind: .episode,
            seriesId: seriesID,
            seasonId: seasonID,
            parentIndexNumber: seasonNumber,
            indexNumber: episodeNumber,
            runtime: SiloMapping.minutes(runtime),
            premiere: SiloMapping.date(airDate),
            premiereDay: DateComponents(calendarDayOf: airDate),
            artwork: ArtworkSet(
                primary: SiloArtworkResolver.ref(stillUrl),
                placeholders: SiloMapping.placeholders([(.primary, stillThumbhash)])
            ),
            reportsImages: true,
            userState: SiloMapping.userState(state: nil, rollup: userData, position: nil, duration: nil,
                                             rating: nil, isContainer: false),
            versions: files?.values.map { $0.toMediaVersion() },
            externalIDs: SiloMapping.externalIDs(tmdb: tmdbId, tvdb: tvdbId, imdb: imdbId)
        )
    }
}

extension SiloUserLibraryDTO {
    nonisolated func toMediaLibrary() -> MediaLibrary {
        let kind: LibraryType = switch type {
        case "movies": .movies
        case "series": .tvshows
        default: .unknown
        }
        // The app's own word for the kind, so a pinned tab or a Home row config reads back the same type.
        return MediaLibrary(id: id, name: name, type: kind, collectionType: kind.jellyfinCollectionType,
                            artwork: ArtworkSet(primary: SiloArtworkResolver.ref(posterUrl)), serverID: nil)
    }
}

extension SiloPersonDTO {
    /// A person as the people search hands it to the person page: id, name, photo and the ids that
    /// tell two people of one name apart.
    nonisolated func toMediaItem() -> MediaItem {
        MediaItem(
            id: id,
            name: name,
            kind: .unknown,
            artwork: ArtworkSet(
                primary: SiloArtworkResolver.ref(photoUrl),
                placeholders: SiloMapping.placeholders([(.primary, photoThumbhash)])
            ),
            reportsImages: true,
            externalIDs: SiloMapping.externalIDs(tmdb: tmdbId, tvdb: tvdbId, imdb: imdbId)
        )
    }
}

extension SiloBoxSetDTO {
    nonisolated func toMediaItem() -> MediaItem {
        MediaItem(
            // The library rides in the id, because the box set page cannot be asked without it.
            id: SiloMapping.nonEmpty(libraryId).map { SiloBoxSetID(id: id, libraryID: $0).encoded } ?? id,
            name: title ?? "",
            overview: SiloMapping.nonEmpty(overview),
            kind: .boxSet,
            artwork: ArtworkSet(
                primary: SiloArtworkResolver.ref(posterUrl),
                backdrops: [SiloArtworkResolver.ref(backdropUrl)].compactMap { $0 }
            ),
            reportsImages: true,
            childCount: items?.values.count
        )
    }
}

extension SiloCatalogFiltersDTO {
    nonisolated func toServerFacets() -> ServerFacets {
        let genres = genres ?? []
        let studios = studios ?? []
        return ServerFacets(
            genres: genres,
            genreIDs: Self.byName(genres),
            officialRatings: contentRatings ?? [],
            studios: studios,
            studioIDs: Self.byName(studios),
            audioLanguages: (technical?.audioLanguages ?? []).map(Self.language),
            subtitleLanguages: (technical?.subtitleLanguages ?? []).map(Self.language)
        )
    }

    /// The name is the id on Silo, keyed by its lowercased form like every other server's map.
    private nonisolated static func byName(_ names: [String]) -> [String: String] {
        Dictionary(names.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
    }

    private nonisolated static func language(_ code: String) -> LanguageFacet {
        let name = Locale.current.localizedString(forLanguageCode: code)
            .map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? code.uppercased()
        return LanguageFacet(name: name, value: code)
    }
}

nonisolated extension SeriesStatus {
    init(silo raw: String) {
        switch raw.lowercased() {
        case "continuing", "returning series", "returning", "in production": self = .continuing
        case "ended", "canceled", "cancelled": self = .ended
        default: self = .other(raw)
        }
    }
}

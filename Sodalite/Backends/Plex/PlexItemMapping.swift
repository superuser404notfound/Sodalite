import Foundation

// Plex's library shapes turned into the Domain. The only place that knows both.

nonisolated extension MediaKind {
    /// Plex's `type`. An extra arrives as a `clip` and plays as a plain video.
    init(plex type: String?) {
        switch type {
        case "movie": self = .movie
        case "show": self = .series
        case "season": self = .season
        case "episode": self = .episode
        case "collection": self = .boxSet
        case "clip", "trailer": self = .video
        case "album": self = .musicAlbum
        case "track": self = .audio
        case "playlist": self = .playlist
        default: self = .unknown
        }
    }

    /// The number Plex filters a `type` by; nil for a kind Plex lists under no number Sodalite reads.
    /// An artist is 8, which has no kind here: the music screens start at the album.
    var plexTypeNumber: Int? {
        switch self {
        case .movie: 1
        case .series: 2
        case .season: 3
        case .episode: 4
        case .musicAlbum: 9
        case .audio: 10
        case .boxSet: 18
        default: nil
        }
    }
}

nonisolated extension LibraryType {
    /// A section's `type`: `movie`, `show`, `artist` (music) or `photo`.
    init(plexSection type: String?) {
        switch type {
        case "movie": self = .movies
        case "show": self = .tvshows
        case "artist": self = .music
        default: self = .unknown
        }
    }
}

/// A library's id: `section:<machineIdentifier>:<key>`. A section key and a rating key are both
/// small numbers (section 1, movie 1), and screens hand either kind of id to the same `parent`, so a
/// section carries a prefix. Every PMS numbers its sections from 1, and Home joins libraries of
/// several servers by id alone, so the prefix also names the server.
nonisolated enum PlexSectionID {
    private static let prefix = "section:"

    static func libraryID(_ key: String, serverID: String) -> String { "\(prefix)\(serverID):\(key)" }

    /// Any server's section id, as opposed to a rating key.
    static func isSection(_ id: String?) -> Bool { id?.hasPrefix(prefix) ?? false }

    /// The section key of this server's library id; nil for a rating key or another server's section.
    static func key(of id: String?, serverID: String) -> String? {
        let own = "\(prefix)\(serverID):"
        guard let id, id.hasPrefix(own) else { return nil }
        let key = String(id.dropFirst(own.count))
        return key.isEmpty ? nil : key
    }
}

/// An external subtitle (a sidecar file next to the video, `Stream.key`) has no container index.
/// Its menu index is this base plus the Plex stream id: above the engine inventory's own range
/// (`EngineSubtitleInventory.menuIndexBase`), like Silo's stored subtitles.
nonisolated enum PlexExternalSubtitleIndex {
    static let base = 2_000_000

    static func index(forStreamID id: Int) -> Int? {
        id >= 0 && id < Int.max - base ? base + id : nil
    }

    static func streamID(forIndex index: Int) -> Int? {
        index >= base ? index - base : nil
    }
}

nonisolated enum PlexMapping {
    static func nonEmpty(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw
    }

    static func milliseconds(_ value: Int?) -> Duration? {
        guard let value, value > 0 else { return nil }
        return .milliseconds(value)
    }

    static func epoch(_ seconds: Int?) -> Date? {
        guard let seconds, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    /// A bare day reads as that day's UTC midnight, the instant Jellyfin sends for the same premiere.
    static func day(_ raw: String?) -> Date? {
        guard let raw = nonEmpty(raw) else { return nil }
        return ISODateParser.parse(String(raw.prefix(10)) + "T00:00:00Z")
    }

    /// `Guid[]`: `tmdb://603`, `imdb://tt0133093`, `tvdb://169`.
    static func externalIDs(_ guids: [PlexGuidDTO]) -> ExternalIDs {
        var ids = ExternalIDs()
        for raw in guids.compactMap(\.id) {
            guard let range = raw.range(of: "://") else { continue }
            let scheme = raw[..<range.lowerBound].lowercased()
            let value = String(raw[range.upperBound...])
            guard !value.isEmpty else { continue }
            switch scheme {
            case "tmdb": ids.tmdb = ids.tmdb ?? value
            case "tvdb": ids.tvdb = ids.tvdb ?? value
            case "imdb": ids.imdb = ids.imdb ?? value
            default: break
            }
        }
        return ids
    }

    /// Plex numbers a person once per job, so a director who also wrote the film would be two people.
    /// Their ids join with a comma, which is how the person filter takes several (measured on 1.43.6).
    static func people(_ item: PlexMetadataDTO) -> [Person] {
        var ids: [String: [String]] = [:]
        for tag in item.roles + item.directors + item.writers + item.producers {
            guard let key = nonEmpty(tag.tagKey), let id = nonEmpty(tag.id), ids[key]?.contains(id) != true else { continue }
            ids[key, default: []].append(id)
        }
        func credits(_ tags: [PlexTagDTO], kind: String) -> [Person] {
            tags.compactMap { tag in
                guard let id = nonEmpty(tag.id), let name = nonEmpty(tag.tag) else { return nil }
                let joined = nonEmpty(tag.tagKey).flatMap { ids[$0] }?.joined(separator: ",")
                return Person(id: joined ?? id, name: name, role: nonEmpty(tag.role), kind: kind,
                              artwork: PlexArtworkResolver.ref(tag.thumb))
            }
        }
        return credits(item.roles, kind: "Actor") + credits(item.directors, kind: "Director")
            + credits(item.writers, kind: "Writer") + credits(item.producers, kind: "Producer")
    }

    /// Plex's resolution word as a label: `720` is 720p, `4k` 4K, `sd` SD.
    static func resolutionLabel(_ raw: String?) -> String? {
        guard let raw = nonEmpty(raw) else { return nil }
        switch raw.lowercased() {
        case "4k": return "4K"
        case "sd": return "SD"
        default: return raw.allSatisfy(\.isNumber) ? raw + "p" : raw
        }
    }

    /// A track as the player addresses it under direct play: an embedded stream by its container
    /// index (what the engine opens), an external subtitle by `PlexExternalSubtitleIndex`, which keeps
    /// the stream id. An embedded stream without a container index cannot be addressed and is left
    /// out. The server's stream ids ride in the offer's recipe (`PlexRecipeKey.streamIDs`).
    static func track(_ stream: PlexStreamDTO) -> MediaTrack? {
        guard let id = stream.id else { return nil }
        let kind: TrackKind = switch stream.streamType {
        case 1: .video
        case 2: .audio
        case 3: .subtitle
        default: .unknown
        }
        let isExternal = kind == .subtitle && stream.key != nil
        guard let index = isExternal ? PlexExternalSubtitleIndex.index(forStreamID: id) : stream.index else { return nil }
        return MediaTrack(
            index: index,
            kind: kind,
            codec: nonEmpty(stream.codec),
            language: nonEmpty(stream.languageCode),
            displayTitle: nonEmpty(stream.extendedDisplayTitle) ?? nonEmpty(stream.displayTitle),
            title: nonEmpty(stream.title),
            isDefault: stream.isDefault,
            isForced: stream.forced,
            isExternal: kind == .subtitle ? isExternal : nil,
            height: stream.height,
            width: stream.width,
            channels: stream.channels,
            dynamicRange: kind == .video ? dynamicRange(stream) : nil,
            averageFrameRate: stream.frameRate,
            realFrameRate: stream.frameRate,
            profile: nonEmpty(stream.profile),
            bitRate: stream.bitrate.flatMap { $0 > 0 ? $0 * 1000 : nil },
            dvProfile: stream.doviProfile,
            isInterlaced: stream.scanType.map { $0 == "interlaced" },
            isHearingImpaired: stream.hearingImpaired
        )
    }

    /// Plex states Dolby Vision outright and the rest by transfer curve.
    static func dynamicRange(_ stream: PlexStreamDTO) -> DynamicRange? {
        if stream.doviPresent == true { return .dolbyVision }
        switch stream.colorTrc?.lowercased() {
        case "smpte2084": return .hdr10
        case "arib-std-b67": return .hlg
        case nil: return stream.bitDepth == nil ? nil : .sdr
        default: return .sdr
        }
    }

    /// The scrub previews of every version that has them, nil when none does.
    static func trickplayRenditions(_ media: [PlexMediaDTO]) -> [String: [TrickplayRendition]]? {
        var all: [String: [TrickplayRendition]] = [:]
        for entry in media {
            if let one = PlexMediaMapping.trickplay(for: entry) {
                all.merge(one) { first, _ in first }
            }
        }
        return all.isEmpty ? nil : all
    }

    /// One version per `Media`; its tracks are its first part's streams (a multi-part file is rare
    /// and plays part by part, which Plan 1 does not do).
    static func version(_ media: PlexMediaDTO) -> MediaVersion? {
        guard let id = nonEmpty(media.id) else { return nil }
        let first = media.parts.first
        let sizes = media.parts.compactMap(\.size)
        return MediaVersion(
            id: id,
            name: nonEmpty(media.title) ?? resolutionLabel(media.videoResolution),
            path: nonEmpty(first?.file),
            container: nonEmpty(media.container) ?? nonEmpty(first?.container),
            size: sizes.isEmpty ? nil : sizes.reduce(0, +),
            bitrate: media.bitrate.flatMap { $0 > 0 ? $0 * 1000 : nil },
            tracks: first.map { $0.streams.compactMap(track) }
        )
    }
}

extension PlexMetadataDTO {
    var isTrailer: Bool { extraType == 1 || subtype == "trailer" }

    /// The trailers among the detail's extras, then the rest, each as a playable video.
    var trailers: [MediaItem] { (extras ?? []).filter(\.isTrailer).map { $0.toMediaItem() } }
    var specialFeatures: [MediaItem] { (extras ?? []).filter { !$0.isTrailer }.map { $0.toMediaItem() } }

    private var isContainer: Bool { type == "show" || type == "season" }

    private var userState: UserState {
        let position = PlexMapping.milliseconds(viewOffset) ?? .zero
        if isContainer {
            let leaves = leafCount ?? 0
            let viewed = viewedLeafCount ?? 0
            return UserState(
                played: leaves > 0 && viewed >= leaves,
                favorite: false,
                position: .zero,
                playedPercentage: leaves > 0 ? Double(viewed) / Double(leaves) * 100 : nil,
                playCount: 0,
                lastPlayed: PlexMapping.epoch(lastViewedAt),
                rating: userRating,
                unplayedCount: leafCount.map { max(0, $0 - viewed) }
            )
        }
        var percentage: Double?
        if let offset = viewOffset, offset > 0, let duration, duration > 0 {
            percentage = min(100, Double(offset) / Double(duration) * 100)
        }
        let plays = viewCount ?? 0
        return UserState(
            played: plays > 0,
            favorite: false,
            position: position,
            playedPercentage: percentage,
            playCount: plays,
            lastPlayed: PlexMapping.epoch(lastViewedAt),
            rating: userRating
        )
    }

    private var artwork: ArtworkSet {
        let logo = images?.first { $0.type == "clearLogo" }?.url
        let banner = images?.first { $0.type == "banner" }?.url
        switch type {
        case "episode":
            // An episode's `art` is its show's, so it is the parent's backdrop, never its own.
            return ArtworkSet(
                primary: PlexArtworkResolver.ref(thumb),
                parentBackdrops: [PlexArtworkResolver.ref(grandparentArt ?? art)].compactMap { $0 },
                seriesPrimary: PlexArtworkResolver.ref(grandparentThumb)
            )
        case "season":
            return ArtworkSet(
                primary: PlexArtworkResolver.ref(thumb),
                parentBackdrops: [PlexArtworkResolver.ref(art)].compactMap { $0 },
                seriesPrimary: PlexArtworkResolver.ref(parentThumb)
            )
        case "track":
            // A track's `thumb` is its album's cover; `parentThumb` says so outright.
            return ArtworkSet(
                primary: PlexArtworkResolver.ref(thumb),
                albumPrimary: PlexArtworkResolver.ref(parentThumb ?? thumb)
            )
        default:
            return ArtworkSet(
                primary: PlexArtworkResolver.ref(thumb),
                backdrops: [PlexArtworkResolver.ref(art)].compactMap { $0 },
                logo: PlexArtworkResolver.ref(logo),
                banner: PlexArtworkResolver.ref(banner)
            )
        }
    }

    /// `isDetail` marks an answer asked with `includeChapters` and `includeExtras`, where a missing
    /// list means the item has none rather than that nobody asked.
    func toMediaItem(isDetail: Bool = false) -> MediaItem {
        let kind = MediaKind(plex: type)
        let versions = media.compactMap(PlexMapping.version)
        let first = media.first
        let isEpisode = kind == .episode
        let isSeason = kind == .season
        let isTrack = kind == .audio
        let isAlbum = kind == .musicAlbum
        // A track's `originalTitle` is its own artist where that differs from the album's (a guest).
        let albumArtist = isTrack ? PlexMapping.nonEmpty(grandparentTitle) : isAlbum ? PlexMapping.nonEmpty(parentTitle) : nil
        let trackArtist = isTrack ? PlexMapping.nonEmpty(originalTitle) ?? albumArtist : albumArtist
        let people = PlexMapping.people(self)
        let extrasList = extras ?? (isDetail ? [] : nil)
        return MediaItem(
            id: ratingKey,
            name: title ?? "",
            sortName: PlexMapping.nonEmpty(titleSort),
            originalTitle: isTrack ? nil : PlexMapping.nonEmpty(originalTitle),
            overview: PlexMapping.nonEmpty(summary),
            kind: kind,
            seriesName: isEpisode ? PlexMapping.nonEmpty(grandparentTitle) : isSeason ? PlexMapping.nonEmpty(parentTitle) : nil,
            seriesId: isEpisode ? PlexMapping.nonEmpty(grandparentRatingKey) : isSeason ? PlexMapping.nonEmpty(parentRatingKey) : nil,
            seasonId: isEpisode ? PlexMapping.nonEmpty(parentRatingKey) : nil,
            parentIndexNumber: isEpisode || isTrack ? parentIndex : nil,
            indexNumber: isEpisode || isSeason || isTrack ? index : nil,
            productionYear: year,
            communityRating: audienceRating ?? rating,
            officialRating: PlexMapping.nonEmpty(contentRating),
            runtime: PlexMapping.milliseconds(duration) ?? PlexMapping.milliseconds(first?.duration),
            premiere: PlexMapping.day(originallyAvailableAt),
            premiereDay: DateComponents(calendarDayOf: originallyAvailableAt),
            genres: genres.isEmpty ? nil : genres.compactMap { PlexMapping.nonEmpty($0.tag) },
            taglines: PlexMapping.nonEmpty(tagline).map { [$0] },
            artwork: artwork,
            // Only an answer that lists `Image[]` says which pictures exist; a list row leaves the logo unknown.
            reportsImages: images != nil,
            userState: userState,
            width: first?.width,
            height: first?.height,
            tracks: versions.first?.tracks,
            versions: versions.isEmpty ? nil : versions,
            people: people.isEmpty ? nil : people,
            studios: PlexMapping.nonEmpty(studio).map { [NamedItem(id: $0, name: $0)] },
            recursiveItemCount: isContainer ? leafCount : nil,
            added: PlexMapping.epoch(addedAt),
            childCount: kind == .series ? childCount : nil,
            localTrailerCount: extrasList.map { $0.filter(\.isTrailer).count },
            specialFeatureCount: extrasList.map { $0.filter { !$0.isTrailer }.count },
            externalIDs: PlexMapping.externalIDs(guids),
            chapters: (chapters ?? (isDetail ? [] : nil))?.compactMap { chapter in
                guard let start = chapter.startTimeOffset else { return nil }
                // The picture's path names the media it belongs to, and the player asks with the
                // item's id, so the path travels as the tag.
                let image = PlexMapping.nonEmpty(chapter.thumb).flatMap { thumb in
                    chapter.index.map { ArtworkRef.chapter(itemID: ratingKey, index: $0, tag: thumb) }
                }
                return Chapter(index: chapter.index, start: .milliseconds(start), name: PlexMapping.nonEmpty(chapter.tag), image: image)
            },
            trickplay: PlexMapping.trickplayRenditions(media),
            albumArtist: albumArtist,
            artists: trackArtist.map { [$0] },
            albumId: isTrack ? PlexMapping.nonEmpty(parentRatingKey) : nil
        )
    }
}

extension PlexDirectoryDTO {
    /// A library section of the server `serverID`; nil for an entry without a key.
    func toMediaLibrary(serverID: String) -> MediaLibrary? {
        guard let key = PlexMapping.nonEmpty(key) else { return nil }
        let type = LibraryType(plexSection: type)
        let collectionType: String? = switch type {
        case .movies: "movies"
        case .tvshows: "tvshows"
        case .music: "music"
        default: PlexMapping.nonEmpty(self.type)
        }
        return MediaLibrary(id: PlexSectionID.libraryID(key, serverID: serverID), name: title ?? "", type: type,
                            collectionType: collectionType, artwork: ArtworkSet(), serverID: nil)
    }
}

extension PlexMediaContainerDTO {
    /// One page of a list. `totalSize` is there only when the request paged; without it the page is
    /// the whole list.
    func toPage() -> Page<MediaItem> {
        let items = metadata.map { $0.toMediaItem() }
        return Page(items: items, total: totalSize ?? items.count)
    }
}

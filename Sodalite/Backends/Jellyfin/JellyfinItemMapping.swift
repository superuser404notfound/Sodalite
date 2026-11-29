import Foundation

extension JellyfinItemDTO {
    /// The item every screen reads. The only place that knows both shapes; Emby's differences are
    /// already folded into the DTO by its decoders.
    nonisolated func toMediaItem() -> MediaItem {
        MediaItem(
            id: id,
            name: name,
            sortName: sortName,
            originalTitle: originalTitle,
            overview: overview,
            kind: MediaKind(type),
            seriesName: seriesName,
            seriesId: seriesId,
            seasonId: seasonId,
            parentIndexNumber: parentIndexNumber,
            indexNumber: indexNumber,
            productionYear: productionYear,
            communityRating: communityRating,
            criticRating: criticRating,
            officialRating: officialRating,
            runtime: runTimeTicks.map(Duration.init(jellyfinTicks:)),
            premiere: premiereDate.flatMap(ISODateParser.parse),
            premiereDay: DateComponents(calendarDayOf: premiereDate),
            ended: endDate.flatMap(ISODateParser.parse),
            seriesStatus: seriesStatus,
            genres: genres,
            taglines: taglines,
            artwork: artwork,
            reportsImages: imageTags != nil,
            userState: userData.map(UserState.init(jellyfin:)),
            width: width,
            height: height,
            mediaStreams: mediaStreams,
            mediaSources: mediaSources,
            people: people?.map(Person.init(jellyfin:)),
            // Every reader shows the name; a studio Jellyfin sent without an id keeps an empty one.
            studios: studios?.map { NamedItem(id: $0.id ?? "", name: $0.name) },
            libraryType: collectionType.flatMap(LibraryType.init(jellyfinCollectionType:)),
            canDelete: canDelete,
            recursiveItemCount: recursiveItemCount,
            isVirtual: isVirtual,
            isAudioPlaylist: isAudioPlaylist,
            serverID: serverID,
            added: dateCreated.flatMap(ISODateParser.parse),
            lastEpisodeAdded: dateLastMediaAdded.flatMap(ISODateParser.parse),
            primaryImageAspectRatio: primaryImageAspectRatio,
            childCount: childCount,
            localTrailerCount: localTrailerCount,
            specialFeatureCount: specialFeatureCount,
            remoteTrailers: remoteTrailers,
            externalIDs: externalIDs,
            chapters: chapters,
            trickplay: trickplay,
            albumArtist: albumArtist,
            artists: artists,
            albumId: albumId,
            normalizationGain: normalizationGain,
            albumNormalizationGain: albumNormalizationGain
        )
    }

    /// Jellyfin stores the English word. Only the exact spellings map to a case, the rest passes
    /// through as sent.
    nonisolated var seriesStatus: SeriesStatus? {
        status.map {
            switch $0 {
            case "Continuing": .continuing
            case "Ended": .ended
            default: .other($0)
            }
        }
    }

    /// What `ImageTags` and the borrowed tags describe. Parent backdrops are addressed through the
    /// series, so without a series id there are none, as before.
    nonisolated var artwork: ArtworkSet {
        let tags = imageTags
        return ArtworkSet(
            primary: tags?.primary.map { .item(id: id, slot: .primary, index: nil, tag: $0) },
            backdrops: (backdropImageTags ?? []).enumerated().map {
                .item(id: id, slot: .backdrop, index: $0.offset, tag: $0.element)
            },
            thumb: tags?.thumb.map { .item(id: id, slot: .thumb, index: nil, tag: $0) },
            logo: tags?.logo.map { .item(id: id, slot: .logo, index: nil, tag: $0) },
            banner: tags?.banner.map { .item(id: id, slot: .banner, index: nil, tag: $0) },
            parentBackdrops: seriesId.map { seriesID in
                (parentBackdropImageTags ?? []).enumerated().map {
                    .item(id: seriesID, slot: .backdrop, index: $0.offset, tag: $0.element)
                }
            } ?? [],
            seriesPrimary: seriesId.flatMap { seriesID in
                seriesPrimaryImageTag.map { .item(id: seriesID, slot: .primary, index: nil, tag: $0) }
            },
            albumPrimary: albumId.flatMap { albumID in
                albumPrimaryImageTag.map { .item(id: albumID, slot: .primary, index: nil, tag: $0) }
            }
        )
    }
}

extension Person {
    nonisolated init(jellyfin person: PersonInfo) {
        self.init(
            id: person.id, name: person.name, role: person.role, kind: person.type,
            artwork: person.primaryImageTag.map { .person(id: person.id, tag: $0) }
        )
    }
}

/// Decodes one item, yielding nil instead of throwing when the element is malformed (e.g. a Jellyfin
/// entry with a null Name). Jellyfin's BaseItemDto.Name is nullable, and a standard array decode is
/// all-or-nothing: one such item would throw and strand the entire grid or row. Decoding into
/// `[FailableJellyfinItemDTO]` and compact-mapping keeps the rest and drops only the bad element.
nonisolated struct FailableJellyfinItemDTO: Decodable {
    let value: JellyfinItemDTO?
    init(from decoder: Decoder) throws {
        value = try? JellyfinItemDTO(from: decoder)
    }
}

/// The items of a top-level array endpoint, dropping elements which fail to decode rather than
/// failing the whole response.
nonisolated struct LossyJellyfinItems: Decodable, Sendable {
    let elements: [JellyfinItemDTO]
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode([FailableJellyfinItemDTO].self)
        elements = raw.compactMap(\.value)
        JellyfinDecodeReport.droppedElements(raw.count - elements.count, of: raw.count)
    }

    var items: [MediaItem] { elements.map { $0.toMediaItem() } }
}

/// The `{Items, TotalRecordCount}` envelope as the server sends it.
nonisolated struct JellyfinItemsResponseDTO: Decodable, Sendable {
    let items: [JellyfinItemDTO]
    let totalRecordCount: Int

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decodeIfPresent([FailableJellyfinItemDTO].self, forKey: .items) ?? []
        items = raw.compactMap(\.value)
        // Lenient like the elements above, and for the same reason: an endpoint that answers with
        // Items but omits TotalRecordCount used to throw the entire response away over a number
        // only paging reads (Sodalite#88). Falling back to what actually arrived keeps the grid.
        totalRecordCount = try container.decodeIfPresent(Int.self, forKey: .totalRecordCount) ?? items.count
        JellyfinDecodeReport.droppedElements(raw.count - items.count, of: raw.count)
    }

    init(items: [JellyfinItemDTO], totalRecordCount: Int) {
        self.items = items
        self.totalRecordCount = totalRecordCount
    }

    var neutral: JellyfinItemsResponse {
        JellyfinItemsResponse(items: items.map { $0.toMediaItem() }, totalRecordCount: totalRecordCount)
    }
}

extension JellyfinItemDTO {
    /// The way back, for a download whose detail fetch failed: its snapshot then holds the item the
    /// page already had. Every value the app reads survives the trip except dates, which come back
    /// to the millisecond only (Jellyfin sends seven fractional digits, the stamp writes three).
    /// What the app never read off the wire (a location other than "Virtual", a media type other
    /// than an audio playlist's) does not survive at all.
    nonisolated init(snapshotOf item: MediaItem) {
        let art = item.artwork
        let hasTags = [art.primary, art.thumb, art.logo, art.banner].contains { $0 != nil }
        var providers = item.externalIDs.others
        providers["Tmdb"] = item.externalIDs.tmdb
        providers["Tvdb"] = item.externalIDs.tvdb
        providers["Imdb"] = item.externalIDs.imdb
        let premiereDate = item.premiere.map(Self.stamp) ?? item.premiereDay.flatMap { day -> String? in
            guard let year = day.year, let month = day.month, let date = day.day else { return nil }
            return String(format: "%04d-%02d-%02d", year, month, date)
        }
        self.init(
            id: item.id,
            name: item.name,
            sortName: item.sortName,
            originalTitle: item.originalTitle,
            overview: item.overview,
            type: ItemType(item.kind),
            seriesName: item.seriesName,
            seriesId: item.seriesId,
            seasonId: item.seasonId,
            parentIndexNumber: item.parentIndexNumber,
            indexNumber: item.indexNumber,
            productionYear: item.productionYear,
            communityRating: item.communityRating,
            criticRating: item.criticRating,
            officialRating: item.officialRating,
            runTimeTicks: item.runtime?.jellyfinTicks,
            premiereDate: premiereDate,
            endDate: item.ended.map(Self.stamp),
            status: item.seriesStatus.map {
                switch $0 {
                case .continuing: "Continuing"
                case .ended: "Ended"
                case .other(let word): word
                }
            },
            genres: item.genres,
            taglines: item.taglines,
            imageTags: item.reportsImages || hasTags
                ? ImageTags(primary: art.primary?.tag, backdrop: nil, thumb: art.thumb?.tag,
                            logo: art.logo?.tag, banner: art.banner?.tag)
                : nil,
            backdropImageTags: art.backdrops.isEmpty ? nil : art.backdrops.compactMap(\.tag),
            parentBackdropImageTags: art.parentBackdrops.isEmpty ? nil : art.parentBackdrops.compactMap(\.tag),
            userData: item.userState.map {
                UserItemData(
                    playbackPositionTicks: $0.position.jellyfinTicks, playCount: $0.playCount,
                    isFavorite: $0.favorite, played: $0.played, unplayedItemCount: $0.unplayedCount,
                    playedPercentage: $0.playedPercentage, lastPlayedDate: $0.lastPlayed.map(Self.stamp),
                    rating: $0.rating)
            },
            width: item.width,
            height: item.height,
            mediaStreams: item.mediaStreams,
            mediaSources: item.mediaSources,
            people: item.people?.map {
                PersonInfo(id: $0.id, name: $0.name, role: $0.role, type: $0.kind, primaryImageTag: $0.artwork?.tag)
            },
            studios: item.studios?.map { StudioInfo(id: $0.id.isEmpty ? nil : $0.id, name: $0.name) },
            collectionType: item.libraryType?.jellyfinCollectionType,
            canDelete: item.canDelete,
            recursiveItemCount: item.recursiveItemCount,
            locationType: item.isVirtual ? "Virtual" : nil,
            mediaType: item.isAudioPlaylist ? "Audio" : nil,
            serverID: item.serverID,
            dateCreated: item.added.map(Self.stamp),
            dateLastMediaAdded: item.lastEpisodeAdded.map(Self.stamp),
            primaryImageAspectRatio: item.primaryImageAspectRatio,
            childCount: item.childCount,
            localTrailerCount: item.localTrailerCount,
            specialFeatureCount: item.specialFeatureCount,
            remoteTrailers: item.remoteTrailers,
            seriesPrimaryImageTag: art.seriesPrimary?.tag,
            providerIds: providers.isEmpty ? nil : providers,
            chapters: item.chapters,
            trickplay: item.trickplay,
            albumArtist: item.albumArtist,
            artists: item.artists,
            albumId: item.albumId,
            albumPrimaryImageTag: art.albumPrimary?.tag,
            normalizationGain: item.normalizationGain,
            albumNormalizationGain: item.albumNormalizationGain
        )
    }

    private nonisolated static func stamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

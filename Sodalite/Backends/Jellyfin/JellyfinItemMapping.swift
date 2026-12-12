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
            tracks: mediaStreams?.map { $0.toMediaTrack() },
            versions: mediaSources?.map { $0.toMediaVersion() },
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
            chapters: chapters?.toChapters(itemID: id),
            trickplay: jellyfinTrickplayRenditions(trickplay),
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

    var neutral: Page<MediaItem> {
        Page(items: items.map { $0.toMediaItem() }, total: totalRecordCount)
    }
}

extension MediaLibrary {
    /// A user view off `/UserViews`, which answers with items.
    /// A library folder without a `CollectionType` is Emby's "Mixed content" library (measured on
    /// 4.10.2: `CollectionFolder`, no type). It reads as mixed, or My Media dropped it as unknown.
    init(view item: JellyfinItemDTO) {
        let collectionType = item.collectionType
            ?? (item.type == .collectionFolder ? LibraryType.mixed.jellyfinCollectionType : nil)
        self.init(id: item.id, name: item.name, collectionType: collectionType, artwork: item.artwork)
    }

    /// A library as a user view describes it. `collectionType` is Jellyfin's raw word for the kind,
    /// which Home row configs and the filter cache store.
    init(id: String, name: String, collectionType: String?, artwork: ArtworkSet = ArtworkSet(), serverID: String? = nil) {
        self.init(
            id: id, name: name,
            type: collectionType.flatMap(LibraryType.init(jellyfinCollectionType:)) ?? .unknown,
            collectionType: collectionType, artwork: artwork, serverID: serverID)
    }

    /// A library the app makes up itself (the All tiles, a collection shelf's grid).
    init(id: String, name: String, type: LibraryType, artwork: ArtworkSet = ArtworkSet(), serverID: String? = nil) {
        self.init(id: id, name: name, type: type, collectionType: type.jellyfinCollectionType,
                  artwork: artwork, serverID: serverID)
    }
}

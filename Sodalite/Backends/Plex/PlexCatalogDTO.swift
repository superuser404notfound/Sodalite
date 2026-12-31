import Foundation

// The library shapes of a Plex Media Server, as `MediaContainer` carries them. Every field is read
// leniently (`PlexDecoding.swift`): PMS writes numbers and flags as numbers, strings or 0/1 depending
// on the route and the version, and one odd field must never fail a page. A list element that does
// not decode leaves only itself out.

nonisolated extension KeyedDecodingContainer {
    func lenientDouble(forKey key: Key) -> Double? {
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return value }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            return Double(text.trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    func lenientInt64(forKey key: Key) -> Int64? {
        if let value = try? decodeIfPresent(Int64.self, forKey: key) { return value }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            return Int64(text.trimmingCharacters(in: .whitespaces))
        }
        return lenientInt(forKey: key).map(Int64.init)
    }

    /// The elements that decode, empty when the key is missing. PMS leaves a list out instead of
    /// sending it empty, and sends a lone child (`OnDeck.Metadata`) as an object.
    func plexList<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T] {
        if let list = try? decodeIfPresent([LossyElement<T>].self, forKey: key) {
            return list.compactMap(\.value)
        }
        if let single = try? decodeIfPresent(T.self, forKey: key) { return [single] }
        return []
    }
}

/// A tag of an item: a genre, a person, a country. `id` is the tag's number, which is also what a
/// filter takes (`actor=109`).
nonisolated struct PlexTagDTO: Decodable, Sendable {
    let id: String?
    let tag: String?
    let role: String?
    let thumb: String?
    /// The person across jobs, where `id` is one per job.
    let tagKey: String?

    enum CodingKeys: String, CodingKey { case id, tag, role, thumb, tagKey }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(forKey: .id)
        tag = c.lenientString(forKey: .tag)
        role = c.lenientString(forKey: .role)
        thumb = c.lenientString(forKey: .thumb)
        tagKey = c.lenientString(forKey: .tagKey)
    }
}

/// `{"id": "tmdb://603"}`.
nonisolated struct PlexGuidDTO: Decodable, Sendable {
    let id: String?

    enum CodingKeys: String, CodingKey { case id }

    init(from decoder: Decoder) throws {
        id = try decoder.container(keyedBy: CodingKeys.self).lenientString(forKey: .id)
    }
}

/// `Image[]`: `coverPoster`, `background`, `snapshot`, `clearLogo`, `backgroundSquare`, `banner`.
nonisolated struct PlexImageDTO: Decodable, Sendable {
    let type: String?
    let url: String?

    enum CodingKeys: String, CodingKey { case type, url }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.lenientString(forKey: .type)
        url = c.lenientString(forKey: .url)
    }
}

/// One track of a part. `streamType` 1 is video, 2 audio, 3 subtitle, 4 lyrics. `id` is the
/// server's number for the stream, which is how a selection addresses it.
nonisolated struct PlexStreamDTO: Decodable, Sendable {
    let id: Int?
    let streamType: Int?
    let codec: String?
    let index: Int?
    let language: String?
    let languageCode: String?
    let languageTag: String?
    let title: String?
    let displayTitle: String?
    let extendedDisplayTitle: String?
    let selected: Bool?
    let isDefault: Bool?
    let forced: Bool?
    let hearingImpaired: Bool?
    /// The provider of a subtitle search result (`OpenSubtitles`).
    let providerTitle: String?
    /// Set on an external subtitle (`/library/streams/<id>`).
    let key: String?
    let channels: Int?
    /// kbit/s.
    let bitrate: Int?
    let height: Int?
    let width: Int?
    let frameRate: Double?
    let profile: String?
    let bitDepth: Int?
    let colorTrc: String?
    let colorPrimaries: String?
    let scanType: String?
    let doviPresent: Bool?
    let doviProfile: Int?

    enum CodingKeys: String, CodingKey {
        case id, streamType, codec, index, language, languageCode, languageTag, title, displayTitle
        case extendedDisplayTitle, selected, forced, hearingImpaired, providerTitle, key, channels, bitrate, height
        case width, frameRate, profile, bitDepth, colorTrc, colorPrimaries, scanType
        case isDefault = "default"
        case doviPresent = "DOVIPresent"
        case doviProfile = "DOVIProfile"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientInt(forKey: .id)
        streamType = c.lenientInt(forKey: .streamType)
        codec = c.lenientString(forKey: .codec)
        index = c.lenientInt(forKey: .index)
        language = c.lenientString(forKey: .language)
        languageCode = c.lenientString(forKey: .languageCode)
        languageTag = c.lenientString(forKey: .languageTag)
        title = c.lenientString(forKey: .title)
        displayTitle = c.lenientString(forKey: .displayTitle)
        extendedDisplayTitle = c.lenientString(forKey: .extendedDisplayTitle)
        selected = c.lenientBool(forKey: .selected)
        isDefault = c.lenientBool(forKey: .isDefault)
        forced = c.lenientBool(forKey: .forced)
        hearingImpaired = c.lenientBool(forKey: .hearingImpaired)
        providerTitle = c.lenientString(forKey: .providerTitle)
        key = c.lenientString(forKey: .key)
        channels = c.lenientInt(forKey: .channels)
        bitrate = c.lenientInt(forKey: .bitrate)
        height = c.lenientInt(forKey: .height)
        width = c.lenientInt(forKey: .width)
        frameRate = c.lenientDouble(forKey: .frameRate)
        profile = c.lenientString(forKey: .profile)
        bitDepth = c.lenientInt(forKey: .bitDepth)
        colorTrc = c.lenientString(forKey: .colorTrc)
        colorPrimaries = c.lenientString(forKey: .colorPrimaries)
        scanType = c.lenientString(forKey: .scanType)
        doviPresent = c.lenientBool(forKey: .doviPresent)
        doviProfile = c.lenientInt(forKey: .doviProfile)
    }
}

/// One file of a version. `key` is the file's own route (`/library/parts/<id>/<stamp>/file.mkv`).
nonisolated struct PlexPartDTO: Decodable, Sendable {
    let id: Int?
    let key: String?
    let file: String?
    let size: Int64?
    /// Milliseconds.
    let duration: Int?
    let container: String?
    /// `sd` when the server holds preview thumbnails for the part (`/library/parts/<id>/indexes/sd`).
    let indexes: String?
    let streams: [PlexStreamDTO]

    enum CodingKeys: String, CodingKey {
        case id, key, file, size, duration, container, indexes
        case streams = "Stream"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientInt(forKey: .id)
        key = c.lenientString(forKey: .key)
        file = c.lenientString(forKey: .file)
        size = c.lenientInt64(forKey: .size)
        duration = c.lenientInt(forKey: .duration)
        container = c.lenientString(forKey: .container)
        indexes = c.lenientString(forKey: .indexes)
        streams = c.plexList(PlexStreamDTO.self, forKey: .streams)
    }
}

/// One version of an item (`Media`), usually one file.
nonisolated struct PlexMediaDTO: Decodable, Sendable {
    let id: String?
    /// The edition or version title an owner gave it, when there is one.
    let title: String?
    let duration: Int?
    /// kbit/s.
    let bitrate: Int?
    let width: Int?
    let height: Int?
    let container: String?
    let videoCodec: String?
    let audioCodec: String?
    let videoResolution: String?
    /// The display aspect (`1.78`), which differs from width over height for anamorphic files.
    let aspectRatio: Double?
    let parts: [PlexPartDTO]

    enum CodingKeys: String, CodingKey {
        case id, title, duration, bitrate, width, height, container, videoCodec, audioCodec, videoResolution, aspectRatio
        case parts = "Part"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(forKey: .id)
        title = c.lenientString(forKey: .title)
        duration = c.lenientInt(forKey: .duration)
        bitrate = c.lenientInt(forKey: .bitrate)
        width = c.lenientInt(forKey: .width)
        height = c.lenientInt(forKey: .height)
        container = c.lenientString(forKey: .container)
        videoCodec = c.lenientString(forKey: .videoCodec)
        audioCodec = c.lenientString(forKey: .audioCodec)
        videoResolution = c.lenientString(forKey: .videoResolution)
        aspectRatio = c.lenientDouble(forKey: .aspectRatio)
        parts = c.plexList(PlexPartDTO.self, forKey: .parts)
    }
}

/// `Chapter[]` (with `includeChapters=1`) and `Marker[]` (with `includeMarkers=1`). Offsets are
/// milliseconds. A marker's `type` is `intro`, `credits` or `commercial`.
nonisolated struct PlexChapterDTO: Decodable, Sendable {
    let id: Int?
    let index: Int?
    let tag: String?
    let type: String?
    let startTimeOffset: Int?
    let endTimeOffset: Int?
    let thumb: String?

    enum CodingKeys: String, CodingKey { case id, index, tag, type, startTimeOffset, endTimeOffset, thumb }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientInt(forKey: .id)
        index = c.lenientInt(forKey: .index)
        tag = c.lenientString(forKey: .tag)
        type = c.lenientString(forKey: .type)
        startTimeOffset = c.lenientInt(forKey: .startTimeOffset)
        endTimeOffset = c.lenientInt(forKey: .endTimeOffset)
        thumb = c.lenientString(forKey: .thumb)
    }
}

/// `Metadata`: a movie, show, season, episode, collection or extra. Only `ratingKey` is required.
nonisolated struct PlexMetadataDTO: Decodable, Sendable {
    let ratingKey: String
    let key: String?
    let guid: String?
    let type: String?
    let subtype: String?
    let extraType: Int?
    let title: String?
    let titleSort: String?
    let originalTitle: String?
    let summary: String?
    let tagline: String?
    let contentRating: String?
    let studio: String?
    let year: Int?
    let index: Int?
    let parentIndex: Int?
    let parentRatingKey: String?
    let grandparentRatingKey: String?
    let parentTitle: String?
    let grandparentTitle: String?
    let thumb: String?
    let art: String?
    let parentThumb: String?
    let grandparentThumb: String?
    let grandparentArt: String?
    /// Milliseconds.
    let duration: Int?
    /// A bare day, `2020-03-12`.
    let originallyAvailableAt: String?
    /// Epoch seconds.
    let addedAt: Int?
    let lastViewedAt: Int?
    let viewCount: Int?
    /// Milliseconds.
    let viewOffset: Int?
    let leafCount: Int?
    let viewedLeafCount: Int?
    let childCount: Int?
    let userRating: Double?
    let audienceRating: Double?
    let rating: Double?
    let images: [PlexImageDTO]?
    let genres: [PlexTagDTO]
    let roles: [PlexTagDTO]
    let directors: [PlexTagDTO]
    let writers: [PlexTagDTO]
    let producers: [PlexTagDTO]
    let guids: [PlexGuidDTO]
    let media: [PlexMediaDTO]
    /// nil when the answer was not asked for chapters.
    let chapters: [PlexChapterDTO]?
    let markers: [PlexChapterDTO]
    /// A show's next episode, with `includeOnDeck=1`.
    let onDeck: [PlexMetadataDTO]
    /// nil when the answer was not asked for extras.
    let extras: [PlexMetadataDTO]?

    enum CodingKeys: String, CodingKey {
        case ratingKey, key, guid, type, subtype, extraType, title, titleSort, originalTitle, summary
        case tagline, contentRating, studio, year, index, parentIndex, parentRatingKey, grandparentRatingKey
        case parentTitle, grandparentTitle, thumb, art, parentThumb, grandparentThumb, grandparentArt
        case duration, originallyAvailableAt, addedAt, lastViewedAt, viewCount, viewOffset, leafCount
        case viewedLeafCount, childCount, userRating, audienceRating, rating
        case images = "Image"
        case genres = "Genre"
        case roles = "Role"
        case directors = "Director"
        case writers = "Writer"
        case producers = "Producer"
        case guids = "Guid"
        case media = "Media"
        case chapters = "Chapter"
        case markers = "Marker"
        case onDeck = "OnDeck"
        case extras = "Extras"
    }

    private enum NestedKeys: String, CodingKey { case metadata = "Metadata" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let ratingKey = c.lenientString(forKey: .ratingKey), !ratingKey.isEmpty else {
            throw DecodingError.keyNotFound(CodingKeys.ratingKey, .init(codingPath: c.codingPath,
                                                                         debugDescription: "no ratingKey"))
        }
        self.ratingKey = ratingKey
        key = c.lenientString(forKey: .key)
        guid = c.lenientString(forKey: .guid)
        type = c.lenientString(forKey: .type)
        subtype = c.lenientString(forKey: .subtype)
        extraType = c.lenientInt(forKey: .extraType)
        title = c.lenientString(forKey: .title)
        titleSort = c.lenientString(forKey: .titleSort)
        originalTitle = c.lenientString(forKey: .originalTitle)
        summary = c.lenientString(forKey: .summary)
        tagline = c.lenientString(forKey: .tagline)
        contentRating = c.lenientString(forKey: .contentRating)
        studio = c.lenientString(forKey: .studio)
        year = c.lenientInt(forKey: .year)
        index = c.lenientInt(forKey: .index)
        parentIndex = c.lenientInt(forKey: .parentIndex)
        parentRatingKey = c.lenientString(forKey: .parentRatingKey)
        grandparentRatingKey = c.lenientString(forKey: .grandparentRatingKey)
        parentTitle = c.lenientString(forKey: .parentTitle)
        grandparentTitle = c.lenientString(forKey: .grandparentTitle)
        thumb = c.lenientString(forKey: .thumb)
        art = c.lenientString(forKey: .art)
        parentThumb = c.lenientString(forKey: .parentThumb)
        grandparentThumb = c.lenientString(forKey: .grandparentThumb)
        grandparentArt = c.lenientString(forKey: .grandparentArt)
        duration = c.lenientInt(forKey: .duration)
        originallyAvailableAt = c.lenientString(forKey: .originallyAvailableAt)
        addedAt = c.lenientInt(forKey: .addedAt)
        lastViewedAt = c.lenientInt(forKey: .lastViewedAt)
        viewCount = c.lenientInt(forKey: .viewCount)
        viewOffset = c.lenientInt(forKey: .viewOffset)
        leafCount = c.lenientInt(forKey: .leafCount)
        viewedLeafCount = c.lenientInt(forKey: .viewedLeafCount)
        childCount = c.lenientInt(forKey: .childCount)
        userRating = c.lenientDouble(forKey: .userRating)
        audienceRating = c.lenientDouble(forKey: .audienceRating)
        rating = c.lenientDouble(forKey: .rating)
        images = c.contains(.images) ? c.plexList(PlexImageDTO.self, forKey: .images) : nil
        genres = c.plexList(PlexTagDTO.self, forKey: .genres)
        roles = c.plexList(PlexTagDTO.self, forKey: .roles)
        directors = c.plexList(PlexTagDTO.self, forKey: .directors)
        writers = c.plexList(PlexTagDTO.self, forKey: .writers)
        producers = c.plexList(PlexTagDTO.self, forKey: .producers)
        guids = c.plexList(PlexGuidDTO.self, forKey: .guids)
        media = c.plexList(PlexMediaDTO.self, forKey: .media)
        chapters = c.contains(.chapters) ? c.plexList(PlexChapterDTO.self, forKey: .chapters) : nil
        markers = c.plexList(PlexChapterDTO.self, forKey: .markers)
        if let deck = try? c.nestedContainer(keyedBy: NestedKeys.self, forKey: .onDeck) {
            onDeck = deck.plexList(PlexMetadataDTO.self, forKey: .metadata)
        } else {
            onDeck = []
        }
        if let nested = try? c.nestedContainer(keyedBy: NestedKeys.self, forKey: .extras) {
            extras = nested.plexList(PlexMetadataDTO.self, forKey: .metadata)
        } else {
            extras = nil
        }
    }
}

/// A row of `/hubs`, `/hubs/search` or `/hubs/continueWatching`. `key` is where its items live.
nonisolated struct PlexHubDTO: Decodable, Sendable {
    let hubIdentifier: String?
    let key: String?
    let title: String?
    let type: String?
    let size: Int?
    let more: Bool?
    let metadata: [PlexMetadataDTO]

    enum CodingKeys: String, CodingKey {
        case hubIdentifier, key, title, type, size, more
        case metadata = "Metadata"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hubIdentifier = c.lenientString(forKey: .hubIdentifier)
        key = c.lenientString(forKey: .key)
        title = c.lenientString(forKey: .title)
        type = c.lenientString(forKey: .type)
        size = c.lenientInt(forKey: .size)
        more = c.lenientBool(forKey: .more)
        metadata = c.plexList(PlexMetadataDTO.self, forKey: .metadata)
    }
}

/// A `Directory`: a library section (`type`, `title`), a facet value (`key` is what the filter
/// takes, `title` what is shown) or a `firstCharacter` entry (`key` the letter, `size` its count).
nonisolated struct PlexDirectoryDTO: Decodable, Sendable {
    let key: String?
    let title: String?
    let type: String?
    let size: Int?
    let hidden: Bool?

    init(key: String?, title: String?, type: String? = nil, size: Int? = nil, hidden: Bool? = nil) {
        self.key = key
        self.title = title
        self.type = type
        self.size = size
        self.hidden = hidden
    }

    enum CodingKeys: String, CodingKey { case key, title, type, size, hidden }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(key: c.lenientString(forKey: .key), title: c.lenientString(forKey: .title),
                  type: c.lenientString(forKey: .type), size: c.lenientInt(forKey: .size),
                  hidden: c.lenientBool(forKey: .hidden))
    }
}

/// The `MediaContainer` of every library answer. `totalSize` comes only when the request named
/// `X-Plex-Container-Start` or `-Size`.
nonisolated struct PlexMediaContainerDTO: Decodable, Sendable {
    let size: Int?
    let totalSize: Int?
    let offset: Int?
    let metadata: [PlexMetadataDTO]
    let hubs: [PlexHubDTO]
    let directories: [PlexDirectoryDTO]

    enum CodingKeys: String, CodingKey {
        case size, totalSize, offset
        case metadata = "Metadata"
        case hubs = "Hub"
        case directories = "Directory"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        size = c.lenientInt(forKey: .size)
        totalSize = c.lenientInt(forKey: .totalSize)
        offset = c.lenientInt(forKey: .offset)
        metadata = c.plexList(PlexMetadataDTO.self, forKey: .metadata)
        hubs = c.plexList(PlexHubDTO.self, forKey: .hubs)
        directories = c.plexList(PlexDirectoryDTO.self, forKey: .directories)
    }
}

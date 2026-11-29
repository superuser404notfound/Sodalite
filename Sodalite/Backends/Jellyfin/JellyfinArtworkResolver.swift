import Foundation

/// The image types Jellyfin and Emby name in an image path.
nonisolated enum ImageType: String, Sendable {
    case primary = "Primary"
    case backdrop = "Backdrop"
    case thumb = "Thumb"
    case logo = "Logo"
    case banner = "Banner"

    init(_ slot: ArtworkSlot) {
        switch slot {
        case .primary: self = .primary
        case .backdrop: self = .backdrop
        case .thumb: self = .thumb
        case .logo: self = .logo
        case .banner: self = .banner
        }
    }
}

/// Turns an artwork reference into a Jellyfin (or Emby) image URL. Both servers serve the same paths.
nonisolated enum JellyfinArtworkResolver {
    static func url(for ref: ArtworkRef, base: URL, token: String?, maxWidth: Int?, maxHeight: Int?) -> URL? {
        switch ref {
        case .item(let id, let slot, let index, let tag):
            // Index 0 is the image the path without one serves, and the URLs built before artwork
            // references asked for it that way.
            let suffix = index.map { $0 > 0 ? "/\($0)" : "" } ?? ""
            return buildURL(base: base, path: "/Items/\(id)/Images/\(ImageType(slot).rawValue)\(suffix)",
                            tag: tag, maxWidth: maxWidth, maxHeight: maxHeight, token: token)
        case .person(let id, let tag):
            guard let tag else { return nil }
            return buildURL(base: base, path: "/Items/\(id)/Images/Primary",
                            tag: tag, maxWidth: maxWidth, maxHeight: maxHeight, token: token)
        case .user(let id, let tag):
            // No tag means no avatar, and the UI draws initials instead of a request that cannot succeed.
            guard let tag else { return nil }
            return buildURL(base: base, path: "/Users/\(id)/Images/Primary",
                            tag: tag, maxWidth: maxWidth, maxHeight: maxHeight, token: token)
        case .url(let url, _):
            return url
        }
    }

    /// The player builds its artwork at its own quality, without a token, and from the address as
    /// written, so a trailing slash stays. Only item images with a tag, which is all it ever asks for.
    static func playerURL(for ref: ArtworkRef?, base: String, maxWidth: Int, quality: Int) -> URL? {
        guard case .item(let id, let slot, let index, let tag?)? = ref else { return nil }
        let suffix = index.map { $0 > 0 ? "/\($0)" : "" } ?? ""
        return URL(string: "\(base)/Items/\(id)/Images/\(ImageType(slot).rawValue)\(suffix)?tag=\(tag)&maxWidth=\(maxWidth)&quality=\(quality)")
    }

    /// Manual concat (not "\(base)") so a trailing-slash baseURL doesn't double-slash (some proxies reject it); threads the token through both `api_key` (classic) and `ApiKey` (10.9+) for version coverage.
    private static func buildURL(
        base: URL,
        path: String,
        tag: String?,
        maxWidth: Int?,
        maxHeight: Int?,
        token: String?
    ) -> URL? {
        var baseString = base.absoluteString
        while baseString.hasSuffix("/") { baseString.removeLast() }

        var queryItems: [String] = []
        if let tag { queryItems.append("tag=\(tag)") }
        if let maxWidth { queryItems.append("maxWidth=\(maxWidth)") }
        if let maxHeight { queryItems.append("maxHeight=\(maxHeight)") }
        queryItems.append("quality=90")
        if let token {
            queryItems.append(JellyfinTokenQuery.queryString(token))
        }
        return URL(string: baseString + path + "?" + queryItems.joined(separator: "&"))
    }
}

extension JellyfinItem {
    /// What `ImageTags` and the borrowed tags describe. Parent backdrops are addressed through the
    /// series, so without a series id there are none, as before.
    var artwork: ArtworkSet {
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

    /// False for an item built without `ImageTags` (a series stub), where "no logo" is not known yet.
    var reportsImages: Bool { imageTags != nil }
}

extension MediaLibrary {
    /// A library as a Jellyfin user view describes it.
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

    /// A user view off `/UserViews`, which answers with items.
    init(view item: JellyfinItem) {
        self.init(id: item.id, name: item.name, collectionType: item.collectionType, artwork: item.artwork)
    }
}

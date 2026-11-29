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
        case .chapter(let itemID, let index, let tag):
            return chapterURL(itemID: itemID, index: index, tag: tag, base: base, token: token, maxWidth: maxWidth)
        case .url(let url, _):
            return url
        }
    }

    /// Built the way the player always built it. The path is appended to the address and the query
    /// goes through `URLComponents`, not the hand-assembled query the other images use.
    private static func chapterURL(itemID: String, index: Int, tag: String, base: URL, token: String?,
                                   maxWidth: Int?) -> URL? {
        var components = URLComponents(url: base.appendingPathComponent("/Items/\(itemID)/Images/Chapter/\(index)"),
                                       resolvingAgainstBaseURL: true)
        // `tag` selects the render and doubles as a cache key (task re-run invalidates it).
        var items = [URLQueryItem(name: "tag", value: tag)]
        if let maxWidth { items.append(URLQueryItem(name: "maxWidth", value: String(maxWidth))) }
        items.append(URLQueryItem(name: "quality", value: "90"))
        if let token { items += JellyfinTokenQuery.items(token) }
        components?.queryItems = items
        return components?.url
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
    init(view item: JellyfinItemDTO) {
        self.init(id: item.id, name: item.name, collectionType: item.collectionType, artwork: item.artwork)
    }
}

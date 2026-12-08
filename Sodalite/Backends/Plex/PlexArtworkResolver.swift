import Foundation

/// Plex names a picture by its path on the server (`/library/metadata/1/thumb/1796677109`; the
/// number changes when the picture does). A reference keeps that path; the URL is built when it is
/// asked for, through the server's image transcoder, sized, on the proved address.
///
/// The image loader sends no headers, so the server's token rides in the query (`X-Plex-Token`).
/// `ImageCache.key(for:)` drops it again for a Plex server's address, so a new token keeps the cache.
nonisolated enum PlexArtworkResolver {
    /// The reference for a `thumb` or `art` field: a path on the server, or a finished outside link
    /// (cast photos come from `metadata-static.plex.tv`).
    static func ref(_ raw: String?) -> ArtworkRef? {
        guard let raw, !raw.isEmpty, let url = URL(string: raw) else { return nil }
        return .url(url, expires: nil)
    }

    /// nil without a proved address and the token for it, or for a reference Plex has no picture for
    /// (people by id, user avatars by id).
    ///
    /// `minSize=1` covers the box asked for. With only a width, the height asked is 1, which gives
    /// exactly that width whatever the picture's shape (measured: 300x1 answers a poster at 300x450
    /// and a backdrop at 300x169).
    static func url(for ref: ArtworkRef, base: URL?, token: String?, maxWidth: Int?, maxHeight: Int?) -> URL? {
        let path: String
        switch ref {
        case .url(let url, _):
            if url.scheme != nil {
                // A link somewhere else is public and gets no token. One on the server itself is
                // read as its path.
                guard let base, sameOrigin(url, base) else { return url }
                path = url.path
            } else {
                path = url.absoluteString
            }
        case .item(let id, let slot, _, let tag):
            path = "/library/metadata/\(id)/\(slotName(slot))" + (tag.map { "/\($0)" } ?? "")
        case .chapter(let itemID, let index, let tag):
            // The tag is the picture's own path when the mapping had it (it names the media, which
            // is not the item); else the media id stands in the item's place.
            path = tag.hasPrefix("/library/media/") ? tag : "/library/media/\(itemID)/chapterImages/\(index)"
        case .person, .user:
            return nil
        }
        guard let base, let token, !token.isEmpty, path.hasPrefix("/") else { return nil }
        guard var components = URLComponents(url: base.appendingPathComponent("photo/:/transcode"),
                                              resolvingAgainstBaseURL: false) else { return nil }
        var query: [URLQueryItem] = [URLQueryItem(name: "url", value: path)]
        if maxWidth != nil || maxHeight != nil {
            query.append(URLQueryItem(name: "width", value: String(max(maxWidth ?? 1, 1))))
            query.append(URLQueryItem(name: "height", value: String(max(maxHeight ?? 1, 1))))
            query.append(URLQueryItem(name: "minSize", value: "1"))
            query.append(URLQueryItem(name: "upscale", value: "1"))
        } else {
            // Unsized: the transcoder still needs a box, so the picture comes at a large one.
            query.append(URLQueryItem(name: "width", value: "3840"))
            query.append(URLQueryItem(name: "height", value: "3840"))
        }
        query.append(URLQueryItem(name: "X-Plex-Token", value: token))
        components.percentEncodedQueryItems = HTTPClient.percentEncoded(query)
        guard let url = components.url else { return nil }
        ImageCacheKey.registerTokenInQuery(url, name: tokenName)
        return url
    }

    static let tokenName = "X-Plex-Token"

    /// A link on plex.tv (a profile's avatar, `https://plex.tv/users/<uuid>/avatar?c=<stamp>`).
    static func isPlexTVLink(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host == "plex.tv" || host.hasSuffix(".plex.tv")
    }

    private static func slotName(_ slot: ArtworkSlot) -> String {
        switch slot {
        case .primary, .thumb: "thumb"
        case .backdrop: "art"
        case .logo: "clearLogo"
        case .banner: "banner"
        }
    }

    private static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        a.scheme?.lowercased() == b.scheme?.lowercased() && a.host?.lowercased() == b.host?.lowercased()
            && (a.port ?? defaultPort(a)) == (b.port ?? defaultPort(b))
    }

    private static func defaultPort(_ url: URL) -> Int { url.scheme?.lowercased() == "https" ? 443 : 80 }
}

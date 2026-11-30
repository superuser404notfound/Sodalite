import Foundation

/// Silo hands out every image as a finished, signed link inside the JSON. Nothing here builds a
/// URL from an id; it reads the link and anchors a root-relative one on the server's address.
nonisolated enum SiloArtworkResolver {
    /// The reference for one `*_url` field. An empty string is Silo's "show a placeholder".
    static func ref(_ raw: String?) -> ArtworkRef? {
        guard let raw, !raw.isEmpty, let url = URL(string: raw) else { return nil }
        return .url(url, expires: nil)
    }

    /// The placeholder for one `*_thumbhash` field.
    static func placeholder(_ raw: String?) -> ArtworkPlaceholder? {
        guard let raw, !raw.isEmpty else { return nil }
        return ArtworkPlaceholder(kind: .thumbHash, hash: raw)
    }

    /// The link to load, nil for a reference that is no finished link or a relative one without an
    /// address. A resolved link is registered with the image cache, which keys it by path: the
    /// query only signs it and changes every 15 minutes or every day (Silo `images-api.md`).
    static func resolve(_ ref: ArtworkRef, base: URL?) -> URL? {
        guard case .url(let url, _) = ref else { return nil }
        let resolved: URL
        if url.scheme != nil {
            resolved = url
        } else {
            guard let base, let anchored = anchor(url, on: base) else { return nil }
            resolved = anchored
        }
        ImageCacheKey.registerSignedArtwork(resolved, serverBase: base)
        return resolved
    }

    /// Silo's links are relative to the server, so a Silo behind `https://host/silo/` serves
    /// `/api/v2/artwork/...` at `/silo/api/v2/artwork/...`. `URL(string:relativeTo:)` would replace
    /// the base's path instead.
    private static func anchor(_ relative: URL, on base: URL) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false),
              let link = URLComponents(string: relative.relativeString)
        else { return nil }
        var basePath = components.percentEncodedPath
        while basePath.hasSuffix("/") { basePath.removeLast() }
        let linkPath = link.percentEncodedPath.hasPrefix("/") ? link.percentEncodedPath : "/" + link.percentEncodedPath
        components.percentEncodedPath = basePath + linkPath
        components.percentEncodedQuery = link.percentEncodedQuery
        components.fragment = nil
        return components.url
    }
}

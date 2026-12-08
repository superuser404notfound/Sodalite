import Foundation

/// The Plex shelf. Continue Watching is `/hubs/continueWatching` and Next Up is `/library/onDeck`,
/// read by the rules Home's `PlexLibraryService` reads them by: Continue Watching keeps what has a
/// resume point (the hub also lists the next episode nobody started), Next Up keeps On Deck's
/// episodes (it also lists movies in progress). Kept apart from the app's `PlexClient` for the
/// extension's memory budget, with the same `X-Plex-*` headers.
///
/// The mirror carries the server's own token only. No refetch here: a 401 fails the read, the feed
/// falls back to its cache, and the app rewrites the slot once plex.tv has handed out a new token.
nonisolated struct PlexShelfAPI: ShelfAPI {
    let session: SharedSession
    let limit: Int
    private let urlSession: URLSession

    init(session: SharedSession, limit: Int = TopShelfFeed.rowLimit, urlSession: URLSession? = nil) {
        self.session = session
        self.limit = limit
        self.urlSession = urlSession ?? ShelfAPIs.urlSession(for: session)
    }

    func resume() async throws -> [TopShelfItem] {
        let items = try await get("hubs/continueWatching").hubs.flatMap(\.metadata)
            .filter { ($0.viewOffset ?? 0) > 0 }
            .map(\.shelfItem)
            .filter { $0.type == .movie || $0.type == .episode }
        return Array(items.prefix(max(limit, 0)))
    }

    func nextUp() async throws -> [TopShelfItem] {
        let items = try await get("library/onDeck").metadata.map(\.shelfItem).filter { $0.type == .episode }
        return Array(items.prefix(max(limit, 0)))
    }

    /// The shelf draws no Latest row; see `JellyfinShelfAPI.latest`.
    func latest() async throws -> [TopShelfItem] { [] }

    private func get(_ path: String) async throws -> PlexShelfContainer {
        var request = URLRequest(url: session.baseURL.appendingPathComponent(path))
        for (name, value) in PlexClientHeaders.headers(deviceID: session.deviceID ?? ShelfAPIs.extensionDeviceID) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(session.accessToken, forHTTPHeaderField: PlexShelfLink.tokenName)
        let (data, response) = try await urlSession.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw TopShelfHTTPError(status: http.statusCode)
        }
        return try JSONDecoder().decode(PlexShelfAnswer.self, from: data).container
    }
}

// MARK: - Links

/// A Plex picture is a path on the server, read through its image transcoder with the token in
/// the query (the home screen sends no headers). The same URL the app's `PlexArtworkResolver`
/// builds for an unsized width, so a cell asks for what a card would.
nonisolated enum PlexShelfLink {
    static let tokenName = "X-Plex-Token"
    static let transcoderPath = "/photo/:/transcode"

    static func image(_ raw: String, on base: URL, token: String) -> URL? {
        guard !raw.isEmpty, let link = URL(string: raw) else { return nil }
        let path: String
        if link.scheme != nil {
            // A link somewhere else is public and gets no token. One on the server is read as its path.
            guard sameOrigin(link, base) else { return link }
            path = link.path
        } else {
            path = raw
        }
        guard path.hasPrefix("/"), !token.isEmpty,
              var components = URLComponents(url: base.appendingPathComponent("photo/:/transcode"),
                                             resolvingAgainstBaseURL: false)
        else { return nil }
        components.queryItems = [
            URLQueryItem(name: "url", value: path),
            URLQueryItem(name: "width", value: String(ImageWidth.topShelfSource)),
            URLQueryItem(name: "height", value: "1"),
            URLQueryItem(name: "minSize", value: "1"),
            URLQueryItem(name: "upscale", value: "1"),
            URLQueryItem(name: tokenName, value: token),
        ]
        return components.url
    }

    /// The picture a transcoder URL names, nil for any other URL. Cell files are keyed by it: the
    /// URL's own path is the transcoder's for every picture, and its query carries the token.
    static func picturePath(of remote: URL) -> String? {
        guard remote.path.hasSuffix(transcoderPath) else { return nil }
        return URLComponents(url: remote, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "url" }?.value
    }

    static func carriesToken(_ url: URL) -> Bool {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == tokenName } ?? false
    }

    /// For a download whose URL carries a server token: URLSession's disk cache keys by the full
    /// URL, so the shared session would write the token into `Cache.db`.
    static let uncachedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    private static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        let port = { (url: URL) in url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return a.scheme?.lowercased() == b.scheme?.lowercased() && a.host?.lowercased() == b.host?.lowercased()
            && port(a) == port(b)
    }
}

// MARK: - DTOs

nonisolated private struct PlexShelfAnswer: Decodable {
    let container: PlexShelfContainer
    private enum CodingKeys: String, CodingKey { case container = "MediaContainer" }
}

/// `/hubs/continueWatching` answers hubs, `/library/onDeck` items. Plex leaves a list out when it is
/// empty and sends a lone child as an object, so both shapes read; an item that does not decode
/// drops out alone.
nonisolated private struct PlexShelfContainer: Decodable {
    let hubs: [PlexShelfHub]
    let metadata: [PlexShelfMetadata]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hubs = c.plexShelfList(forKey: .hub)
        metadata = c.plexShelfList(forKey: .metadata)
    }

    private enum CodingKeys: String, CodingKey {
        case hub = "Hub"
        case metadata = "Metadata"
    }
}

nonisolated private struct PlexShelfHub: Decodable {
    let metadata: [PlexShelfMetadata]

    init(from decoder: Decoder) throws {
        metadata = try decoder.container(keyedBy: CodingKeys.self).plexShelfList(forKey: .metadata)
    }

    private enum CodingKeys: String, CodingKey { case metadata = "Metadata" }
}

nonisolated private struct PlexShelfGuid: Decodable {
    let id: String?
}

/// The part of a Plex item the shelf draws.
nonisolated private struct PlexShelfMetadata: Decodable {
    let ratingKey: String
    let type: String?
    let title: String?
    let grandparentTitle: String?
    let grandparentRatingKey: String?
    let parentIndex: Int?
    let index: Int?
    /// Milliseconds, like `duration`.
    let viewOffset: Int64?
    let duration: Int64?
    /// Seconds since 1970.
    let lastViewedAt: Int64?
    let thumb: String?
    let art: String?
    let grandparentArt: String?
    let guids: [PlexShelfGuid]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let key = c.plexShelfString(.ratingKey) else {
            throw DecodingError.dataCorruptedError(forKey: .ratingKey, in: c, debugDescription: "no ratingKey")
        }
        ratingKey = key
        type = c.plexShelfString(.type)
        title = c.plexShelfString(.title)
        grandparentTitle = c.plexShelfString(.grandparentTitle)
        grandparentRatingKey = c.plexShelfString(.grandparentRatingKey)
        parentIndex = c.plexShelfInt(.parentIndex).flatMap { Int(exactly: $0) }
        index = c.plexShelfInt(.index).flatMap { Int(exactly: $0) }
        viewOffset = c.plexShelfInt(.viewOffset)
        duration = c.plexShelfInt(.duration)
        lastViewedAt = c.plexShelfInt(.lastViewedAt)
        thumb = c.plexShelfString(.thumb)
        art = c.plexShelfString(.art)
        grandparentArt = c.plexShelfString(.grandparentArt)
        guids = c.plexShelfList(forKey: .guid)
    }

    private enum CodingKeys: String, CodingKey {
        case ratingKey, type, title, grandparentTitle, grandparentRatingKey, parentIndex, index
        case viewOffset, duration, lastViewedAt, thumb, art, grandparentArt
        case guid = "Guid"
    }

    var shelfItem: TopShelfItem {
        let kind: TopShelfItemType = switch type {
        case "movie": .movie
        case "episode": .episode
        case "show": .series
        default: .unknown
        }
        let isEpisode = kind == .episode
        let ticks = { (ms: Int64) -> Int64? in
            let (value, overflow) = ms.multipliedReportingOverflow(by: 10_000)
            return ms > 0 && !overflow ? value : nil
        }
        let position = viewOffset.flatMap(ticks)
        let played = lastViewedAt.flatMap { $0 > 0 ? Self.stamp($0) : nil }
        return TopShelfItem(
            id: ratingKey,
            name: title ?? "",
            type: kind,
            seriesName: isEpisode ? grandparentTitle : nil,
            seriesId: isEpisode ? grandparentRatingKey : nil,
            parentIndexNumber: isEpisode ? parentIndex : nil,
            indexNumber: isEpisode ? index : nil,
            imageTags: nil,
            backdropImageTags: nil,
            parentBackdropImageTags: nil,
            parentThumbImageTag: nil,
            parentThumbItemId: nil,
            runTimeTicks: duration.flatMap(ticks),
            userData: position != nil || played != nil
                ? TopShelfUserData(playedPercentage: nil, playbackPositionTicks: position, lastPlayedDate: played)
                : nil,
            providerIds: providerIDs,
            // An episode's `thumb` is its still and its `art` the show's, as in `PlexItemMapping`.
            plexArtwork: TopShelfSiloArtwork(
                primary: Self.nonEmpty(thumb),
                thumb: nil,
                backdrop: isEpisode ? nil : Self.nonEmpty(art),
                parentBackdrop: isEpisode ? Self.nonEmpty(grandparentArt) ?? Self.nonEmpty(art) : nil
            )
        )
    }

    /// `tmdb://603`, `imdb://tt0133093`, `tvdb://169`, under the keys the merger reads.
    private var providerIDs: [String: String]? {
        var ids: [String: String] = [:]
        for raw in guids.compactMap(\.id) {
            guard let range = raw.range(of: "://") else { continue }
            let value = String(raw[range.upperBound...])
            guard !value.isEmpty else { continue }
            let key: String? = switch raw[..<range.lowerBound].lowercased() {
            case "tmdb": "Tmdb"
            case "imdb": "Imdb"
            case "tvdb": "Tvdb"
            default: nil
            }
            if let key, ids[key] == nil { ids[key] = value }
        }
        return ids.isEmpty ? nil : ids
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw
    }

    /// The merger orders by an ISO stamp, the shape Jellyfin and Silo send.
    private static func stamp(_ seconds: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(.iso8601)
    }
}

nonisolated private struct PlexShelfLossy<Element: Decodable>: Decodable {
    let value: Element?
    init(from decoder: Decoder) throws { value = try? Element(from: decoder) }
}

nonisolated private extension KeyedDecodingContainer {
    func plexShelfList<T: Decodable>(forKey key: Key) -> [T] {
        if let list = try? decodeIfPresent([PlexShelfLossy<T>].self, forKey: key) { return list.compactMap(\.value) }
        if let single = try? decodeIfPresent(T.self, forKey: key) { return [single] }
        return []
    }

    func plexShelfString(_ key: Key) -> String? {
        if let text = try? decodeIfPresent(String.self, forKey: key) { return text }
        if let number = try? decodeIfPresent(Int64.self, forKey: key) { return String(number) }
        return nil
    }

    /// A number out of range or in an odd shape reads nil instead of failing the item.
    func plexShelfInt(_ key: Key) -> Int64? {
        if let value = try? decodeIfPresent(Int64.self, forKey: key) { return value }
        if let text = try? decodeIfPresent(String.self, forKey: key) { return Int64(text) }
        return nil
    }
}

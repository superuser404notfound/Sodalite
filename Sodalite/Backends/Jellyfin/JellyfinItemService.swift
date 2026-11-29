import Foundation

/// `MovieCatalogQuerying` (getCollectionItems / findByProviderIDs) is inherited: resolving a replaced
/// movie needs those two and nothing else, and a narrow face keeps it testable.
protocol JellyfinItemServiceProtocol: MovieCatalogQuerying {
    func getItemDetail(userID: String, itemID: String) async throws -> MediaItem
    /// Local trailers; bare array response (not the {Items:[...]} envelope), possibly empty.
    func getLocalTrailers(userID: String, itemID: String) async throws -> [MediaItem]
    /// Extras (clips, featurettes, deleted scenes, ...); bare array response, possibly empty.
    func getSpecialFeatures(userID: String, itemID: String) async throws -> [MediaItem]
    func getSeasons(seriesID: String, userID: String) async throws -> JellyfinItemsResponse
    func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> JellyfinItemsResponse
    func getSimilarItems(itemID: String, userID: String, limit: Int) async throws -> JellyfinItemsResponse
    /// One page of a playlist in its stored order.
    func getPlaylistItems(playlistID: String, userID: String, startIndex: Int, limit: Int) async throws -> JellyfinItemsResponse
    func setFavorite(userID: String, itemID: String, isFavorite: Bool) async throws
    func setPlayed(userID: String, itemID: String, isPlayed: Bool) async throws
    /// The viewer's own rating, 0 to 10; nil clears it.
    func setRating(userID: String, itemID: String, rating: Double?) async throws
    /// Forgets the resume position, which takes the item out of Continue Watching; played state stays.
    func clearPlaybackPosition(userID: String, itemID: String) async throws
    /// Resolves a library item by TMDB id; first verified match or nil. `searchTerm` narrows the candidate set (see findByProviderIDs).
    func findByTmdbID(userID: String, tmdbID: Int, searchTerm: String?) async throws -> MediaItem?
    /// People matching a name, carrying ProviderIds so the caller can tell same-named people apart. People live in their own namespace, so an /Items search never returns them.
    func searchPersons(userID: String, name: String, limit: Int) async throws -> [MediaItem]
    func deleteItem(itemID: String) async throws
}

final class JellyfinItemService: JellyfinItemServiceProtocol {
    private let client: JellyfinClient

    init(client: JellyfinClient) {
        self.client = client
    }

    func getItemDetail(userID: String, itemID: String) async throws -> MediaItem {
        try await Self.itemDetailDTO(client: client, userID: userID, itemID: itemID).toMediaItem()
    }

    /// The detail as the server sent it, for the one caller that stores that shape: a download's
    /// snapshot.
    static func itemDetailDTO(client: JellyfinClient, userID: String, itemID: String) async throws -> JellyfinItemDTO {
        try await client.request(
            endpoint: JellyfinEndpoint.itemDetail(userID: userID, itemID: itemID),
            responseType: JellyfinItemDTO.self
        )
    }

    func getLocalTrailers(userID: String, itemID: String) async throws -> [MediaItem] {
        let response: LossyJellyfinItems = try await client.request(
            endpoint: JellyfinEndpoint.localTrailers(userID: userID, itemID: itemID),
            responseType: LossyJellyfinItems.self
        )
        return response.items
    }

    func getSpecialFeatures(userID: String, itemID: String) async throws -> [MediaItem] {
        let response: LossyJellyfinItems = try await client.request(
            endpoint: JellyfinEndpoint.specialFeatures(userID: userID, itemID: itemID),
            responseType: LossyJellyfinItems.self
        )
        return response.items
    }

    func getSeasons(seriesID: String, userID: String) async throws -> JellyfinItemsResponse {
        try await client.request(
            endpoint: JellyfinEndpoint.seasons(seriesID: seriesID, userID: userID),
            responseType: JellyfinItemsResponseDTO.self
        ).neutral
    }

    func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> JellyfinItemsResponse {
        try await client.request(
            endpoint: JellyfinEndpoint.episodes(seriesID: seriesID, seasonID: seasonID, userID: userID),
            responseType: JellyfinItemsResponseDTO.self
        ).neutral
    }

    func getSimilarItems(itemID: String, userID: String, limit: Int) async throws -> JellyfinItemsResponse {
        try await client.request(
            endpoint: JellyfinEndpoint.similarItems(itemID: itemID, userID: userID, limit: limit),
            responseType: JellyfinItemsResponseDTO.self
        ).neutral
    }

    func getPlaylistItems(playlistID: String, userID: String, startIndex: Int, limit: Int) async throws -> JellyfinItemsResponse {
        try await client.request(
            endpoint: JellyfinEndpoint.playlistItems(
                playlistID: playlistID, userID: userID, startIndex: startIndex, limit: limit),
            responseType: JellyfinItemsResponseDTO.self
        ).neutral
    }

    func getCollectionItems(userID: String, query: ItemQuery) async throws -> JellyfinItemsResponse {
        try await client.request(
            endpoint: JellyfinEndpoint.items(userID: userID, query: query),
            responseType: JellyfinItemsResponseDTO.self
        ).neutral
    }

    func findByTmdbID(userID: String, tmdbID: Int, searchTerm: String?) async throws -> MediaItem? {
        try await findByProviderIDs(
            userID: userID,
            tmdbID: tmdbID,
            tvdbID: nil,
            imdbID: nil,
            includeItemTypes: [.movie, .series],
            searchTerm: searchTerm
        )
    }

    func findByProviderIDs(
        userID: String,
        tmdbID: Int?,
        tvdbID: Int?,
        imdbID: String?,
        includeItemTypes: [ItemType],
        searchTerm: String?
    ) async throws -> MediaItem? {
        var values: [String] = []
        if let tmdbID { values.append("tmdb.\(tmdbID)") }
        if let tvdbID { values.append("tvdb.\(tvdbID)") }
        if let imdbID, !imdbID.isEmpty { values.append("imdb.\(imdbID)") }
        guard !values.isEmpty else { return nil }

        // Jellyfin has NO server-side provider-id filter (AnyProviderIdEquals is an Emby parameter; Jellyfin drops unknown query items silently). A narrow title search is the only way to get the right item into the candidate set, and every candidate is verified against the ids below, so a miss returns nil instead of an arbitrary item.
        let query = ItemQuery(
            includeItemTypes: includeItemTypes,
            limit: searchTerm == nil ? nil : candidateLimit,
            searchTerm: searchTerm,
            fields: ItemFields.minimal.adding(.providerIDs)
        )
        // Checked on the ids as sent, so a provider written in two casings still matches either value.
        let candidates = try await client.request(
            endpoint: JellyfinEndpoint.items(userID: userID, query: query),
            responseType: JellyfinItemsResponseDTO.self
        ).items
        for value in values {
            if let hit = candidates.first(where: { $0.carriesProviderID(value) }) {
                return hit.toMediaItem()
            }
        }
        return nil
    }

    func searchPersons(userID: String, name: String, limit: Int) async throws -> [MediaItem] {
        let response: JellyfinItemsResponseDTO = try await client.request(
            endpoint: JellyfinEndpoint.persons(userID: userID, searchTerm: name, limit: limit),
            responseType: JellyfinItemsResponseDTO.self
        )
        return response.neutral.items
    }

    /// Title search only narrows, it never decides: the provider-id check does. Wide enough to survive
    /// a library with several same-named entries, small enough to stay one cheap round-trip. Callers
    /// that pass no title get the full typed list instead, correct but a much heavier response.
    private var candidateLimit: Int { 25 }

    func setFavorite(userID: String, itemID: String, isFavorite: Bool) async throws {
        let endpoint: JellyfinEndpoint = isFavorite
            ? .markFavorite(userID: userID, itemID: itemID)
            : .unmarkFavorite(userID: userID, itemID: itemID)
        try await client.request(endpoint: endpoint)
    }

    func setPlayed(userID: String, itemID: String, isPlayed: Bool) async throws {
        let endpoint: JellyfinEndpoint = isPlayed
            ? .markPlayed(userID: userID, itemID: itemID)
            : .unmarkPlayed(userID: userID, itemID: itemID)
        try await client.request(endpoint: endpoint)
    }

    func setRating(userID: String, itemID: String, rating: Double?) async throws {
        // Emby stores no readable rating (see JellyfinCapabilities); a write would only
        // cost a full UserData round trip for nothing.
        guard JellyfinCapabilities.for(client.serverKind).userRating else { return }
        guard let rating else {
            try await client.request(endpoint: JellyfinEndpoint.clearUserRating(itemID: itemID, userID: userID))
            return
        }
        // Rating alone: the server writes only the fields present, so played state, position and
        // favorite stay as they are. Not `/Rating?likes=`, which stores a like as a 10 and a dislike as a 1.
        let payload = try JSONValue(jsonObject: ["Rating": min(10, max(0, rating))])
        try await client.request(endpoint: JellyfinEndpoint.updateUserItemData(itemID: itemID, userID: userID, payload: payload))
    }

    func clearPlaybackPosition(userID: String, itemID: String) async throws {
        if client.serverKind == .emby {
            try await embyWriteUserData(itemID: itemID, userID: userID, patch: ["PlaybackPositionTicks": .number(0)])
            return
        }
        let payload = try JSONValue(jsonObject: ["PlaybackPositionTicks": 0])
        try await client.request(endpoint: JellyfinEndpoint.updateUserItemData(itemID: itemID, userID: userID, payload: payload))
    }

    func deleteItem(itemID: String) async throws {
        try await client.request(endpoint: JellyfinEndpoint.deleteItem(itemID: itemID))
    }
}

extension JellyfinItemService: UserItemDataServing {
    func userData(itemID: String, userID: String) async throws -> UserItemData {
        guard client.serverKind == .emby else {
            return try await client.request(endpoint: JellyfinEndpoint.userItemData(itemID: itemID, userID: userID), responseType: UserItemData.self)
        }
        // No UserData GET on Emby; the item carries it.
        let raw = try await embyUserDataRecord(itemID: itemID, userID: userID)
        return try JSONDecoder().decode(UserItemData.self, from: JSONEncoder().encode(raw))
    }

    func updateUserData(itemID: String, userID: String, positionTicks: Int64, played: Bool, lastPlayed: Date) async throws {
        if client.serverKind == .emby {
            try await embyWriteUserData(itemID: itemID, userID: userID, patch: [
                "PlaybackPositionTicks": .number(Double(positionTicks)),
                "Played": .bool(played),
                "LastPlayedDate": .string(JellyfinDate.format(lastPlayed)),
            ])
            return
        }
        let payload = try JSONValue(jsonObject: [
            "PlaybackPositionTicks": positionTicks,
            "Played": played,
            "LastPlayedDate": JellyfinDate.format(lastPlayed),
        ])
        try await client.request(endpoint: JellyfinEndpoint.updateUserItemData(itemID: itemID, userID: userID, payload: payload))
    }
}

extension JellyfinItemService {
    /// Emby replaces the whole UserData record on every write, so the current one is read first and
    /// the patch laid over it. Favorite, play count and the rest survive that way. Not atomic: a
    /// write from another client between the read and the post is lost, which Emby's API leaves no
    /// way around.
    fileprivate func embyWriteUserData(itemID: String, userID: String, patch: [String: JSONValue]) async throws {
        let current = try await embyUserDataRecord(itemID: itemID, userID: userID)
        let payload = EmbyItemUserData.merged(current, patch: patch)
        try await client.request(endpoint: JellyfinEndpoint.embyUpdateUserData(itemID: itemID, userID: userID, payload: payload))
    }
}

extension JellyfinItemService {
    /// The record off a slim item query, not the detail route: UserData rides on every item, and
    /// the detail carries streams, people and chapters nobody reads here.
    fileprivate func embyUserDataRecord(itemID: String, userID: String) async throws -> [String: JSONValue] {
        var query = ItemQuery(fields: .minimal)
        query.ids = [itemID]
        let response = try await client.request(
            endpoint: JellyfinEndpoint.items(userID: userID, query: query),
            responseType: EmbyItemsUserData.self
        )
        guard let item = response.items.first else { throw APIError.httpError(statusCode: 404, data: nil) }
        return item.raw
    }
}

nonisolated struct EmbyItemsUserData: Decodable, Sendable {
    let items: [EmbyItemUserData]
    enum CodingKeys: String, CodingKey { case items = "Items" }
}

/// An item's `UserData` kept as raw JSON, so an Emby write can send back every field it got.
nonisolated struct EmbyItemUserData: Decodable, Sendable {
    let raw: [String: JSONValue]

    enum CodingKeys: String, CodingKey { case userData = "UserData" }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        raw = try container.decodeIfPresent([String: JSONValue].self, forKey: .userData) ?? [:]
    }

    init(raw: [String: JSONValue]) { self.raw = raw }

    /// `PlayedPercentage` is derived from the position, so a stale one is dropped when the
    /// position changes; the server works it out again.
    static func merged(_ current: [String: JSONValue], patch: [String: JSONValue]) -> JSONValue {
        var out = current
        if patch["PlaybackPositionTicks"] != nil { out["PlayedPercentage"] = nil }
        for (key, value) in patch { out[key] = value }
        return .object(out)
    }
}

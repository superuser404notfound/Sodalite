import Foundation
@testable import Sodalite

/// One builder for the items tests need, in neutral values. It goes through the decoder a server
/// response takes, so an item built here is one a real fetch could have produced.
enum MediaItemFixture {
    static func item(
        id: String = "item",
        name: String = "Item",
        kind: MediaKind = .movie,
        serverID: String? = nil,
        seriesID: String? = nil,
        seriesName: String? = nil,
        seasonID: String? = nil,
        seasonNumber: Int? = nil,
        number: Int? = nil,
        productionYear: Int? = nil,
        runtime: Duration? = nil,
        userState: UserState? = nil,
        artwork: ArtworkSet = ArtworkSet(),
        externalIDs: ExternalIDs = .none,
        genres: [String]? = nil,
        studios: [String]? = nil,
        premiere: Date? = nil,
        added: Date? = nil,
        lastEpisodeAdded: Date? = nil,
        mediaSources: [MediaSource]? = nil
    ) -> JellyfinItem {
        var json: [String: Any] = ["Id": id, "Name": name, "Type": ItemType(kind).rawValue]
        json["ServerId"] = serverID
        json["SeriesId"] = seriesID
        json["SeriesName"] = seriesName
        json["SeasonId"] = seasonID
        json["ParentIndexNumber"] = seasonNumber
        json["IndexNumber"] = number
        json["ProductionYear"] = productionYear
        json["RunTimeTicks"] = runtime?.jellyfinTicks
        if let userState {
            var data: [String: Any] = [
                "Played": userState.played, "IsFavorite": userState.favorite,
                "PlaybackPositionTicks": userState.position.jellyfinTicks, "PlayCount": userState.playCount,
            ]
            data["PlayedPercentage"] = userState.playedPercentage
            data["LastPlayedDate"] = userState.lastPlayed.map(stamp)
            data["Rating"] = userState.rating
            data["UnplayedItemCount"] = userState.unplayedCount
            json["UserData"] = data
        }
        var tags: [String: String] = [:]
        tags["Primary"] = artwork.primary?.tag
        tags["Thumb"] = artwork.thumb?.tag
        tags["Logo"] = artwork.logo?.tag
        tags["Banner"] = artwork.banner?.tag
        if !tags.isEmpty { json["ImageTags"] = tags }
        if !artwork.backdrops.isEmpty { json["BackdropImageTags"] = artwork.backdrops.compactMap(\.tag) }
        if !artwork.parentBackdrops.isEmpty { json["ParentBackdropImageTags"] = artwork.parentBackdrops.compactMap(\.tag) }
        json["SeriesPrimaryImageTag"] = artwork.seriesPrimary?.tag
        if case .item(let albumID, _, _, let tag)? = artwork.albumPrimary {
            json["AlbumId"] = albumID
            json["AlbumPrimaryImageTag"] = tag
        }
        var providers = externalIDs.others
        providers["Tmdb"] = externalIDs.tmdb
        providers["Tvdb"] = externalIDs.tvdb
        providers["Imdb"] = externalIDs.imdb
        if !providers.isEmpty { json["ProviderIds"] = providers }
        json["Genres"] = genres
        json["Studios"] = studios?.map { ["Name": $0] }
        json["PremiereDate"] = premiere.map(stamp)
        json["DateCreated"] = added.map(stamp)
        json["DateLastMediaAdded"] = lastEpisodeAdded.map(stamp)
        if let mediaSources {
            json["MediaSources"] = mediaSources.map { source in
                (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(source))) ?? [:]
            }
        }
        // A fixture that does not decode is a broken test, not a case to handle.
        let data = try! JSONSerialization.data(withJSONObject: json)
        return try! JSONDecoder().decode(JellyfinItem.self, from: data)
    }

    /// The shape Jellyfin writes, seven fractional digits.
    private static func stamp(_ date: Date) -> String {
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let millis = date.formatted(style)
        return millis.replacingOccurrences(of: "Z", with: "0000Z")
    }
}

import Foundation
@testable import Sodalite

/// One builder for the items tests need, in neutral values, shaped like an item a fetch produces:
/// the day a premiere names is its UTC day, and an item with any image tag reports its images.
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
    ) -> MediaItem {
        MediaItem(
            id: id, name: name, kind: kind,
            seriesName: seriesName, seriesId: seriesID, seasonId: seasonID,
            parentIndexNumber: seasonNumber, indexNumber: number, productionYear: productionYear,
            runtime: runtime, premiere: premiere,
            premiereDay: premiere.map { Calendar.utc.dateComponents([.year, .month, .day], from: $0) },
            genres: genres,
            artwork: artwork,
            reportsImages: [artwork.primary, artwork.thumb, artwork.logo, artwork.banner].contains { $0 != nil },
            userState: userState,
            mediaSources: mediaSources,
            studios: studios?.map { NamedItem(id: "", name: $0) },
            serverID: serverID, added: added, lastEpisodeAdded: lastEpisodeAdded,
            externalIDs: externalIDs,
            albumId: artwork.albumPrimary.flatMap {
                if case .item(let albumID, _, _, _) = $0 { albumID } else { nil }
            }
        )
    }
}

private extension Calendar {
    /// A server stamp is written in UTC, so that is the day it names.
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
}

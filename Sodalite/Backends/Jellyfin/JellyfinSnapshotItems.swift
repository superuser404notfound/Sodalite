import Foundation

/// The items of a version 1 download snapshot, which every build up to 1.1.1 wrote as Jellyfin's
/// own item JSON. Read only; nothing writes this shape any more.
nonisolated struct JellyfinSnapshotItems: Decodable {
    let item: MediaItem
    let series: MediaItem?
    let season: MediaItem?

    private enum CodingKeys: String, CodingKey {
        case item, series, season
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        item = try container.decode(JellyfinItemDTO.self, forKey: .item).toMediaItem()
        series = try container.decodeIfPresent(JellyfinItemDTO.self, forKey: .series)?.toMediaItem()
        season = try container.decodeIfPresent(JellyfinItemDTO.self, forKey: .season)?.toMediaItem()
    }
}

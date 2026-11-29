import Foundation

/// A download snapshot written before version 3, read only; nothing writes these shapes any more.
///
/// Version 1 (every build up to 1.1.1) holds Jellyfin's own item JSON. Version 2 holds `MediaItem`
/// in its own shape, except that its tracks, versions, chapters and trickplay were still Jellyfin's
/// types, under the keys `mediaStreams`, `mediaSources`, `chapters` and `trickplay`. Both keep the
/// source as the PlaybackInfo source JSON.
nonisolated struct JellyfinLegacySnapshot {
    let item: MediaItem
    let series: MediaItem?
    let season: MediaItem?
    let source: MediaVersion

    private enum CodingKeys: String, CodingKey {
        case item, series, season, source
    }

    init(from decoder: Decoder, version: Int) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        source = try container.decode(JellyfinMediaSourceDTO.self, forKey: .source).toMediaVersion()
        if version == 1 {
            item = try container.decode(JellyfinItemDTO.self, forKey: .item).toMediaItem()
            series = try container.decodeIfPresent(JellyfinItemDTO.self, forKey: .series)?.toMediaItem()
            season = try container.decodeIfPresent(JellyfinItemDTO.self, forKey: .season)?.toMediaItem()
        } else {
            item = try Self.version2Item(container.superDecoder(forKey: .item))
            series = try Self.presentVersion2Item(container, forKey: .series)
            season = try Self.presentVersion2Item(container, forKey: .season)
        }
    }

    private enum Version2PlaybackKeys: String, CodingKey {
        case mediaStreams, mediaSources, chapters, trickplay
    }

    private static func presentVersion2Item(_ container: KeyedDecodingContainer<CodingKeys>,
                                            forKey key: CodingKeys) throws -> MediaItem? {
        guard container.contains(key), try !container.decodeNil(forKey: key) else { return nil }
        return try version2Item(container.superDecoder(forKey: key))
    }

    private static func version2Item(_ decoder: Decoder) throws -> MediaItem {
        var item = try MediaItem(from: decoder, readsPlaybackFields: false)
        let old = try decoder.container(keyedBy: Version2PlaybackKeys.self)
        item.tracks = old.lossyList(JellyfinMediaStreamDTO.self, forKey: .mediaStreams)?.map { $0.toMediaTrack() }
        item.versions = old.lossyList(JellyfinMediaSourceDTO.self, forKey: .mediaSources)?.map { $0.toMediaVersion() }
        item.chapters = old.lossyList(JellyfinChapterDTO.self, forKey: .chapters)?.toChapters(itemID: item.id)
        item.trickplay = jellyfinTrickplayRenditions(
            old.lenient([String: [String: JellyfinTrickplayDTO]].self, forKey: .trickplay))
        return item
    }
}

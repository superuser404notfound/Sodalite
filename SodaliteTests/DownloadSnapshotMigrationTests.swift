import AetherEngine
import Foundation
import Testing
@testable import Sodalite

/// `snapshot.json` is the only copy of an item's metadata a download has offline. 1.1.1 wrote it as
/// Jellyfin's own item JSON without a version (v1); this build writes the neutral `MediaItem` under
/// version 2. Both have to open.
@Suite("Download snapshot migration")
@MainActor
struct DownloadSnapshotMigrationTests {
    private final class BundleToken {}

    /// Written by the encoder at 4bc00e52 (1.1.1's shape) from the server JSON below, for a
    /// transcoded episode with a resume position, through `DownloadPlanner` as a real download is.
    private func v1Data() throws -> Data {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "download-snapshot-v1", withExtension: "json"))
        return try Data(contentsOf: url)
    }

    private func fresh(_ json: String) throws -> MediaItem {
        try JSONDecoder().decode(JellyfinItemDTO.self, from: Data(json.utf8)).toMediaItem()
    }

    @Test func v1SnapshotOpensAsMediaItems() throws {
        let snapshot = try JSONDecoder().decode(DownloadSnapshot.self, from: v1Data())
        #expect(snapshot.version == 1)
        let item = snapshot.item
        #expect(item.name == "The Long Night")
        #expect(item.kind == .episode)
        #expect(item.seriesName == "Game of Thrones")
        #expect(item.seriesId == "ser-got")
        #expect(item.seasonId == "sea-got-8")
        #expect(item.parentIndexNumber == 8)
        #expect(item.indexNumber == 3)
        #expect(item.runtime == .seconds(4938))
        #expect(item.userState?.position == Duration(jellyfinTicks: 18_234_560_000))
        #expect(item.artwork.primary?.tag == "eptag1")
        #expect(item.artwork.parentBackdrops.map(\.tag) == ["bdtag1", "bdtag2"])
        #expect(item.externalIDs.tmdb == "1551827")
        #expect(item.externalIDs.tvdb == "6779390")
        #expect(item.externalIDs.imdb == "tt6027916")
        // v1 holds Jellyfin's `{"Name","Id"}` studios; they come in through the item DTO.
        #expect(item.studios == [NamedItem(id: "st-hbo", name: "HBO")])
        #expect(snapshot.series?.name == "Game of Thrones")
        #expect(snapshot.series?.artwork.logo?.tag == "logotag")
        #expect(snapshot.season?.indexNumber == 8)

        #expect(item == (try fresh(Self.episode)))
        #expect(snapshot.series == (try fresh(Self.series)))
        #expect(snapshot.season == (try fresh(Self.season)))
    }

    /// What the offline player read from this file at 4bc00e52, captured there with the same
    /// manifest.
    @Test func v1SnapshotSourceStillPlaysOffline() throws {
        let snapshot = try JSONDecoder().decode(DownloadSnapshot.self, from: v1Data())
        var manifest = DownloadManifest(itemID: "ep-0803", seriesID: "ser-got", seasonID: "sea-got-8",
                                        quality: .mbps4, route: .transcode, mediaSourceID: "ms-0803",
                                        audioStreamIndex: 1, playSessionID: "ps-77", state: .complete,
                                        createdAt: Date(timeIntervalSinceReferenceDate: 0))
        manifest.mediaFileName = "media.mp4"
        manifest.subtitleFiles = [3: "sub-3.subrip", 5: "sub-5.srt"]
        manifest.progress.positionTicks = 18_234_560_000
        let local = DownloadedItem(manifest: manifest, snapshot: snapshot, directory: URL(fileURLWithPath: "/dl/ep-0803"))

        let plan = try #require(LocalPlaybackPlan.make(local, startFromBeginning: false))
        #expect(plan.url == URL(fileURLWithPath: "/dl/ep-0803/media.mp4"))
        #expect(plan.subtitleMethod == .transcode)
        #expect(plan.startTicks == 18_234_560_000)
        let streams = try #require(plan.source.mediaStreams)
        #expect(streams.map(\.index) == [0, 1, 3, 5])
        #expect(streams.map(\.type) == [.video, .audio, .subtitle, .subtitle])
        #expect(streams.map(\.codec) == ["hevc", "eac3", "subrip", "srt"])
        #expect(streams.map(\.language) == [nil, "eng", "eng", "ger"])
        #expect(streams.map(\.isExternal) == [nil, nil, nil, true])

        let subtitles = PlayerViewModel.externalSubtitleDescriptors(
            streams: streams.filter { $0.type == .subtitle }, playMethod: plan.subtitleMethod
        ) { local.subtitleURL(forStream: $0.index) }
        #expect(subtitles.descriptors.map(\.url.path) == ["/dl/ep-0803/sub-3.subrip", "/dl/ep-0803/sub-5.srt"])
        #expect(subtitles.descriptors.map(\.language) == ["eng", "ger"])
        #expect(subtitles.descriptors.map(\.isForced) == [false, true])
        #expect(subtitles.descriptors.map(\.formatHint) == ["subrip", "srt"])
        #expect(subtitles.mapping == [3: 100_000, 5: 100_001])
    }

    @Test func newSnapshotsWriteVersion2AndRoundTrip() throws {
        let old = try JSONDecoder().decode(DownloadSnapshot.self, from: v1Data())
        let snapshot = DownloadSnapshot(item: old.item, series: old.series, season: old.season, source: old.source)
        #expect(snapshot.version == 2)
        let data = try JSONEncoder().encode(snapshot)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["version", "item", "series", "season", "source"])
        #expect(json["version"] as? Int == 2)
        let item = try #require(json["item"] as? [String: Any])
        #expect(Set(item.keys) == Self.encodedEpisodeKeys)
        // A studio is stored under the app's own keys, not Jellyfin's `Id`/`Name`.
        let studios = try #require(item["studios"] as? [[String: Any]])
        #expect(studios.map { Set($0.keys) } == [["id", "name"]])
        let userState = try #require(item["userState"] as? [String: Any])
        #expect(userState["lastPlayedWithoutZone"] as? Bool == false)

        let back = try JSONDecoder().decode(DownloadSnapshot.self, from: data)
        #expect(back.version == 2)
        #expect(back.item == old.item)
        #expect(back.series == old.series)
        #expect(back.season == old.season)
        let sorted = JSONEncoder()
        sorted.outputFormatting = .sortedKeys
        #expect(try sorted.encode(back.source) == sorted.encode(old.source))
        // Re-encoding a version 1 snapshot writes it as version 2, never as a v1 file with v2 content.
        let reencoded = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        #expect(reencoded["version"] as? Int == 2)
    }

    /// Every stored field of `MediaItem`, which is what its synthesized `Codable` writes. With v2
    /// this is a format on disk: a field renamed or removed here strands every download made
    /// before, so a change has to come with a snapshot version bump.
    @Test func mediaItemStoredFieldsArePinned() {
        let item = MediaItem(id: "x", name: "x", kind: .movie)
        #expect(Mirror(reflecting: item).children.compactMap(\.label) == Self.mediaItemFields)
        #expect(Mirror(reflecting: UserState(played: false, favorite: false, position: .zero, playedPercentage: nil,
                                             playCount: 0, lastPlayed: nil, rating: nil, unplayedCount: nil))
            .children.compactMap(\.label) == Self.userStateFields)
        #expect(Mirror(reflecting: ArtworkSet()).children.compactMap(\.label) == [
            "primary", "backdrops", "thumb", "logo", "banner", "parentBackdrops", "seriesPrimary", "albumPrimary", "placeholders",
        ])
        #expect(Mirror(reflecting: ExternalIDs()).children.compactMap(\.label) == ["tmdb", "tvdb", "imdb", "others"])
    }

    @Test func aVersion1SnapshotIsNeverRewritten() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapshotMigration-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DownloadPaths(root: root)
        let dir = paths.itemDirectory(serverID: "srv", userID: "usr", itemID: "ep-0803")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let original = try v1Data()
        try original.write(to: dir.appendingPathComponent(DownloadPaths.snapshotName))
        let manifest = DownloadManifest(itemID: "ep-0803", seriesID: "ser-got", seasonID: "sea-got-8",
                                        quality: .mbps4, route: .transcode, mediaSourceID: "ms-0803",
                                        audioStreamIndex: 1, playSessionID: nil, state: .complete,
                                        createdAt: Date(timeIntervalSinceReferenceDate: 0))
        try JSONEncoder().encode(manifest).write(to: dir.appendingPathComponent(DownloadPaths.manifestName))

        let store = DownloadStore(paths: paths)
        store.activate(ProfileKey(serverID: "srv", userID: "usr"))
        #expect(store.item("ep-0803")?.snapshot.item.name == "The Long Night")
        try store.update(itemID: "ep-0803") { $0.progress.positionTicks = 1 }

        #expect(try Data(contentsOf: dir.appendingPathComponent(DownloadPaths.snapshotName)) == original)
    }

    // MARK: - Fixtures

    /// The keys the fixture's episode writes under version 2: every field it has a value for.
    static let encodedEpisodeKeys: Set<String> = [
        "added", "artwork", "canDelete", "chapters", "communityRating", "externalIDs", "genres", "height",
        "id", "indexNumber", "isAudioPlaylist", "isVirtual", "kind", "name", "officialRating",
        "originalTitle", "overview", "parentIndexNumber", "people", "premiere", "premiereDay",
        "primaryImageAspectRatio", "productionYear", "reportsImages", "runtime", "seasonId", "seriesId",
        "seriesName", "serverID", "sortName", "studios", "taglines", "userState", "width",
    ]

    static let mediaItemFields: [String] = [
        "id", "name", "sortName", "originalTitle", "overview", "kind", "seriesName", "seriesId", "seasonId",
        "parentIndexNumber", "indexNumber", "productionYear", "communityRating", "criticRating",
        "officialRating", "runtime", "premiere", "premiereDay", "ended", "seriesStatus", "genres",
        "taglines", "artwork", "reportsImages", "userState", "width", "height", "mediaStreams",
        "mediaSources", "people", "studios", "libraryType", "canDelete", "recursiveItemCount", "isVirtual",
        "isAudioPlaylist", "serverID", "added", "lastEpisodeAdded", "primaryImageAspectRatio", "childCount",
        "localTrailerCount", "specialFeatureCount", "remoteTrailers", "externalIDs", "chapters", "trickplay",
        "albumArtist", "artists", "albumId", "normalizationGain", "albumNormalizationGain",
    ]

    static let userStateFields: [String] = [
        "played", "favorite", "position", "playedPercentage", "playCount", "lastPlayed", "rating",
        "unplayedCount", "lastPlayedWithoutZone",
    ]

    /// The server JSON the fixture was captured from.
    static let episode = #"{"Name":"The Long Night","OriginalTitle":"The Long Night","ServerId":"srv-a1","Id":"ep-0803","Etag":"x","DateCreated":"2024-02-11T09:14:27.1234567Z","CanDelete":true,"SortName":"0008 - 0003 - The Long Night","PremiereDate":"2019-04-28T00:00:00.0000000Z","OfficialRating":"TV-MA","Overview":"The battle for Winterfell.","Taglines":[],"Genres":["Drama","Fantasy"],"CommunityRating":7.9,"RunTimeTicks":49380000000,"ProductionYear":2019,"IndexNumber":3,"ParentIndexNumber":8,"ProviderIds":{"Tvdb":"6779390","Imdb":"tt6027916","Tmdb":"1551827"},"IsFolder":false,"Type":"Episode","Studios":[{"Name":"HBO","Id":"st-hbo"}],"People":[{"Name":"Kit Harington","Id":"p-kit","Role":"Jon Snow","Type":"Actor","PrimaryImageTag":"ptag1"}],"UserData":{"PlaybackPositionTicks":18234560000,"PlayCount":0,"IsFavorite":false,"LastPlayedDate":"2026-11-02T20:41:13.4567891Z","Played":false,"Key":"k"},"SeriesName":"Game of Thrones","SeriesId":"ser-got","SeasonId":"sea-got-8","PrimaryImageAspectRatio":1.7777777777777777,"SeriesPrimaryImageTag":"sptag","SeasonName":"Season 8","Width":1920,"Height":1080,"ImageTags":{"Primary":"eptag1"},"BackdropImageTags":[],"ParentBackdropItemId":"ser-got","ParentBackdropImageTags":["bdtag1","bdtag2"],"ParentLogoItemId":"ser-got","ParentLogoImageTag":"logotag","ParentThumbItemId":"ser-got","ParentThumbImageTag":"thumbtag","LocationType":"FileSystem","MediaType":"Video","ImageBlurHashes":{"Primary":{"eptag1":"LEHV6nWB2yk8pyo0adR*.7kCMdnj"}},"Chapters":[{"StartPositionTicks":0,"Name":"Chapter 1"},{"StartPositionTicks":6000000000,"Name":"Chapter 2","ImageTag":"chtag"}]}"#

    static let series = #"{"Name":"Game of Thrones","ServerId":"srv-a1","Id":"ser-got","DateCreated":"2023-12-01T10:00:00.0000000Z","SortName":"Game of Thrones","PremiereDate":"2011-04-17T00:00:00.0000000Z","EndDate":"2019-05-19T00:00:00.0000000Z","OfficialRating":"TV-MA","Overview":"Seven noble families fight for control.","Genres":["Drama","Fantasy","Action & Adventure"],"CommunityRating":8.4,"RunTimeTicks":36000000000,"ProductionYear":2011,"ProviderIds":{"Tmdb":"1399","Imdb":"tt0944947","Tvdb":"121361"},"IsFolder":true,"Type":"Series","Status":"Ended","UserData":{"PlaybackPositionTicks":0,"PlayCount":0,"IsFavorite":true,"Played":false,"UnplayedItemCount":4,"Key":"k"},"ChildCount":8,"RecursiveItemCount":73,"ImageTags":{"Primary":"sptag","Logo":"logotag","Thumb":"thumbtag","Banner":"bantag"},"BackdropImageTags":["bdtag1","bdtag2"],"LocationType":"FileSystem"}"#

    static let season = #"{"Name":"Season 8","ServerId":"srv-a1","Id":"sea-got-8","SortName":"Season 0008","PremiereDate":"2019-04-14T00:00:00.0000000Z","ProductionYear":2019,"IndexNumber":8,"IsFolder":true,"Type":"Season","UserData":{"PlaybackPositionTicks":0,"PlayCount":0,"IsFavorite":false,"Played":false,"UnplayedItemCount":4,"Key":"k"},"SeriesName":"Game of Thrones","SeriesId":"ser-got","ChildCount":6,"ImageTags":{"Primary":"seatag"},"BackdropImageTags":[],"ParentBackdropItemId":"ser-got","ParentBackdropImageTags":["bdtag1","bdtag2"],"LocationType":"FileSystem"}"#
}

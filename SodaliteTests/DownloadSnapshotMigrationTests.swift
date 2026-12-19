import AetherEngine
import Foundation
import Testing
@testable import Sodalite

/// `snapshot.json` is the only copy of an item's metadata a download has offline. 1.1.1 wrote it as
/// Jellyfin's own item JSON without a version (v1); release/1.2 builds before the playback types
/// wrote `MediaItem` with Jellyfin's stream, source, chapter and trickplay shapes inside (v2); this
/// build writes the Domain types under version 3. All three have to open.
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

    /// Written by the encoder at 826deff8 from the server JSON in `Self.v2Episode` and friends,
    /// through `DownloadPlanner` at the 4 Mbit/s rung with the Spanish audio picked.
    private func v2Data() throws -> Data {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "download-snapshot-v2", withExtension: "json"))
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
        #expect(plan.startPosition == Duration(jellyfinTicks: 18_234_560_000))
        #expect(plan.source.id == "ms-0803")
        #expect(plan.source.container == "mkv")
        let streams = try #require(plan.source.tracks)
        #expect(streams.map(\.index) == [0, 1, 3, 5])
        #expect(streams.map(\.kind) == [.video, .audio, .subtitle, .subtitle])
        #expect(streams.map(\.codec) == ["hevc", "eac3", "subrip", "srt"])
        #expect(streams.map(\.language) == [nil, "eng", "eng", "ger"])
        #expect(streams.map(\.isExternal) == [nil, nil, nil, true])
        #expect(streams[0].dynamicRange == .other("SDR"))

        let subtitles = PlayerViewModel.externalSubtitleDescriptors(
            streams: streams.filter { $0.kind == .subtitle }, playMethod: plan.subtitleMethod
        ) { local.subtitleURL(forStream: $0.index) }
        #expect(subtitles.descriptors.map(\.url.path) == ["/dl/ep-0803/sub-3.subrip", "/dl/ep-0803/sub-5.srt"])
        #expect(subtitles.descriptors.map(\.language) == ["eng", "ger"])
        #expect(subtitles.descriptors.map(\.isForced) == [false, true])
        #expect(subtitles.descriptors.map(\.formatHint) == ["subrip", "srt"])
        #expect(subtitles.mapping == [3: 100_000, 5: 100_001])
    }

    @Test func v2SnapshotOpensWithTracksAndChapters() throws {
        let snapshot = try JSONDecoder().decode(DownloadSnapshot.self, from: v2Data())
        #expect(snapshot.version == 2)
        let item = snapshot.item
        #expect(item.name == "Pilot")
        #expect(item.runtime == .seconds(3480))
        #expect(item.userState?.position == Duration(jellyfinTicks: 12_345_678_901))
        #expect(item == (try fresh(Self.v2Episode)))
        #expect(snapshot.series == (try fresh(Self.v2Series)))
        #expect(snapshot.season == (try fresh(Self.v2Season)))

        let tracks = try #require(item.tracks)
        #expect(tracks.map(\.index) == [0, 1, 2, 3, 4])
        #expect(tracks[0].dynamicRange == .dolbyVision)
        #expect(tracks[0].dvProfile == 8)
        #expect(tracks[3].isHearingImpaired == true)
        let version = try #require(item.version(id: "ms-0101"))
        #expect(version.tracks == tracks)
        #expect(version.size == 7_800_000_000)
        #expect(!version.isDiscFolder)
        #expect(item.selectableVersions.map(\.id) == ["ms-0101"])

        let chapters = try #require(item.chapters)
        #expect(chapters.map(\.start) == [.zero, .seconds(300), .seconds(150)])
        #expect(chapters.map(\.name) == ["Opening", "The Lab", "Out of order"])
        #expect(chapters.map(\.image) == [nil, .chapter(itemID: "ep-0101", index: 1, tag: "chtag1"),
                                          .chapter(itemID: "ep-0101", index: 2, tag: "chtag2")])
        let renditions = try #require(item.trickplay?["ms-0101"])
        #expect(renditions.map(\.width) == [320, 480])
        #expect(renditions.map(\.interval) == [.seconds(10), .seconds(10)])
        #expect(TrickplayTileSet(trickplay: item.trickplay, mediaSourceID: "ms-0101", targetWidth: 320)?.width == 320)

        #expect(snapshot.source.id == "ms-0101")
        #expect(snapshot.source.path == "/media/tv/Breaking Bad/S01E01.mkv")
        #expect(snapshot.source.bitrate == 21_000_000)
        #expect(snapshot.source.tracks?.map(\.index) == [0, 2, 3, 4])
    }

    /// What the offline player reads from the v2 file. That is the picked audio, both text subtitles
    /// as sidecars keyed by track index, and the resume point.
    @Test func v2SnapshotSubtitleSidecarsResolve() throws {
        let snapshot = try JSONDecoder().decode(DownloadSnapshot.self, from: v2Data())
        var manifest = DownloadManifest(itemID: "ep-0101", seriesID: "ser-bb", seasonID: "sea-bb-1",
                                        quality: .mbps4, route: .transcode, mediaSourceID: "ms-0101",
                                        audioStreamIndex: 2, playSessionID: "ps-9", state: .complete,
                                        createdAt: Date(timeIntervalSinceReferenceDate: 0))
        manifest.mediaFileName = "media.mp4"
        manifest.subtitleFiles = [3: "sub-3.subrip", 4: "sub-4.srt"]
        manifest.progress.positionTicks = 12_345_678_901
        let local = DownloadedItem(manifest: manifest, snapshot: snapshot, directory: URL(fileURLWithPath: "/dl/ep-0101"))

        let plan = try #require(LocalPlaybackPlan.make(local, startFromBeginning: false))
        #expect(plan.startPosition == Duration(jellyfinTicks: 12_345_678_901))
        #expect(plan.subtitleMethod == .transcode)
        let tracks = try #require(plan.source.tracks)
        #expect(tracks.filter { $0.kind == .audio }.map(\.index) == [2])
        #expect(tracks.filter { $0.kind == .audio }.map(\.language) == ["spa"])

        let subtitles = PlayerViewModel.externalSubtitleDescriptors(
            streams: tracks.filter { $0.kind == .subtitle }, playMethod: plan.subtitleMethod
        ) { local.subtitleURL(forStream: $0.index) }
        #expect(subtitles.descriptors.map(\.url.path) == ["/dl/ep-0101/sub-3.subrip", "/dl/ep-0101/sub-4.srt"])
        #expect(subtitles.descriptors.map(\.language) == ["eng", "spa"])
        #expect(subtitles.descriptors.map(\.isForced) == [false, true])
        #expect(subtitles.descriptors.map(\.isHearingImpaired) == [true, false])
        #expect(subtitles.descriptors.map(\.formatHint) == ["subrip", "srt"])
        #expect(subtitles.mapping == [3: 100_000, 4: 100_001])
        #expect(LocalPlaybackPlan.make(local, startFromBeginning: true)?.startPosition == nil)
    }

    @Test func newSnapshotsWriteVersion3AndRoundTrip() throws {
        let old = try JSONDecoder().decode(DownloadSnapshot.self, from: v2Data())
        let snapshot = DownloadSnapshot(item: old.item, series: old.series, season: old.season, source: old.source)
        #expect(snapshot.version == 3)
        let data = try JSONEncoder().encode(snapshot)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["version", "item", "series", "season", "source"])
        #expect(json["version"] as? Int == 3)
        let item = try #require(json["item"] as? [String: Any])
        #expect(Set(item.keys) == Self.encodedV2EpisodeKeys)
        // The playback fields are stored under the app's own keys, not Jellyfin's.
        let tracks = try #require(item["tracks"] as? [[String: Any]])
        #expect(Set(tracks[0].keys) == ["index", "kind", "codec", "displayTitle", "isDefault", "height", "width",
                                        "dynamicRange", "averageFrameRate", "realFrameRate", "profile", "bitRate",
                                        "dvProfile", "isInterlaced"])
        let versions = try #require(item["versions"] as? [[String: Any]])
        #expect(Set(versions[0].keys) == ["id", "name", "path", "container", "size", "bitrate", "tracks",
                                          "isPlaceholder", "isDiscFolder"])
        let chapters = try #require(item["chapters"] as? [[String: Any]])
        #expect(Set(chapters[1].keys) == ["start", "name", "image", "isMarker"])
        let source = try #require(json["source"] as? [String: Any])
        #expect(source["Id"] == nil)
        #expect(source["id"] as? String == "ms-0101")

        let back = try JSONDecoder().decode(DownloadSnapshot.self, from: data)
        #expect(back.version == 3)
        #expect(back.item == old.item)
        #expect(back.series == old.series)
        #expect(back.season == old.season)
        #expect(back.source == old.source)
        // Re-encoding an older snapshot writes it as version 3, never as an old file with new content.
        let v1 = try JSONDecoder().decode(DownloadSnapshot.self, from: v1Data())
        let reencoded = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(v1)) as? [String: Any])
        #expect(reencoded["version"] as? Int == 3)
        let v1Item = try #require(reencoded["item"] as? [String: Any])
        #expect(Set(v1Item.keys) == Self.encodedV1EpisodeKeys)
        // A studio is stored under the app's own keys, not Jellyfin's `Id`/`Name`.
        let studios = try #require(v1Item["studios"] as? [[String: Any]])
        #expect(studios.map { Set($0.keys) } == [["id", "name"]])
        let userState = try #require(v1Item["userState"] as? [String: Any])
        #expect(userState["lastPlayedWithoutZone"] as? Bool == false)
        #expect(try JSONDecoder().decode(DownloadSnapshot.self, from: JSONEncoder().encode(v1)).source == v1.source)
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
        #expect(Mirror(reflecting: FormatSummary()).children.compactMap(\.label) == [
            "lines", "isInterlaced", "dynamicRange", "hasAtmos",
        ])
        #expect(Mirror(reflecting: MediaTrack(index: 0, kind: .video)).children.compactMap(\.label) == [
            "index", "kind", "codec", "language", "displayTitle", "title", "isDefault", "isForced", "isExternal",
            "height", "width", "channels", "dynamicRange", "averageFrameRate", "realFrameRate", "profile", "bitRate",
            "dvProfile", "isInterlaced", "isHearingImpaired",
        ])
        #expect(Mirror(reflecting: MediaVersion(id: "v")).children.compactMap(\.label) == [
            "id", "name", "path", "container", "size", "bitrate", "tracks", "isPlaceholder", "isDiscFolder",
        ])
        #expect(Mirror(reflecting: Chapter(start: .zero)).children.compactMap(\.label) == [
            "index", "start", "name", "image", "isMarker",
        ])
        #expect(Mirror(reflecting: TrickplayRendition(width: 1, height: 1, tileWidth: 1, tileHeight: 1,
                                                      thumbnailCount: 1, interval: .zero, bandwidth: nil))
            .children.compactMap(\.label) == [
                "width", "height", "tileWidth", "tileHeight", "thumbnailCount", "interval", "bandwidth",
            ])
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

    /// The keys the v1 fixture's episode writes under version 3: every field it has a value for.
    static let encodedV1EpisodeKeys: Set<String> = [
        "added", "artwork", "canDelete", "chapters", "communityRating", "externalIDs", "genres", "height",
        "id", "indexNumber", "isAudioPlaylist", "isVirtual", "kind", "name", "officialRating",
        "originalTitle", "overview", "parentIndexNumber", "people", "premiere", "premiereDay",
        "primaryImageAspectRatio", "productionYear", "reportsImages", "runtime", "seasonId", "seriesId",
        "seriesName", "serverID", "sortName", "studios", "taglines", "userState", "width",
    ]

    /// The keys the v2 fixture's episode writes under version 3: every field it has a value for.
    static let encodedV2EpisodeKeys: Set<String> = [
        "added", "artwork", "canDelete", "chapters", "communityRating", "externalIDs", "genres", "height",
        "id", "indexNumber", "isAudioPlaylist", "isVirtual", "kind", "name", "officialRating", "overview",
        "parentIndexNumber", "premiere", "premiereDay", "productionYear", "reportsImages", "runtime", "seasonId",
        "seriesId", "seriesName", "serverID", "sortName", "tracks", "trickplay", "userState", "versions", "width",
    ]

    static let mediaItemFields: [String] = [
        "id", "name", "sortName", "originalTitle", "overview", "kind", "seriesName", "seriesId", "seasonId",
        "parentIndexNumber", "indexNumber", "productionYear", "communityRating", "criticRating",
        "officialRating", "runtime", "premiere", "premiereDay", "ended", "seriesStatus", "genres",
        "taglines", "artwork", "reportsImages", "userState", "width", "height", "tracks",
        "versions", "people", "studios", "libraryType", "canDelete", "recursiveItemCount", "isVirtual",
        "isAudioPlaylist", "serverID", "added", "lastEpisodeAdded", "primaryImageAspectRatio", "childCount",
        "localTrailerCount", "specialFeatureCount", "remoteTrailers", "externalIDs", "chapters", "trickplay",
        "albumArtist", "artists", "albumId", "normalizationGain", "albumNormalizationGain",
        // Added for Silo's play_content_id. New and optional, so no version bump: an older build
        // ignores the key and a Jellyfin item leaves it out.
        "playTargetID",
        // Silo's overlay_summary (Sodalite#284), on the same terms.
        "formatSummary",
    ]

    static let userStateFields: [String] = [
        "played", "favorite", "position", "playedPercentage", "playCount", "lastPlayed", "rating",
        "unplayedCount", "lastPlayedWithoutZone",
    ]

    /// The server JSON the fixture was captured from.
    static let episode = #"{"Name":"The Long Night","OriginalTitle":"The Long Night","ServerId":"srv-a1","Id":"ep-0803","Etag":"x","DateCreated":"2024-02-11T09:14:27.1234567Z","CanDelete":true,"SortName":"0008 - 0003 - The Long Night","PremiereDate":"2019-04-28T00:00:00.0000000Z","OfficialRating":"TV-MA","Overview":"The battle for Winterfell.","Taglines":[],"Genres":["Drama","Fantasy"],"CommunityRating":7.9,"RunTimeTicks":49380000000,"ProductionYear":2019,"IndexNumber":3,"ParentIndexNumber":8,"ProviderIds":{"Tvdb":"6779390","Imdb":"tt6027916","Tmdb":"1551827"},"IsFolder":false,"Type":"Episode","Studios":[{"Name":"HBO","Id":"st-hbo"}],"People":[{"Name":"Kit Harington","Id":"p-kit","Role":"Jon Snow","Type":"Actor","PrimaryImageTag":"ptag1"}],"UserData":{"PlaybackPositionTicks":18234560000,"PlayCount":0,"IsFavorite":false,"LastPlayedDate":"2026-11-02T20:41:13.4567891Z","Played":false,"Key":"k"},"SeriesName":"Game of Thrones","SeriesId":"ser-got","SeasonId":"sea-got-8","PrimaryImageAspectRatio":1.7777777777777777,"SeriesPrimaryImageTag":"sptag","SeasonName":"Season 8","Width":1920,"Height":1080,"ImageTags":{"Primary":"eptag1"},"BackdropImageTags":[],"ParentBackdropItemId":"ser-got","ParentBackdropImageTags":["bdtag1","bdtag2"],"ParentLogoItemId":"ser-got","ParentLogoImageTag":"logotag","ParentThumbItemId":"ser-got","ParentThumbImageTag":"thumbtag","LocationType":"FileSystem","MediaType":"Video","ImageBlurHashes":{"Primary":{"eptag1":"LEHV6nWB2yk8pyo0adR*.7kCMdnj"}},"Chapters":[{"StartPositionTicks":0,"Name":"Chapter 1"},{"StartPositionTicks":6000000000,"Name":"Chapter 2","ImageTag":"chtag"}]}"#

    static let series = #"{"Name":"Game of Thrones","ServerId":"srv-a1","Id":"ser-got","DateCreated":"2023-12-01T10:00:00.0000000Z","SortName":"Game of Thrones","PremiereDate":"2011-04-17T00:00:00.0000000Z","EndDate":"2019-05-19T00:00:00.0000000Z","OfficialRating":"TV-MA","Overview":"Seven noble families fight for control.","Genres":["Drama","Fantasy","Action & Adventure"],"CommunityRating":8.4,"RunTimeTicks":36000000000,"ProductionYear":2011,"ProviderIds":{"Tmdb":"1399","Imdb":"tt0944947","Tvdb":"121361"},"IsFolder":true,"Type":"Series","Status":"Ended","UserData":{"PlaybackPositionTicks":0,"PlayCount":0,"IsFavorite":true,"Played":false,"UnplayedItemCount":4,"Key":"k"},"ChildCount":8,"RecursiveItemCount":73,"ImageTags":{"Primary":"sptag","Logo":"logotag","Thumb":"thumbtag","Banner":"bantag"},"BackdropImageTags":["bdtag1","bdtag2"],"LocationType":"FileSystem"}"#

    static let season = #"{"Name":"Season 8","ServerId":"srv-a1","Id":"sea-got-8","SortName":"Season 0008","PremiereDate":"2019-04-14T00:00:00.0000000Z","ProductionYear":2019,"IndexNumber":8,"IsFolder":true,"Type":"Season","UserData":{"PlaybackPositionTicks":0,"PlayCount":0,"IsFavorite":false,"Played":false,"UnplayedItemCount":4,"Key":"k"},"SeriesName":"Game of Thrones","SeriesId":"ser-got","ChildCount":6,"ImageTags":{"Primary":"seatag"},"BackdropImageTags":[],"ParentBackdropItemId":"ser-got","ParentBackdropImageTags":["bdtag1","bdtag2"],"LocationType":"FileSystem"}"#

    /// The server JSON the v2 fixture was captured from.
    static let v2Episode = #"{"Name":"Pilot","ServerId":"srv-b2","Id":"ep-0101","DateCreated":"2025-03-01T08:00:00.0000000Z","CanDelete":true,"SortName":"0001 - 0001 - Pilot","PremiereDate":"2008-01-20T00:00:00.0000000Z","OfficialRating":"TV-14","Overview":"A teacher turns.","Genres":["Drama"],"CommunityRating":8.2,"RunTimeTicks":34800000000,"ProductionYear":2008,"IndexNumber":1,"ParentIndexNumber":1,"ProviderIds":{"Tvdb":"349232","Imdb":"tt0959621","Tmdb":"62085"},"Type":"Episode","UserData":{"PlaybackPositionTicks":12345678901,"PlayCount":1,"IsFavorite":false,"Played":false},"SeriesName":"Breaking Bad","SeriesId":"ser-bb","SeasonId":"sea-bb-1","SeriesPrimaryImageTag":"bbsp","Width":3840,"Height":2160,"ImageTags":{"Primary":"bbep"},"BackdropImageTags":[],"ParentBackdropImageTags":["bbbd"],"LocationType":"FileSystem","MediaType":"Video","MediaStreams":[{"Index":0,"Type":"Video","Codec":"hevc","Width":3840,"Height":2160,"VideoRange":"HDR","VideoRangeType":"DOVIWithHDR10","DvProfile":8,"AverageFrameRate":23.976,"RealFrameRate":23.976,"Profile":"Main 10","BitRate":18000000,"IsInterlaced":false,"IsDefault":true,"DisplayTitle":"4K HEVC Dolby Vision"},{"Index":1,"Type":"Audio","Codec":"truehd","Language":"eng","Channels":8,"IsDefault":true,"DisplayTitle":"English - TrueHD - 7.1 - Default","Title":"Atmos","BitRate":4000000},{"Index":2,"Type":"Audio","Codec":"ac3","Language":"spa","Channels":6,"IsDefault":false,"DisplayTitle":"Spanish - Dolby Digital - 5.1"},{"Index":3,"Type":"Subtitle","Codec":"subrip","Language":"eng","IsDefault":false,"IsForced":false,"IsHearingImpaired":true,"DisplayTitle":"English - SDH - SUBRIP"},{"Index":4,"Type":"Subtitle","Codec":"srt","Language":"spa","IsForced":true,"IsExternal":true,"DisplayTitle":"Spanish - Forced - SRT - External"}],"MediaSources":[{"Id":"ms-0101","Name":"Breaking Bad S01E01","Path":"/media/tv/Breaking Bad/S01E01.mkv","Container":"mkv","Size":7800000000,"Bitrate":21000000,"SupportsDirectPlay":true,"SupportsDirectStream":true,"SupportsTranscoding":true,"Type":"Default","VideoType":"VideoFile","MediaStreams":[{"Index":0,"Type":"Video","Codec":"hevc","Width":3840,"Height":2160,"VideoRange":"HDR","VideoRangeType":"DOVIWithHDR10","DvProfile":8,"AverageFrameRate":23.976,"RealFrameRate":23.976,"Profile":"Main 10","BitRate":18000000,"IsInterlaced":false,"IsDefault":true,"DisplayTitle":"4K HEVC Dolby Vision"},{"Index":1,"Type":"Audio","Codec":"truehd","Language":"eng","Channels":8,"IsDefault":true,"DisplayTitle":"English - TrueHD - 7.1 - Default","Title":"Atmos","BitRate":4000000},{"Index":2,"Type":"Audio","Codec":"ac3","Language":"spa","Channels":6,"IsDefault":false,"DisplayTitle":"Spanish - Dolby Digital - 5.1"},{"Index":3,"Type":"Subtitle","Codec":"subrip","Language":"eng","IsDefault":false,"IsForced":false,"IsHearingImpaired":true,"DisplayTitle":"English - SDH - SUBRIP"},{"Index":4,"Type":"Subtitle","Codec":"srt","Language":"spa","IsForced":true,"IsExternal":true,"DisplayTitle":"Spanish - Forced - SRT - External"}]}],"Chapters":[{"StartPositionTicks":0,"Name":"Opening"},{"StartPositionTicks":3000000000,"Name":"The Lab","ImageTag":"chtag1"},{"StartPositionTicks":1500000000,"Name":"Out of order","ImageTag":"chtag2"}],"Trickplay":{"ms-0101":{"320":{"Width":320,"Height":180,"TileWidth":10,"TileHeight":10,"ThumbnailCount":348,"Interval":10000,"Bandwidth":152000},"480":{"Width":480,"Height":270,"TileWidth":10,"TileHeight":10,"ThumbnailCount":348,"Interval":10000,"Bandwidth":301000}}}}"#

    static let v2Series = #"{"Name":"Breaking Bad","ServerId":"srv-b2","Id":"ser-bb","Type":"Series","Status":"Ended","ProductionYear":2008,"ImageTags":{"Primary":"bbsp","Logo":"bblogo"},"BackdropImageTags":["bbbd"],"ChildCount":5}"#

    static let v2Season = #"{"Name":"Season 1","ServerId":"srv-b2","Id":"sea-bb-1","Type":"Season","IndexNumber":1,"SeriesName":"Breaking Bad","SeriesId":"ser-bb","ImageTags":{"Primary":"bbsea"}}"#
}

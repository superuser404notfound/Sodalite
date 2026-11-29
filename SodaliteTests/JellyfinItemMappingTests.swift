import Foundation
import Testing
@testable import Sodalite

/// The one place that knows both shapes: a Jellyfin item in, the item every screen reads out. Each
/// expectation compares the whole `MediaItem`, so a field the mapping forgets fails here.
struct JellyfinItemMappingTests {
    private static let movieJSON = #"""
    {"Id":"movie-1","Name":"Blade Runner 2049","SortName":"blade runner 2049","OriginalTitle":"Blade Runner 2049",
     "Overview":"A young blade runner.","Type":"Movie","ProductionYear":2017,"CommunityRating":8.0,
     "CriticRating":88,"OfficialRating":"R","RunTimeTicks":98400000000,
     "PremiereDate":"2017-10-04T00:00:00.0000000Z","EndDate":"2017-10-05T00:00:00.0000000Z","Status":"Ended",
     "Genres":["Science Fiction","Drama"],"Taglines":["More human than human"],
     "ImageTags":{"Primary":"p1","Thumb":"t1","Logo":"l1","Banner":"b1"},"BackdropImageTags":["bd0","bd1"],
     "UserData":{"PlaybackPositionTicks":12345678,"PlayedPercentage":29,"PlayCount":3,"IsFavorite":true,
                 "Played":false,"LastPlayedDate":"2026-10-01T20:00:00.0000000Z","Rating":7.5},
     "Width":3840,"Height":1606,
     "MediaStreams":[{"Index":0,"Type":"Video","Codec":"hevc","Width":3840,"Height":1606}],
     "MediaSources":[{"Id":"src","Path":"/m/br.mkv","Container":"mkv","Size":6012954214,
                      "MediaStreams":[{"Index":0,"Type":"Video","Codec":"hevc"}]}],
     "People":[{"Id":"pp1","Name":"Ryan Gosling","Role":"K","Type":"Actor","PrimaryImageTag":"pt1"},
               {"Id":"pp2","Name":"Denis Villeneuve","Type":"Director"}],
     "Studios":[{"Id":"st1","Name":"Alcon Entertainment"},{"Name":"Warner Bros."}],
     "CollectionType":"movies","CanDelete":true,"RecursiveItemCount":0,"LocationType":"FileSystem",
     "MediaType":"Video","ServerId":"srv","DateCreated":"2024-01-02T03:04:05.0000000Z",
     "PrimaryImageAspectRatio":0.6667,"ChildCount":2,"LocalTrailerCount":1,"SpecialFeatureCount":4,
     "RemoteTrailers":[{"Url":"https://www.youtube.com/watch?v=gCcx85zbxz4","Name":"Trailer"}],
     "ProviderIds":{"Tmdb":"335984","Imdb":"tt1856101","Custom":"x"},
     "Chapters":[{"StartPositionTicks":0,"Name":"Opening","ImageTag":"c0"}],
     "Trickplay":{"src":{"320":{"Width":320,"Height":134,"TileWidth":10,"TileHeight":10,
                                "ThumbnailCount":100,"Interval":10000,"Bandwidth":1000}}}}
    """#

    private static let episodeJSON = #"""
    {"Id":"ep-1","Name":"Pilot","Type":"Episode","SeriesName":"Lost","SeriesId":"series-1",
     "SeasonId":"season-1","ParentIndexNumber":1,"IndexNumber":1,"PremiereDate":"2004-09-22",
     "ImageTags":{"Primary":"ep"},"ParentBackdropImageTags":["pb0","pb1"],"SeriesPrimaryImageTag":"sp",
     "LocationType":"Virtual","DateLastMediaAdded":"2025-06-07T08:09:10.0000000Z",
     "UserData":{"Played":true,"UnplayedItemCount":3},"ProviderIds":{"tvdb":"127131"}}
    """#

    private static let trackJSON = #"""
    {"Id":"t1","Name":"Song","Type":"Audio","AlbumId":"al1","AlbumPrimaryImageTag":"ap","AlbumArtist":"Band",
     "Artists":["Singer","Guest"],"NormalizationGain":-3.5,"AlbumNormalizationGain":-2.25}
    """#

    private func part<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    @Test func mappingKeepsEveryField() throws {
        let movie = try jellyfinItem(Self.movieJSON)
        let expectedMovie = MediaItem(
            id: "movie-1", name: "Blade Runner 2049", sortName: "blade runner 2049",
            originalTitle: "Blade Runner 2049", overview: "A young blade runner.", kind: .movie,
            productionYear: 2017, communityRating: 8.0, criticRating: 88, officialRating: "R",
            runtime: .seconds(9840),
            premiere: Date(timeIntervalSince1970: 1_507_075_200),
            premiereDay: DateComponents(year: 2017, month: 10, day: 4),
            ended: Date(timeIntervalSince1970: 1_507_161_600),
            seriesStatus: .ended,
            genres: ["Science Fiction", "Drama"], taglines: ["More human than human"],
            artwork: ArtworkSet(
                primary: .item(id: "movie-1", slot: .primary, index: nil, tag: "p1"),
                backdrops: [.item(id: "movie-1", slot: .backdrop, index: 0, tag: "bd0"),
                            .item(id: "movie-1", slot: .backdrop, index: 1, tag: "bd1")],
                thumb: .item(id: "movie-1", slot: .thumb, index: nil, tag: "t1"),
                logo: .item(id: "movie-1", slot: .logo, index: nil, tag: "l1"),
                banner: .item(id: "movie-1", slot: .banner, index: nil, tag: "b1")),
            reportsImages: true,
            userState: UserState(played: false, favorite: true, position: Duration(jellyfinTicks: 12_345_678),
                                 playedPercentage: 29, playCount: 3,
                                 lastPlayed: Date(timeIntervalSince1970: 1_790_884_800), rating: 7.5),
            width: 3840, height: 1606,
            tracks: [MediaTrack(index: 0, kind: .video, codec: "hevc", height: 1606, width: 3840)],
            versions: [MediaVersion(id: "src", path: "/m/br.mkv", container: "mkv", size: 6_012_954_214,
                                    tracks: [MediaTrack(index: 0, kind: .video, codec: "hevc")])],
            people: [
                Person(id: "pp1", name: "Ryan Gosling", role: "K", kind: "Actor", artwork: .person(id: "pp1", tag: "pt1")),
                Person(id: "pp2", name: "Denis Villeneuve", role: nil, kind: "Director", artwork: nil),
            ],
            studios: [NamedItem(id: "st1", name: "Alcon Entertainment"), NamedItem(id: "", name: "Warner Bros.")],
            libraryType: .movies, canDelete: true, recursiveItemCount: 0,
            isVirtual: false, isAudioPlaylist: false, serverID: "srv",
            added: Date(timeIntervalSince1970: 1_704_164_645),
            primaryImageAspectRatio: 0.6667, childCount: 2, localTrailerCount: 1, specialFeatureCount: 4,
            remoteTrailers: [RemoteTrailer(url: "https://www.youtube.com/watch?v=gCcx85zbxz4", name: "Trailer")],
            externalIDs: ExternalIDs(tmdb: "335984", imdb: "tt1856101", others: ["Custom": "x"]),
            chapters: [Chapter(start: .zero, name: "Opening", image: .chapter(itemID: "movie-1", index: 0, tag: "c0"))],
            trickplay: ["src": [TrickplayRendition(width: 320, height: 134, tileWidth: 10, tileHeight: 10,
                                                   thumbnailCount: 100, interval: .seconds(10), bandwidth: 1000)]]
        )
        #expect(movie == expectedMovie)

        let episode = try jellyfinItem(Self.episodeJSON)
        let expectedEpisode = MediaItem(
            id: "ep-1", name: "Pilot", kind: .episode, seriesName: "Lost", seriesId: "series-1",
            seasonId: "season-1", parentIndexNumber: 1, indexNumber: 1,
            // A bare day is no instant, but it is still the day the Upcoming row shows.
            premiere: nil, premiereDay: DateComponents(year: 2004, month: 9, day: 22),
            artwork: ArtworkSet(
                primary: .item(id: "ep-1", slot: .primary, index: nil, tag: "ep"),
                parentBackdrops: [.item(id: "series-1", slot: .backdrop, index: 0, tag: "pb0"),
                                  .item(id: "series-1", slot: .backdrop, index: 1, tag: "pb1")],
                seriesPrimary: .item(id: "series-1", slot: .primary, index: nil, tag: "sp")),
            reportsImages: true,
            userState: UserState(played: true, favorite: false, position: .zero, playedPercentage: nil,
                                 playCount: 0, lastPlayed: nil, rating: nil, unplayedCount: 3),
            isVirtual: true,
            lastEpisodeAdded: Date(timeIntervalSince1970: 1_749_283_750),
            externalIDs: ExternalIDs(tvdb: "127131")
        )
        #expect(episode == expectedEpisode)

        let track = try jellyfinItem(Self.trackJSON)
        let expectedTrack = MediaItem(
            id: "t1", name: "Song", kind: .audio,
            artwork: ArtworkSet(albumPrimary: .item(id: "al1", slot: .primary, index: nil, tag: "ap")),
            albumArtist: "Band", artists: ["Singer", "Guest"], albumId: "al1",
            normalizationGain: -3.5, albumNormalizationGain: -2.25
        )
        #expect(track == expectedTrack)
    }

    /// The flags that only exist in the wire shape as words.
    @Test func wireWordsBecomeFlags() throws {
        let audioPlaylist = try jellyfinItem(#"{"Id":"p","Name":"P","Type":"Playlist","MediaType":"audio"}"#)
        #expect(audioPlaylist.isAudioPlaylist)
        #expect(!audioPlaylist.reportsImages)
        let videoPlaylist = try jellyfinItem(#"{"Id":"p","Name":"P","Type":"Playlist","MediaType":"Video"}"#)
        #expect(!videoPlaylist.isAudioPlaylist)
        let audioFolder = try jellyfinItem(#"{"Id":"f","Name":"F","Type":"Folder","MediaType":"Audio"}"#)
        #expect(!audioFolder.isAudioPlaylist)
        let virtual = try jellyfinItem(#"{"Id":"e","Name":"E","Type":"Episode","LocationType":"virtual"}"#)
        #expect(virtual.isVirtual)
        let unknownLibrary = try jellyfinItem(#"{"Id":"v","Name":"V","Type":"CollectionFolder","CollectionType":"podcasts"}"#)
        #expect(unknownLibrary.libraryType == nil)
    }

    /// Parent backdrops and the series poster are addressed through the series, so without a series
    /// id there are none, as before.
    @Test func borrowedArtworkNeedsItsParent() throws {
        let orphan = try jellyfinItem(#"{"Id":"e","Name":"E","Type":"Episode","ParentBackdropImageTags":["x"],"SeriesPrimaryImageTag":"s","AlbumPrimaryImageTag":"a"}"#)
        #expect(orphan.artwork.parentBackdrops.isEmpty)
        #expect(orphan.artwork.seriesPrimary == nil)
        #expect(orphan.artwork.albumPrimary == nil)
    }

    /// The DTO's own provider check stays the backend's, so a lookup verifies its hits exactly as
    /// before, including a provider written in two casings.
    @Test func theBackendLookupChecksTheRawProviderIDs() throws {
        let dto = try JSONDecoder().decode(JellyfinItemDTO.self, from: Data(#"{"Id":"a","Name":"A","Type":"Series","ProviderIds":{"Tmdb":"1","tmdb":"2"}}"#.utf8))
        #expect(dto.carriesProviderID("tmdb.1"))
        #expect(dto.carriesProviderID("tmdb.2"))
    }

    /// A download whose detail fetch failed stores the item the page had, and it comes back from
    /// that file unchanged.
    @MainActor
    @Test func theSnapshotFallbackKeepsWhatTheAppReads() throws {
        let source = try JSONDecoder().decode(JellyfinMediaSourceDTO.self, from: Data(#"{"Id":"s"}"#.utf8)).toMediaVersion()
        for json in [Self.movieJSON, Self.episodeJSON, Self.trackJSON] {
            let item = try jellyfinItem(json)
            let data = try JSONEncoder().encode(DownloadSnapshot(item: item, series: nil, season: nil, source: source))
            #expect(try JSONDecoder().decode(DownloadSnapshot.self, from: data).item == item)
        }
    }

    /// The snapshot stores `Date` itself now, so a server date with seven fractional digits comes
    /// back exactly. The fallback through a re-built Jellyfin stamp kept three.
    @MainActor
    @Test func theSnapshotFallbackKeepsSubSecondDatesExactly() throws {
        let item = try jellyfinItem(#"""
        {"Id":"m","Name":"M","Type":"Movie",
         "PremiereDate":"2017-10-04T12:34:56.7891234Z","EndDate":"2017-10-05T01:02:03.0004567Z",
         "DateCreated":"2026-11-01T08:09:10.1234567Z","DateLastMediaAdded":"2026-11-02T08:09:10.9999999Z",
         "UserData":{"LastPlayedDate":"2026-10-01T20:00:00.5555555Z"}}
        """#)
        let source = try JSONDecoder().decode(JellyfinMediaSourceDTO.self, from: Data(#"{"Id":"s"}"#.utf8)).toMediaVersion()
        let data = try JSONEncoder().encode(DownloadSnapshot(item: item, series: nil, season: nil, source: source))
        let back = try JSONDecoder().decode(DownloadSnapshot.self, from: data).item
        #expect(back.premiere == item.premiere)
        #expect(back.ended == item.ended)
        #expect(back.added == item.added)
        #expect(back.lastEpisodeAdded == item.lastEpisodeAdded)
        #expect(back.userState?.lastPlayed == item.userState?.lastPlayed)
    }

    /// New snapshots store the neutral item under version 3; the older shapes are pinned by
    /// `DownloadSnapshotMigrationTests`.
    @MainActor
    @Test func aSnapshotStoresTheNeutralShape() throws {
        let item = try jellyfinItem(Self.episodeJSON)
        let source = try JSONDecoder().decode(JellyfinMediaSourceDTO.self, from: Data(#"{"Id":"s"}"#.utf8)).toMediaVersion()
        let data = try JSONEncoder().encode(DownloadSnapshot(item: item, series: nil, season: nil, source: source))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let stored = try #require(object["item"] as? [String: Any])
        #expect(object["version"] as? Int == 3)
        #expect(stored["id"] as? String == "ep-1")
        #expect(object["series"] == nil)

        let back = try JSONDecoder().decode(DownloadSnapshot.self, from: data)
        #expect(back.item == item)
    }

    @Test func mediaItemCodableRoundTrips() throws {
        for json in [Self.movieJSON, Self.episodeJSON, Self.trackJSON] {
            let item = try jellyfinItem(json)
            let back = try JSONDecoder().decode(MediaItem.self, from: JSONEncoder().encode(item))
            #expect(back == item)
        }
        let upcoming = MediaItem(upcomingEpisodeOf: try jellyfinItem(Self.episodeJSON), seasonNumber: 2,
                                 episodeNumber: 3, name: nil, premiere: ISODateParser.parse("2026-10-25"),
                                 premiereDay: DateComponents(calendarDayOf: "2026-10-25"))
        #expect(try JSONDecoder().decode(MediaItem.self, from: JSONEncoder().encode(upcoming)) == upcoming)
    }

    /// The cache shape is the app's own, camelCase, and never the server's.
    @Test func mediaItemEncodesTheDomainShape() throws {
        let data = try JSONEncoder().encode(try jellyfinItem(Self.trackJSON))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["id"] as? String == "t1")
        #expect(object["kind"] as? String == "audio")
        #expect(object["Id"] == nil)
        #expect(object["Type"] == nil)
    }
}

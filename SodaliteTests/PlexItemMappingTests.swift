import Foundation
import Testing
@testable import Sodalite

/// Plex's library answers, decoded and mapped the way the services do. The `plex-*` fixtures were
/// recorded from the local test server (two movies, one show with six episodes); movie 1 sits at
/// 65 s of 90 s and episode 5 is watched.
@Suite("Plex item mapping")
@MainActor
struct PlexItemMappingTests {
    nonisolated static func container(_ name: String) throws -> PlexMediaContainerDTO {
        try decode(ServerProbeBackendTests.fixture(name))
    }

    nonisolated static func decode(_ data: Data) throws -> PlexMediaContainerDTO {
        try PlexClient.decoder.decode(PlexContainer<PlexMediaContainerDTO>.self, from: data).mediaContainer
    }

    private static func path(_ string: String) -> ArtworkRef {
        .url(URL(string: string)!, expires: nil)
    }

    @Test func sectionsMapTheirType() throws {
        let server = PlexTestData.serverOne
        let libraries = try Self.container("plex-library-sections").directories
            .compactMap { $0.toMediaLibrary(serverID: server) }
        #expect(libraries.map(\.id) == ["section:\(server):1", "section:\(server):2"])
        #expect(libraries.map(\.name) == ["Movies", "Shows"])
        #expect(libraries.map(\.type) == [.movies, .tvshows])
        #expect(libraries.map(\.collectionType) == ["movies", "tvshows"])
    }

    @Test func sectionKindsAndIDsRoundTrip() {
        #expect(LibraryType(plexSection: "movie") == .movies)
        #expect(LibraryType(plexSection: "show") == .tvshows)
        #expect(LibraryType(plexSection: "artist") == .music)
        #expect(LibraryType(plexSection: "photo") == .unknown)
        let id = PlexSectionID.libraryID("12", serverID: "abc")
        #expect(id == "section:abc:12")
        #expect(PlexSectionID.key(of: id, serverID: "abc") == "12")
        // Another server's section 12 is not this server's.
        #expect(PlexSectionID.key(of: id, serverID: "def") == nil)
        #expect(PlexSectionID.isSection(id))
        // A rating key is never a section, though both are small numbers on the wire.
        #expect(PlexSectionID.key(of: "12", serverID: "abc") == nil)
        #expect(!PlexSectionID.isSection("12"))
    }

    @Test func movieDetailCarriesStateVersionsAndTracks() throws {
        let movie = try #require(Self.container("plex-movie-detail").metadata.first).toMediaItem(isDetail: true)
        #expect(movie.id == "1")
        #expect(movie.kind == .movie)
        #expect(movie.name == "Test Movie One")
        #expect(movie.productionYear == 2021)
        #expect(movie.runtime == .milliseconds(90023))
        #expect(movie.userState?.position == .milliseconds(65000))
        #expect(movie.userState?.played == false)
        #expect(movie.userState?.favorite == false)
        #expect(movie.added == Date(timeIntervalSince1970: 1_796_670_387))
        #expect(movie.overview == nil)
        #expect(movie.width == 1280)
        #expect(movie.height == 720)

        let versions = try #require(movie.versions)
        #expect(versions.count == 1)
        let version = try #require(versions.first)
        #expect(version.id == "1")
        #expect(version.container == "mkv")
        #expect(version.size == 13_373_090)
        #expect(version.bitrate == 1_182_000)
        let tracks = try #require(version.tracks)
        #expect(tracks.filter { $0.kind == .audio }.map(\.language) == ["eng", "deu"])
        // The container index, which the engine opens under direct play; the stream ids ride in the
        // offer's recipe.
        #expect(tracks.filter { $0.kind == .audio }.map(\.index) == [1, 2])
        #expect(tracks.first { $0.kind == .video }?.index == 0)
        #expect(tracks.first { $0.kind == .audio }?.isDefault == true)
        let subtitle = try #require(tracks.first { $0.kind == .subtitle })
        #expect(subtitle.index == 3)
        #expect(subtitle.isExternal == false)
        #expect(subtitle.codec == "srt")
        #expect(movie.tracks == tracks)

        #expect(movie.chapters?.map(\.start) == [.zero, .seconds(20)])
        #expect(movie.chapters?.map(\.name) == ["Intro", "Main"])
        #expect(movie.localTrailerCount == 0)
        #expect(movie.specialFeatureCount == 0)

        #expect(movie.artwork.primary == Self.path("/library/metadata/1/thumb/1796677109"))
        #expect(movie.artwork.backdrops == [Self.path("/library/metadata/1/art/1796677109")])
        #expect(movie.reportsImages)
    }

    @Test func showDetailCarriesIDsPeopleAndCounts() throws {
        let show = try #require(Self.container("plex-show-detail").metadata.first).toMediaItem(isDetail: true)
        #expect(show.id == "3")
        #expect(show.kind == .series)
        #expect(show.sortName == "Test")
        #expect(show.originalTitle == "The Test: A New Era for Australia's Team")
        #expect(show.externalIDs.tmdb == "95837")
        #expect(show.externalIDs.tvdb == "372848")
        #expect(show.externalIDs.imdb == "tt11347692")
        #expect(show.tmdbID == 95837)
        #expect(show.communityRating == 7.7)
        #expect(show.officialRating == "TV-14")
        #expect(show.genres == ["Documentary", "Drama", "Sport"])
        #expect(show.studios == [NamedItem(id: "CA Film", name: "CA Film")])
        #expect(show.taglines == ["A New Era for Australia's Team"])
        #expect(show.childCount == 2)
        #expect(show.recursiveItemCount == 6)
        // One of six episodes watched: not played, five left.
        #expect(show.userState?.played == false)
        #expect(show.userState?.unplayedCount == 5)
        #expect(show.premiere == ISODateParser.parse("2020-03-10T00:00:00Z"))
        let actor = try #require(show.people?.first)
        #expect(actor.id == "11")
        #expect(actor.name == "Justin Langer")
        #expect(actor.role == "Self")
        #expect(actor.kind == "Actor")
        if case .url(let url, _) = try #require(actor.artwork) {
            #expect(url.host == "metadata-static.plex.tv")
        } else {
            Issue.record("a cast photo is a finished link")
        }
    }

    @Test func showDetailCarriesItsOnDeckEpisode() throws {
        let show = try #require(Self.container("plex-show-detail").metadata.first)
        let next = try #require(show.onDeck.first).toMediaItem()
        #expect(next.id == "6")
        #expect(next.kind == .episode)
    }

    @Test func episodeDetailNamesItsShowAndSeason() throws {
        let episode = try #require(Self.container("plex-episode-detail").metadata.first).toMediaItem(isDetail: true)
        #expect(episode.id == "6")
        #expect(episode.kind == .episode)
        #expect(episode.seriesId == "3")
        #expect(episode.seasonId == "4")
        #expect(episode.seriesName == "The Test")
        #expect(episode.parentIndexNumber == 1)
        #expect(episode.indexNumber == 2)
        #expect(episode.premiere == ISODateParser.parse("2020-03-12T00:00:00Z"))
        #expect(episode.premiereDay == DateComponents(year: 2020, month: 3, day: 12))
        #expect(episode.externalIDs.tmdb == "2186978")
        // The still is the episode's own picture; the show lends its poster and backdrop.
        #expect(episode.artwork.primary == Self.path("/library/metadata/6/thumb/1796677111"))
        #expect(episode.artwork.seriesPrimary == Self.path("/library/metadata/3/thumb/1796677111"))
        #expect(episode.artwork.parentBackdrops == [Self.path("/library/metadata/3/art/1796677111")])
        #expect(episode.artwork.backdrops.isEmpty)
    }

    @Test func seasonsKnowTheirShow() throws {
        let seasons = try Self.container("plex-show-seasons").metadata.map { $0.toMediaItem() }
        #expect(seasons.map(\.id) == ["4", "8"])
        #expect(seasons.map(\.kind) == [.season, .season])
        #expect(seasons.map(\.indexNumber) == [1, 2])
        #expect(seasons.map(\.seriesId) == ["3", "3"])
        #expect(seasons.map(\.seriesName) == ["The Test", "The Test"])
        #expect(seasons.first?.userState?.unplayedCount == 2)
    }

    @Test func sectionPageReadsItsTotal() throws {
        let container = try Self.container("plex-section-movies-all")
        let page = container.toPage()
        #expect(page.total == 2)
        #expect(page.items.map(\.id) == ["1"])
    }

    @Test func lenientFieldsDecodeEveryShape() throws {
        let json = """
        {"MediaContainer": {"size": "2", "hasPremium": 0, "Metadata": [
          {"ratingKey": 7, "type": "movie", "title": "Strings", "duration": "5400000", "viewCount": 1,
           "viewOffset": "60000", "userRating": "8.0", "year": "1999",
           "Media": [{"id": "3", "Part": [{"id": 4, "size": "100", "Stream": [
             {"id": "9", "index": "1", "streamType": "2", "default": 1, "forced": "0", "languageCode": "eng"},
             {"id": "10", "streamType": "2", "languageCode": "deu"}]}]}]},
          {"ratingKey": "8", "type": "episode", "title": "Numbers", "viewCount": "1", "addedAt": "1796670387"},
          {"type": "movie", "title": "No key, left out"}
        ]}}
        """
        let container = try Self.decode(Data(json.utf8))
        let items = container.metadata.map { $0.toMediaItem() }
        #expect(items.map(\.id) == ["7", "8"])
        let movie = try #require(items.first)
        #expect(movie.runtime == .seconds(5400))
        #expect(movie.userState?.played == true)
        #expect(movie.userState?.position == .seconds(60))
        #expect(movie.userState?.rating == 8)
        #expect(movie.productionYear == 1999)
        #expect(movie.externalIDs == .none)
        // The second audio has no container index, so the engine could not be pointed at it.
        #expect(movie.versions?.first?.tracks?.count == 1)
        let audio = try #require(movie.versions?.first?.tracks?.first)
        #expect(audio.index == 1)
        #expect(audio.kind == .audio)
        #expect(audio.isDefault == true)
        #expect(audio.isForced == false)
        #expect(movie.versions?.first?.size == 100)
        #expect(items.last?.userState?.played == true)
        #expect(items.last?.added == Date(timeIntervalSince1970: 1_796_670_387))
    }

    @Test func extrasSplitIntoTrailersAndFeatures() throws {
        let json = """
        {"MediaContainer": {"Metadata": [{"ratingKey": "1", "type": "movie", "title": "M",
          "Extras": {"size": 3, "Metadata": [
            {"ratingKey": "50", "type": "clip", "subtype": "trailer", "extraType": 1, "title": "Trailer"},
            {"ratingKey": "51", "type": "clip", "subtype": "behindTheScenes", "extraType": 5, "title": "Making of"},
            {"ratingKey": "52", "type": "clip", "extraType": "2", "title": "Deleted"}
          ]}}]}}
        """
        let movie = try #require(Self.decode(Data(json.utf8)).metadata.first)
        #expect(movie.trailers.map(\.id) == ["50"])
        #expect(movie.specialFeatures.map(\.id) == ["51", "52"])
        #expect(movie.trailers.first?.kind == .video)
        let mapped = movie.toMediaItem(isDetail: true)
        #expect(mapped.localTrailerCount == 1)
        #expect(mapped.specialFeatureCount == 2)
    }

    @Test func artworkBuildsTheTranscodeURLOnTheVerifiedBase() throws {
        let base = URL(string: "http://10.0.0.5:32400")!
        let url = try #require(PlexArtworkResolver.url(
            for: Self.path("/library/metadata/1/thumb/1796677109"), base: base, token: "tok-1",
            maxWidth: 300, maxHeight: nil))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.path == "/photo/:/transcode")
        #expect(components.host == "10.0.0.5")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["url"] == "/library/metadata/1/thumb/1796677109")
        #expect(items["width"] == "300")
        // Height 1 with minSize=1 gives exactly the width asked for (measured on PMS).
        #expect(items["height"] == "1")
        #expect(items["minSize"] == "1")
        #expect(items["upscale"] == "1")
        #expect(items["X-Plex-Token"] == "tok-1")
    }

    @Test func artworkNeedsAProvedAddressAndToken() {
        let ref = Self.path("/library/metadata/1/thumb/1")
        #expect(PlexArtworkResolver.url(for: ref, base: nil, token: "t", maxWidth: 300, maxHeight: nil) == nil)
        #expect(PlexArtworkResolver.url(for: ref, base: URL(string: "http://h:32400"), token: nil,
                                        maxWidth: 300, maxHeight: nil) == nil)
    }

    @Test func outsideLinksGoAsTheyAreWithoutAToken() {
        let photo = URL(string: "https://metadata-static.plex.tv/8/people/abc.jpg")!
        let url = PlexArtworkResolver.url(for: .url(photo, expires: nil), base: URL(string: "http://h:32400"),
                                          token: "secret", maxWidth: 200, maxHeight: nil)
        #expect(url == photo)
    }

    @Test func aProfileAvatarFromPlexTVKeepsItsVersionStamp() {
        let avatar = URL(string: "https://plex.tv/users/ca3f1c7f9bacea4a/avatar?c=1796677214")!
        let url = BackendFactory.anonymousArtworkURL(.url(avatar, expires: nil),
                                                     baseURL: URL(string: "http://10.0.0.9:32400")!, maxWidth: 200)
        #expect(url == avatar)
        // The `c` stamp changes with the picture, so it stays in the key.
        #expect(ImageCache.key(for: avatar) == avatar)
    }

    @Test func itemReferencesBuildTheirPath() throws {
        let url = try #require(PlexArtworkResolver.url(
            for: .item(id: "3", slot: .backdrop, index: nil, tag: "1796677111"),
            base: URL(string: "http://h:32400")!, token: "t", maxWidth: 1920, maxHeight: nil))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first { $0.name == "url" }?.value == "/library/metadata/3/art/1796677111")
    }
}

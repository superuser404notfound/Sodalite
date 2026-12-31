import Foundation
import Testing
@testable import Sodalite

/// Silo's catalog answers, decoded and mapped the way the services do. The `silo-*` fixtures under
/// `Fixtures/Silo/` were recorded from a local Silo (the small unmatched test library) or copied
/// from Silo's contract fixtures for what that library cannot show (artwork, cast, people).
/// `silo-card-matched.json` is assembled from the contract's `CatalogItem` fields, because neither
/// source has a matched episode card with provider ids.
@Suite("Silo item mapping")
@MainActor
struct SiloItemMappingTests {
    private nonisolated final class BundleToken {}

    nonisolated static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }

    nonisolated static func decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        try SiloClient.decoder.decode(T.self, from: data(name))
    }

    private static func url(_ string: String) -> ArtworkRef {
        .url(URL(string: string)!, expires: nil)
    }

    @Test func librariesMapTheirType() throws {
        let libraries = try Self.decode(SiloUserLibraryCollectionDTO.self, "silo-user-libraries").items
            .map { $0.toMediaLibrary() }
        #expect(libraries.map(\.id) == ["1", "2"])
        #expect(libraries.map(\.name) == ["Movies", "Shows"])
        #expect(libraries.map(\.type) == [.movies, .tvshows])
        // The app's own word, so a pinned tab rebuilds the same type.
        #expect(libraries.map(\.collectionType) == ["movies", "tvshows"])
    }

    @Test func catalogPageCarriesItsCursor() throws {
        let page = try Self.decode(SiloCatalogPageDTO.self, "silo-catalog-page1").toPage()
        #expect(page.items.count == 2)
        #expect(page.nextCursor?.hasPrefix("eyJ2IjoxLCJwIjp7ImEiOnsia2V5cyI6") == true)
        let movie = try #require(page.items.first)
        #expect(movie.id == "local-69a27fd6f32d551dee8cf9dc9e25")
        #expect(movie.playTargetID == "local-69a27fd6f32d551dee8cf9dc9e25")
        #expect(movie.kind == .movie)
        #expect(movie.name == "Test Movie One")
        #expect(movie.productionYear == 2021)
        #expect(movie.communityRating == 7.1)
        #expect(movie.officialRating == "PG-13")
        #expect(movie.genres == ["Drama"])
        #expect(movie.studios == [NamedItem(id: "Alpha Pictures", name: "Alpha Pictures")])
        #expect(movie.overview == "First test movie.")
        #expect(movie.added == ISODateParser.parse("2026-11-28T18:19:10.925Z"))
        #expect(movie.userState?.played == false)
        #expect(movie.userState?.favorite == false)
        #expect(movie.reportsImages)
    }

    /// Sodalite#284: the poster pills come from the card's `overlay_summary`.
    @Test func overlaySummaryBecomesTheFormatSummary() throws {
        func summary(_ json: String) throws -> FormatSummary? {
            try SiloClient.decoder.decode(SiloCatalogItemDTO.self, from: Data(
                #"{"content_id":"m","type":"movie","title":"M"\#(json)}"#.utf8)).toMediaItem().formatSummary
        }
        let uhd = try #require(try summary(#","overlay_summary":{"resolution":"2160p","hdr":"DV HDR10+","audio":"Atmos"}"#))
        #expect(uhd == FormatSummary(lines: 2160, dynamicRange: .dolbyVisionHDR10Plus, hasAtmos: true))
        #expect(MediaBadgeResolver.badges(summary: uhd).pills == ["4K", "DV HDR10+", "ATMOS"])

        let broadcast = try #require(try summary(#","overlay_summary":{"resolution":"1080i","hdr":"HLG","audio":"AC3"}"#))
        #expect(MediaBadgeResolver.badges(summary: broadcast).pills == ["1080i", "HLG"])

        // A bare "HDR" names no type the pill could print.
        #expect(try summary(#","overlay_summary":{"resolution":"720p","hdr":"HDR"}"#)?.dynamicRange == nil)
        #expect(try summary(#","overlay_summary":{"hdr":"DV"}"#)?.dynamicRange == .dolbyVision)
        #expect(try summary(#","overlay_summary":{"hdr":"HDR10"}"#)?.dynamicRange == .hdr10)
        #expect(try summary("") == nil)
    }

    @Test func lastPageHasNoCursor() throws {
        let page = try Self.decode(SiloCatalogPageDTO.self, "silo-catalog-page2").toPage()
        #expect(page.nextCursor == nil)
        #expect(page.total == 3)
        let show = try #require(page.items.first)
        #expect(show.id == "local-53c4dae4118ae6a56b19ee4535e5")
        #expect(show.kind == .series)
        #expect(show.playTargetID == "154053035474091171")
        #expect(show.userState?.unplayedCount == 6)
    }

    @Test func movieDetailCarriesRatingFavoriteAndVersions() throws {
        let movie = try Self.decode(SiloCatalogItemDTO.self, "silo-movie-detail").toMediaItem()
        #expect(movie.id == "local-69a27fd6f32d551dee8cf9dc9e25")
        #expect(movie.userState?.rating == 8)
        #expect(movie.userState?.favorite == true)
        // No runtime on an unmatched movie, so the file's own length stands in.
        #expect(movie.runtime == .seconds(90))
        let version = try #require(movie.versions?.first)
        #expect(movie.versions?.count == 1)
        #expect(version.id == "1")
        #expect(version.container == "mkv")
        #expect(version.size == 13_373_090)
        // Silo counts kbit/s; the Domain counts bit/s, as Jellyfin sends it.
        #expect(version.bitrate == 1_188_000)
        #expect(movie.localTrailerCount == 0)
        #expect(movie.specialFeatureCount == 0)
    }

    @Test func seriesDetailKeepsItsPlayTarget() throws {
        let show = try Self.decode(SiloCatalogItemDTO.self, "silo-series-detail").toMediaItem()
        #expect(show.kind == .series)
        #expect(show.playTargetID == "154053035474091171")
        #expect(show.userState?.unplayedCount == 6)
        #expect(show.versions == [])
    }

    @Test func seasonsCarryTheirSeries() throws {
        let seasons = try Self.decode(SiloSeasonCollectionDTO.self, "silo-seasons").items
            .map { $0.toMediaItem(seriesID: "local-53c4dae4118ae6a56b19ee4535e5", seriesName: "Test Show") }
        #expect(seasons.map(\.id) == ["154053035457313955", "154053035507711139"])
        #expect(seasons.map(\.kind) == [.season, .season])
        #expect(seasons.map(\.indexNumber) == [1, 2])
        #expect(seasons.map(\.childCount) == [3, 3])
        #expect(seasons.map(\.playTargetID) == ["154053035474091171", "154053035507776675"])
        #expect(seasons.first?.seriesId == "local-53c4dae4118ae6a56b19ee4535e5")
        #expect(seasons.first?.seriesName == "Test Show")
        #expect(seasons.first?.userState?.unplayedCount == 3)
    }

    @Test func seasonArtworkIsAFinishedURL() throws {
        let season = try #require(try Self.decode(SiloSeasonCollectionDTO.self, "silo-seasons-artwork").items.first)
            .toMediaItem(seriesID: "s", seriesName: nil)
        #expect(season.artwork.primary == Self.url("https://images.example/season.webp"))
        #expect(season.artwork.placeholders[.primary] == ArtworkPlaceholder(kind: .thumbHash, hash: "placeholder"))
        #expect(season.childCount == 9)
    }

    @Test func episodesCarrySeriesSeasonAndFiles() throws {
        let episodes = try Self.decode(SiloEpisodeCollectionDTO.self, "silo-episodes").items
            .map { $0.toMediaItem(seriesID: "local-53c4dae4118ae6a56b19ee4535e5", seasonID: "154053035457313955") }
        #expect(episodes.map(\.id) == ["154053035474091171", "154053035490868387", "154053035507645603"])
        #expect(episodes.map(\.indexNumber) == [1, 2, 3])
        #expect(episodes.map(\.parentIndexNumber) == [1, 1, 1])
        #expect(episodes.map(\.kind) == [.episode, .episode, .episode])
        let first = try #require(episodes.first)
        #expect(first.seriesId == "local-53c4dae4118ae6a56b19ee4535e5")
        #expect(first.seasonId == "154053035457313955")
        #expect(first.name == "Episode 1")
        // A runtime of 0 is "not known", never a zero-length episode.
        #expect(first.runtime == nil)
        #expect(first.versions == [MediaVersion(id: "3", container: "mkv", size: 13_373_086)])
    }

    @Test func similarCardsCarryPositionRuntimeAndPoster() throws {
        let card = try #require(try Self.decode(SiloCatalogPageDTO.self, "silo-similar").toPage().items.first)
        #expect(card.id == "movie:heat-1995")
        #expect(card.runtime == .seconds(170 * 60))
        #expect(card.userState?.position == .milliseconds(1_200_500))
        #expect(card.artwork.primary == Self.url("https://s3.example.test/poster.jpg"))
        #expect(card.officialRating == "R")
        #expect(card.communityRating == 8.3)
        let percentage = try #require(card.userState?.playedPercentage)
        #expect(abs(percentage - 1200.5 / 10200 * 100) < 0.0001)
    }

    @Test func detailCastBecomesPeople() throws {
        let movie = try Self.decode(SiloCatalogItemDTO.self, "silo-item-cast").toMediaItem()
        #expect(movie.people == [Person(id: "7", name: "Al Pacino", role: "Vincent Hanna", kind: "Actor", artwork: nil)])
        #expect(movie.taglines == ["A Los Angeles crime saga"])
        #expect(movie.userState?.played == true)
        #expect(movie.userState?.favorite == true)
        #expect(movie.versions?.map(\.id) == ["120"])
        #expect(movie.versions?.first?.path == "/media/movies/Heat.mkv")
    }

    @Test func matchedCardCarriesIdsAndEveryImage() throws {
        let page = try Self.decode(SiloCatalogPageDTO.self, "silo-card-matched").toPage()
        // The second entry has a number for a type and is left out on its own.
        #expect(page.items.count == 1)
        let episode = try #require(page.items.first)
        #expect(episode.id == "episode-tvdb-296762-1-5")
        #expect(episode.kind == .episode)
        #expect(episode.seriesId == "series-tvdb-296762")
        #expect(episode.seriesName == "Severance")
        #expect(episode.parentIndexNumber == 1)
        #expect(episode.indexNumber == 5)
        #expect(episode.runtime == .seconds(57 * 60))
        #expect(episode.userState?.position == .seconds(1710))
        #expect(episode.userState?.favorite == true)
        #expect(episode.criticRating == 97)
        #expect(episode.communityRating == 8.4)
        #expect(episode.premiere == ISODateParser.parse("2022-03-11T00:00:00Z"))
        #expect(episode.premiere != nil)
        #expect(episode.premiereDay == DateComponents(year: 2022, month: 3, day: 11))
        #expect(episode.externalIDs == ExternalIDs(tmdb: "3253217", tvdb: "8745327", imdb: "tt14012070"))
        #expect(episode.artwork.primary == Self.url("/api/v2/artwork/stills/w780.f00d.webp?st=SIGNATURE"))
        #expect(episode.artwork.backdrops == [Self.url("https://s3.example.test/backdrops/w1280.beef.webp?X-Amz-Signature=SIGNATURE")])
        #expect(episode.artwork.logo == Self.url("/api/v2/artwork/logos/w500.d00d.webp?st=SIGNATURE"))
        #expect(episode.artwork.seriesPrimary == Self.url("/api/v2/artwork/posters/w500.cafe.webp?st=SIGNATURE"))
        #expect(episode.artwork.parentBackdrops == [Self.url("/api/v2/artwork/backdrops/w1280.babe.webp?st=SIGNATURE")])
        #expect(episode.artwork.placeholders[.primary] == ArtworkPlaceholder(kind: .thumbHash, hash: "3OcRJYB4d3h/iIeHeEh3eIhw+j3A"))
    }

    @Test func boxSetKeepsItsLibrary() throws {
        let boxSet = try #require(try Self.decode(SiloItemBoxSetDTO.self, "silo-item-box-set").boxSet).toMediaItem()
        #expect(boxSet.kind == .boxSet)
        #expect(SiloBoxSetID(boxSet.id) == SiloBoxSetID(id: "3", libraryID: "12"))
        #expect(boxSet.name == "Alien Collection")
        #expect(boxSet.childCount == 2)
        #expect(boxSet.artwork.primary == Self.url("/api/v2/images/collections/3/poster?st=SIGNATURE"))
        #expect(boxSet.artwork.backdrops == [Self.url("https://s3.example.test/alien-backdrop.jpg")])
    }

    @Test func peopleCarryPhotoAndTmdbID() throws {
        let person = try #require(try Self.decode(SiloPersonCollectionDTO.self, "silo-people").items.first)
            .toMediaItem()
        #expect(person.id == "7")
        #expect(person.name == "Al Pacino")
        #expect(person.externalIDs.tmdb == "1158")
        #expect(person.artwork.primary == Self.url("https://cdn.example/people/7.jpg"))
    }

    @Test func filtersUseTheNameAsID() throws {
        let facets = try Self.decode(SiloCatalogFiltersDTO.self, "silo-filters").toServerFacets()
        #expect(facets.genres == ["Comedy", "Drama"])
        #expect(facets.genreIDs == ["comedy": "Comedy", "drama": "Drama"])
        #expect(facets.studios == ["Alpha Pictures", "Beta Studios", "Gamma TV"])
        #expect(facets.studioIDs["gamma tv"] == "Gamma TV")
        #expect(facets.officialRatings == ["PG-13", "R"])
        #expect(facets.audioLanguages.map(\.value) == ["de", "en"])
        #expect(facets.subtitleLanguages.map(\.value) == ["en"])
    }

    // MARK: Domain and artwork

    @Test func playTargetIsLeftOutWhenNil() throws {
        let jellyfin = MediaItem(id: "a", name: "A", kind: .movie)
        let encoded = try JSONEncoder().encode(jellyfin)
        let keys = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any]).keys
        #expect(!keys.contains("playTargetID"))

        let silo = MediaItem(id: "s", name: "S", kind: .series, playTargetID: "e1")
        let back = try JSONDecoder().decode(MediaItem.self, from: JSONEncoder().encode(silo))
        #expect(back.playTargetID == "e1")
    }

    /// Sodalite#298: Silo serves no image by id, so a card and the title logo need the link the item brought.
    @MainActor @Test func posterAndLogoTakeTheItemsLink() {
        let client = SiloClient()
        client.baseURL = URL(string: "https://silo.example.com")!
        let backend = SiloBackend(client: client, serverID: "s")
        let artwork = ArtworkService(backend: { _ in backend })
        let item = MediaItem(id: "m", name: "M", kind: .movie,
                             artwork: ArtworkSet(primary: Self.url("/api/v2/artwork/p.webp?st=a")))
        #expect(artwork.posterURL(for: item)?.path == "/api/v2/artwork/p.webp")
        let logo = artwork.logoURL(itemID: "m", ref: Self.url("/api/v2/artwork/l.png?st=a"), serverID: nil, maxWidth: 400, maxHeight: 200)
        #expect(logo?.path == "/api/v2/artwork/l.png")
        #expect(artwork.logoURL(itemID: "m", ref: nil, serverID: nil, maxWidth: 400, maxHeight: 200) == nil)
    }

    @Test func artworkComesBackAsSent() {
        let backend = SiloBackend(client: {
            let client = SiloClient()
            client.baseURL = URL(string: "https://silo.example.com")!
            return client
        }(), serverID: "s")
        let absolute = Self.url("https://s3.example.test/poster.jpg?X-Amz-Signature=abc")
        let relative = Self.url("/api/v2/artwork/posters/w500.cafe.webp?st=abc")
        #expect(backend.artworkURL(absolute, maxWidth: 300, maxHeight: nil)
                == URL(string: "https://s3.example.test/poster.jpg?X-Amz-Signature=abc"))
        #expect(backend.artworkURL(relative, maxWidth: nil, maxHeight: nil)
                == URL(string: "https://silo.example.com/api/v2/artwork/posters/w500.cafe.webp?st=abc"))
        #expect(backend.playerArtworkURL(relative, maxWidth: 600, quality: 90, allowsTagless: false)
                == backend.artworkURL(relative, maxWidth: nil, maxHeight: nil))
        #expect(backend.artworkURL(.item(id: "x", slot: .primary, index: nil, tag: nil), maxWidth: nil, maxHeight: nil) == nil)
        #expect(backend.imageAuthorization() == nil)
    }

    @Test func relativeArtworkKeepsTheBasePath() {
        let base = URL(string: "https://subpath-silo.example.com/silo/")!
        let resolved = SiloArtworkResolver.resolve(Self.url("/api/v2/artwork/posters/w500.cafe.webp?st=one"), base: base)
        #expect(resolved == URL(string: "https://subpath-silo.example.com/silo/api/v2/artwork/posters/w500.cafe.webp?st=one"))
        #expect(ImageCache.key(for: resolved!) == URL(string: "https://subpath-silo.example.com/silo/api/v2/artwork/posters/w500.cafe.webp"))
        let bare = URL(string: "https://subpath-silo.example.com/silo")!
        #expect(SiloArtworkResolver.resolve(Self.url("/avatars/fox.png"), base: bare)
                == URL(string: "https://subpath-silo.example.com/silo/avatars/fox.png"))
    }

    /// The disk layer under the decoded cache: two signatures of one Silo image are one entry, two
    /// sizes of one Jellyfin image stay two.
    @Test func diskCacheKeysSiloArtworkByPath() throws {
        let cache = URLCache(memoryCapacity: 1 << 20, diskCapacity: 0, directory: nil)
        let base = URL(string: "https://disk-silo.example.com")!
        let morning = try #require(SiloArtworkResolver.resolve(Self.url("/api/v2/artwork/p/w500.ab.webp?st=one"), base: base))
        let evening = try #require(SiloArtworkResolver.resolve(Self.url("/api/v2/artwork/p/w500.ab.webp?st=two"), base: base))
        let bytes = Data("poster".utf8)
        ImageFetch.storeSigned(bytes, response: HTTPURLResponse(url: morning, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                               for: morning, in: cache)
        #expect(ImageFetch.signedCachedData(for: evening, in: cache) == bytes)
        #expect(cache.cachedResponse(for: URLRequest(url: morning)) == nil)

        let jellyfin = URL(string: "https://disk-jelly.example.com/Items/a/Images/Primary?tag=t&maxWidth=300")!
        let bigger = URL(string: "https://disk-jelly.example.com/Items/a/Images/Primary?tag=t&maxWidth=600")!
        #expect(!ImageCacheKey.isSignedArtwork(jellyfin))
        #expect(ImageFetch.signedCachedData(for: bigger, in: cache) == nil)
    }

    /// Silo behind a reverse proxy that also serves Jellyfin: the Silo poster is keyed by path,
    /// every Jellyfin image on that host keeps its query (final review F6).
    @Test func sharedProxyHostKeepsJellyfinImageKeys() {
        let base = URL(string: "http://10.0.0.5:8080")!
        let poster = SiloArtworkResolver.resolve(Self.url("https://shared-proxy.example.com/silo/api/v2/artwork/p/w500.ab.webp?st=one"), base: base)!
        let resigned = URL(string: "https://shared-proxy.example.com/silo/api/v2/artwork/p/w500.ab.webp?st=two")!
        #expect(ImageCache.key(for: poster) == ImageCache.key(for: resigned))
        #expect(ImageCache.key(for: poster) == URL(string: "https://shared-proxy.example.com/silo/api/v2/artwork/p/w500.ab.webp"))

        let small = URL(string: "https://shared-proxy.example.com/jellyfin/Items/X/Images/Primary?tag=T&maxWidth=300")!
        let large = URL(string: "https://shared-proxy.example.com/jellyfin/Items/X/Images/Primary?tag=T&maxWidth=1200")!
        #expect(ImageCache.key(for: small) == small)
        #expect(ImageCache.key(for: large) == large)

        // A presigned object on the same host counts for its own path only.
        let object = SiloArtworkResolver.resolve(Self.url("https://shared-proxy.example.com/bucket/abc.webp?X-Amz-Signature=1"), base: base)!
        #expect(ImageCache.key(for: object) == URL(string: "https://shared-proxy.example.com/bucket/abc.webp"))
        let neighbour = URL(string: "https://shared-proxy.example.com/bucket/other.webp?maxWidth=300")!
        #expect(ImageCache.key(for: neighbour) == neighbour)
    }

    @Test func imageCacheKeysSiloArtworkByPath() {
        let base = URL(string: "https://silo-cache.example.com")!
        let morning = SiloArtworkResolver.resolve(Self.url("/api/v2/artwork/posters/w500.cafe.webp?st=one"), base: base)!
        let evening = SiloArtworkResolver.resolve(Self.url("/api/v2/artwork/posters/w500.cafe.webp?st=two"), base: base)!
        let s3 = SiloArtworkResolver.resolve(Self.url("https://s3-cache.example.test/p.jpg?X-Amz-Signature=one"), base: base)!
        #expect(ImageCache.key(for: morning) == ImageCache.key(for: evening))
        #expect(ImageCache.key(for: morning) == URL(string: "https://silo-cache.example.com/api/v2/artwork/posters/w500.cafe.webp"))
        #expect(ImageCache.key(for: s3) == URL(string: "https://s3-cache.example.test/p.jpg"))
        // The trimmed variant stays apart.
        #expect(ImageCache.key(for: ImageCache.trimmedKey(for: morning))
                == URL(string: "https://silo-cache.example.com/api/v2/artwork/posters/w500.cafe.webp#trimmed"))

        // Jellyfin's query names the size and the version, so it stays in the key. That holds on a
        // Silo's own address too, for a path outside its API (the compat layer's /Items).
        let jellyfin = URL(string: "https://jelly-cache.example.com/Items/abc/Images/Primary?tag=t1&maxWidth=300")!
        #expect(ImageCache.key(for: jellyfin) == jellyfin)
        let compat = URL(string: "https://silo-cache.example.com/Items/abc/Images/Primary?tag=t1&maxWidth=300")!
        #expect(ImageCache.key(for: compat) == compat)
    }
}

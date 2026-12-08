import Foundation
import Testing
@testable import Sodalite

/// The requests a `MediaQuery` turns into on a Plex server. Every operator here was measured
/// against the local PMS: a comma ORs inside one key, a repeated key ANDs, `>`/`<` with `=` are
/// inclusive bounds, and `firstCharacter` honours the same filters as `all`.
@Suite("Plex query encoding")
@MainActor
struct PlexQueryEncodingTests {
    private static func pairs(_ request: PlexRequest) -> [String] {
        request.query.map { "\($0.name)=\($0.value ?? "")" }
    }

    private static func gridQuery() -> MediaQuery {
        MediaQuery(parent: PlexSectionID.libraryID("1", serverID: "s"), kinds: [.movie], sort: [.title], direction: .ascending,
                   page: .first(200), fields: .row)
    }

    @Test func libraryGrid() {
        let encoded = PlexQueryEncoding.encode(Self.gridQuery(), scope: .library(sectionKey: "1"))
        #expect(encoded.request.path == "/library/sections/1/all")
        #expect(Self.pairs(encoded.request) == [
            "type=1", "sort=titleSort", "includeGuids=1",
            "X-Plex-Container-Start=0", "X-Plex-Container-Size=200",
        ])
        #expect(encoded.dropped.isEmpty)
        #expect(!encoded.unanswerable)
    }

    @Test func withoutAParentEverySectionOfTheKindsIsAsked() {
        var query = Self.gridQuery()
        query.parent = nil
        query.kinds = [.movie, .series]
        let encoded = PlexQueryEncoding.encode(query, scope: .library(sectionKey: nil))
        #expect(encoded.request.path == "/library/all")
        #expect(Self.pairs(encoded.request).first == "type=1,2")
    }

    @Test func genreTile() {
        var query = Self.gridQuery()
        query.genres = ["Drama"]
        query.genreIDs = ["9", "10"]
        let pairs = Self.pairs(PlexQueryEncoding.encode(query, scope: .library(sectionKey: "1")).request)
        // Names and the menu's ids both narrow: two keys AND, a comma inside one ORs.
        #expect(pairs.filter { $0.hasPrefix("genre=") } == ["genre=Drama", "genre=9,10"])
    }

    @Test func studioTile() {
        var query = Self.gridQuery()
        query.studioNames = ["CA Film", "Foo"]
        query.studioIDs = ["Bar"]
        let pairs = Self.pairs(PlexQueryEncoding.encode(query, scope: .library(sectionKey: "1")).request)
        // Names replace the menu's ids, the rule `MediaQuery.studioIDs` documents.
        #expect(pairs.filter { $0.hasPrefix("studio=") } == ["studio=CA Film,Foo"])
    }

    @Test func unwatchedFilter() {
        var movies = Self.gridQuery()
        movies.states = [.unplayed]
        #expect(Self.pairs(PlexQueryEncoding.encode(movies, scope: .library(sectionKey: "1")).request)
            .contains("unwatched=1"))

        // A show counts as unwatched while any episode is.
        var shows = Self.gridQuery()
        shows.kinds = [.series]
        shows.states = [.unplayed]
        #expect(Self.pairs(PlexQueryEncoding.encode(shows, scope: .library(sectionKey: "2")).request)
            .contains("unwatchedLeaves=1"))
        shows.states = [.played]
        #expect(Self.pairs(PlexQueryEncoding.encode(shows, scope: .library(sectionKey: "2")).request)
            .contains("unwatchedLeaves=0"))

        var resuming = Self.gridQuery()
        resuming.states = [.resumable]
        #expect(Self.pairs(PlexQueryEncoding.encode(resuming, scope: .library(sectionKey: "1")).request)
            .contains("inProgress=1"))
    }

    @Test func favoritesAreUnanswerableNotWidened() {
        var query = Self.gridQuery()
        query.states = [.favorite]
        #expect(PlexQueryEncoding.encode(query, scope: .library(sectionKey: "1")).unanswerable)
        query.states = []
        query.favoriteOnly = true
        #expect(PlexQueryEncoding.encode(query, scope: .library(sectionKey: "1")).unanswerable)
        // A provider id cannot be filtered on Plex, and widening it would hand out a wrong match.
        query.favoriteOnly = nil
        query.externalID = "tmdb.603"
        #expect(PlexQueryEncoding.encode(query, scope: .library(sectionKey: "1")).unanswerable)
    }

    @Test func yearRange() {
        var query = Self.gridQuery()
        query.years = [2021, 2022]
        query.premieredAfter = ISODateParser.parse("2020-03-01T00:00:00Z")
        query.premieredBefore = ISODateParser.parse("2026-12-08T13:00:00Z")
        let pairs = Self.pairs(PlexQueryEncoding.encode(query, scope: .library(sectionKey: "1")).request)
        #expect(pairs.contains("year=2021,2022"))
        #expect(pairs.contains("originallyAvailableAt>=2020-03-01"))
        #expect(pairs.contains("originallyAvailableAt<=2026-12-08"))
    }

    @Test func sortByDateAddedDescending() {
        var query = Self.gridQuery()
        query.sort = [.dateAdded]
        query.direction = .descending
        let pairs = Self.pairs(PlexQueryEncoding.encode(query, scope: .library(sectionKey: "1")).request)
        #expect(pairs.contains("sort=addedAt:desc"))

        query.sort = [.premiereDate, .productionYear, .title]
        query.direction = .ascending
        #expect(Self.pairs(PlexQueryEncoding.encode(query, scope: .library(sectionKey: "1")).request)
            .contains("sort=originallyAvailableAt,year,titleSort"))

        query.sort = [.random]
        query.direction = nil
        #expect(Self.pairs(PlexQueryEncoding.encode(query, scope: .library(sectionKey: "1")).request)
            .contains("sort=random"))
    }

    @Test func showsSortByTheirNewestEpisode() {
        var query = Self.gridQuery()
        query.kinds = [.series]
        query.sort = [.lastContentAdded]
        query.direction = .descending
        #expect(Self.pairs(PlexQueryEncoding.encode(query, scope: .library(sectionKey: "2")).request)
            .contains("sort=episode.addedAt:desc"))
    }

    @Test func search() {
        let request = PlexQueryEncoding.searchRequest(term: "Mission: Impossible", limit: 30, sectionKey: nil)
        #expect(request.path == "/hubs/search")
        #expect(Self.pairs(request) == ["query=Mission: Impossible", "limit=30", "includeGuids=1"])
        let scoped = PlexQueryEncoding.searchRequest(term: "x", limit: 5, sectionKey: "2")
        #expect(Self.pairs(scoped).contains("sectionId=2"))
    }

    @Test func firstPageAndALaterPage() {
        var query = Self.gridQuery()
        query.page = .offset(start: 400, limit: 200)
        let pairs = Self.pairs(PlexQueryEncoding.encode(query, scope: .library(sectionKey: "1")).request)
        #expect(pairs.suffix(2) == ["X-Plex-Container-Start=400", "X-Plex-Container-Size=200"])

        // A count asks for no titles at all; Plex still answers the total.
        query.page = .offset(start: nil, limit: 0)
        let count = PlexQueryEncoding.encode(query, scope: .library(sectionKey: "1"))
        #expect(count.countOnly)
        #expect(Self.pairs(count.request).suffix(2) == ["X-Plex-Container-Start=0", "X-Plex-Container-Size=0"])
    }

    @Test func letterJump() throws {
        var base = Self.gridQuery()
        base.states = [.unplayed]
        let query = try #require(AlphabetIndex.countQuery(for: "U", base: base, descending: false))
        let encoded = PlexQueryEncoding.encode(query, scope: .library(sectionKey: "1"))
        #expect(encoded.request.path == "/library/sections/1/firstCharacter")
        // The grid's filters stay, so the count is a slot in the filtered grid; order and paging do not matter.
        #expect(Self.pairs(encoded.request) == ["type=1", "unwatched=1"])
        let bound = try #require(encoded.letterBound)

        let letters = try PlexItemMappingTests.container("plex-first-character").directories
        #expect(bound.count(in: letters) == 2)
        #expect(PlexLetterBound.before("t").count(in: letters) == 0)

        let wider = letters + [PlexDirectoryDTO(key: "#", title: "#", size: 3),
                               PlexDirectoryDTO(key: "A", title: "A", size: 4),
                               PlexDirectoryDTO(key: "Ö", title: "Ö", size: 1)]
        #expect(PlexLetterBound.before("u").count(in: wider) == 10)
        #expect(PlexLetterBound.before("b").count(in: wider) == 7)
        // Descending: everything at or past the next letter comes first.
        #expect(PlexLetterBound.fromOrAfter("u").count(in: wider) == 0)
        #expect(PlexLetterBound.fromOrAfter("t").count(in: wider) == 2)
        #expect(PlexLetterBound.fromOrAfter("p").count(in: wider) == 2)
        #expect(PlexLetterBound.fromOrAfter("o").count(in: wider) == 3)
        #expect(PlexLetterBound.fromOrAfter("a").count(in: wider) == 7)
        #expect(PlexLetterBound.fromOrAfter("{").count(in: wider) == 0)

        // A first character outside Latin ranks with `#`, as `AlphabetIndex.letter(for:)` files it.
        let cyrillic = [PlexDirectoryDTO(key: "Я", title: "Я", size: 5), PlexDirectoryDTO(key: "A", title: "A", size: 1)]
        #expect(PlexLetterBound.before("b").count(in: cyrillic) == 6)
        #expect(PlexLetterBound.before("a").count(in: cyrillic) == 5)
        #expect(AlphabetIndex.letter(for: "Яблоко") == "#")
    }

    @Test func episodesOfAShowFilterThroughTheWholeLibrary() {
        var query = MediaQuery(kinds: [.episode], sort: [.dateAdded], direction: .descending,
                               page: .first(1), fields: .minimal)
        query.parent = "3"
        query.states = [.played]
        let encoded = PlexQueryEncoding.encode(query, scope: .show("3"))
        #expect(encoded.request.path == "/library/all")
        #expect(Self.pairs(encoded.request) == [
            "type=4", "show.id=3", "sort=addedAt:desc", "unwatched=0",
            "X-Plex-Container-Start=0", "X-Plex-Container-Size=1",
        ])
        #expect(PlexQueryEncoding.encode(query, scope: .season("4")).request.query.contains(URLQueryItem(name: "season.id", value: "4")))
    }

    @Test func collectionMembersAreItsChildren() {
        var query = MediaQuery(parent: "77", sort: [.premiereDate], direction: .ascending,
                               page: .first(100), fields: .detail)
        query.recursive = false
        let encoded = PlexQueryEncoding.encode(query, scope: .collection("77"))
        #expect(encoded.request.path == "/library/collections/77/children")
    }

    @Test func whatPlexCannotFilterIsNamed() {
        var query = Self.gridQuery()
        query.hasTrailer = true
        query.tags = ["4K HDR"]
        query.is3D = true
        query.seriesStatus = [.ended]
        let encoded = PlexQueryEncoding.encode(query, scope: .library(sectionKey: "1"))
        #expect(encoded.dropped == ["hasTrailer", "is3D", "seriesStatus", "tags"])
        #expect(!encoded.unanswerable)
    }

    @Test func resolutionAndLanguagesFilter() {
        var query = Self.gridQuery()
        query.is4K = true
        query.audioLanguages = ["de-DE"]
        query.subtitleLanguages = ["en-US"]
        let pairs = Self.pairs(PlexQueryEncoding.encode(query, scope: .library(sectionKey: "1")).request)
        #expect(pairs.contains("resolution=4k"))
        #expect(pairs.contains("audioLanguage=de-DE"))
        #expect(pairs.contains("subtitleLanguage=en-US"))
        query.is4K = nil
        query.isHD = true
        #expect(Self.pairs(PlexQueryEncoding.encode(query, scope: .library(sectionKey: "1")).request)
            .contains("resolution=1080,720"))
    }

    @Test func filterSupportSaysWhatPlexDoes() {
        // Genre names and ids combine (two `genre` keys AND); the detail flags (trailers, extras,
        // theme songs, 3D, disc kinds) have no Plex filter.
        #expect(PlexCapabilities.value.filterSupport == FilterSupport(detailFlags: false, genreNamesAndIDsCombine: true))
    }

    /// Silo and Plex behind one host: the token leaves first, then the signed-path rule still applies.
    @Test func imageKeyDropsTokenThenSignature() {
        ImageCacheKey.registerSignedArtwork(URL(string: "http://10.88.0.1:8080/api/v2/artwork/x?sig=1")!, serverBase: nil)
        ImageCacheKey.registerTokenInQuery(URL(string: "http://10.88.0.1:8080/photo/:/transcode")!, name: "X-Plex-Token")
        let silo = URL(string: "http://10.88.0.1:8080/api/v2/artwork/x?sig=2&X-Plex-Token=t")!
        #expect(ImageCache.key(for: silo) == URL(string: "http://10.88.0.1:8080/api/v2/artwork/x")!)
        let plex = URL(string: "http://10.88.0.1:8080/photo/:/transcode?url=%2Fa&width=3&X-Plex-Token=t")!
        #expect(ImageCache.key(for: plex) == URL(string: "http://10.88.0.1:8080/photo/:/transcode?url=%2Fa&width=3")!)
    }

    @Test func imageKeyDropsToken() throws {
        let base = URL(string: "http://10.77.0.5:32400")!
        let url = try #require(PlexArtworkResolver.url(
            for: .url(URL(string: "/library/metadata/1/thumb/17")!, expires: nil),
            base: base, token: "first-token", maxWidth: 300, maxHeight: nil))
        let key = ImageCache.key(for: url)
        let items = URLComponents(url: key, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(!items.contains { $0.name == "X-Plex-Token" })
        #expect(items.contains { $0.name == "url" && $0.value == "/library/metadata/1/thumb/17" })
        #expect(items.contains { $0.name == "width" && $0.value == "300" })

        // Another token for the same picture is the same entry.
        let other = try #require(PlexArtworkResolver.url(
            for: .url(URL(string: "/library/metadata/1/thumb/17")!, expires: nil),
            base: base, token: "second-token", maxWidth: 300, maxHeight: nil))
        #expect(ImageCache.key(for: other) == key)

        // A server that is no Plex keeps its query whole.
        let jellyfin = URL(string: "http://10.77.0.6:8096/Items/1/Images/Primary?tag=abc&X-Plex-Token=x")!
        #expect(ImageCache.key(for: jellyfin) == jellyfin)
    }

    /// `Cache.db` stores the response's URL too, so the stored response names the key, not the
    /// token-bearing URL the picture came from.
    @Test func diskCacheStoresNoTokenInTheResponse() throws {
        let cache = URLCache(memoryCapacity: 1 << 20, diskCapacity: 0, directory: nil)
        let url = try #require(PlexArtworkResolver.url(
            for: .url(URL(string: "/library/metadata/2/thumb/17")!, expires: nil),
            base: URL(string: "http://10.77.0.7:32400")!, token: "secret-token", maxWidth: 300, maxHeight: nil))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                    headerFields: ["Content-Type": "image/jpeg"]))
        ImageFetch.storeSigned(Data("poster".utf8), response: response, for: url, in: cache)

        let stored = try #require(cache.cachedResponse(for: URLRequest(url: ImageCache.key(for: url))))
        #expect(stored.data == Data("poster".utf8))
        #expect(stored.response.url?.absoluteString.contains("secret-token") == false)
        #expect((stored.response as? HTTPURLResponse)?.statusCode == 200)
        #expect((stored.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") == "image/jpeg")
    }
}

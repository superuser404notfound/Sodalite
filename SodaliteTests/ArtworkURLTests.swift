import Foundation
import Testing
@testable import Sodalite

/// Image URLs as the app requested them before artwork became references. Every expected value is a
/// literal captured from the old image service, so a change to the string shows up here first.
@MainActor
struct ArtworkURLTests {
    private static let activeBase = "http://nas:8096"

    private func registry(activeBase: String = Self.activeBase, kind: ServerKind = .jellyfin) -> ServerSessionRegistry {
        let http = HTTPClient()
        let live = JellyfinClient(httpClient: http)
        live.baseURL = URL(string: activeBase)
        live.accessToken = "tok-a"
        live.serverKind = kind
        let registry = ServerSessionRegistry(activeClient: live, httpClient: http)
        registry.apply(
            active: (JellyfinServer(id: "a", name: "A", internalURL: URL(string: activeBase), externalURL: nil), "u-a"),
            secondaries: [ParticipantCandidate(
                server: JellyfinServer(id: "b", name: "B", internalURL: URL(string: "http://other:8097"), externalURL: nil),
                credential: SessionCredential(userID: "u-b", token: "tok-b"))],
            baseURL: { $0.url })
        return registry
    }

    /// Wired the way the container wires it.
    private func service(activeBase: String = Self.activeBase, kind: ServerKind = .jellyfin) -> ArtworkService {
        let registry = registry(activeBase: activeBase, kind: kind)
        return ArtworkService(backend: { registry.session(forServerID: $0).backend })
    }

    private func item(_ json: String) throws -> JellyfinItem {
        try JSONDecoder().decode(JellyfinItem.self, from: Data(json.utf8))
    }

    private var movie: JellyfinItem {
        get throws {
            try item(#"{"Id":"m1","Name":"M","Type":"Movie","ImageTags":{"Primary":"pm","Logo":"lg","Thumb":"th"},"BackdropImageTags":["b0","b1"]}"#)
        }
    }

    private var episodeWithImage: JellyfinItem {
        get throws {
            try item(#"{"Id":"e1","Name":"E","Type":"Episode","SeriesId":"s1","ImageTags":{"Primary":"pe"},"SeriesPrimaryImageTag":"ps","ParentBackdropImageTags":["pb0"]}"#)
        }
    }

    private var episodeWithoutImage: JellyfinItem {
        get throws {
            try item(#"{"Id":"e2","Name":"E","Type":"Episode","SeriesId":"s1","SeriesPrimaryImageTag":"ps"}"#)
        }
    }

    private var episodeWithParentBackdrop: JellyfinItem {
        get throws {
            try item(#"{"Id":"e3","Name":"E","Type":"Episode","SeriesId":"s1","SeriesPrimaryImageTag":"ps","ParentBackdropImageTags":["pb0"]}"#)
        }
    }

    private var track: JellyfinItem {
        get throws {
            try item(#"{"Id":"t1","Name":"T","Type":"Audio","AlbumId":"al1","AlbumPrimaryImageTag":"pa","ImageTags":{"Primary":"pt"}}"#)
        }
    }

    private var folder: JellyfinItem {
        get throws {
            try item(#"{"Id":"f1","Name":"F","Type":"Folder","ImageTags":{"Primary":"pf","Thumb":"tf"},"BackdropImageTags":["bf"]}"#)
        }
    }

    private var secondaryMovie: JellyfinItem {
        get throws {
            try item(#"{"Id":"m2","Name":"M","Type":"Movie","ServerId":"b","ImageTags":{"Primary":"p2"}}"#)
        }
    }

    private var departedServerMovie: JellyfinItem {
        get throws {
            try item(#"{"Id":"m3","Name":"M","Type":"Movie","ServerId":"gone","ImageTags":{"Primary":"p3"}}"#)
        }
    }

    @Test func moviePoster() throws {
        #expect(service().posterURL(for: try movie, maxWidth: 400)?.absoluteString
            == "http://nas:8096/Items/m1/Images/Primary?tag=pm&maxWidth=400&quality=90&api_key=tok-a&ApiKey=tok-a")
    }

    @Test func episodeWithItsOwnPrimary() throws {
        #expect(service().posterURL(for: try episodeWithImage, maxWidth: 400)?.absoluteString
            == "http://nas:8096/Items/e1/Images/Primary?tag=pe&maxWidth=400&quality=90&api_key=tok-a&ApiKey=tok-a")
        #expect(service().episodeThumbnailURL(for: try episodeWithImage, maxWidth: 640)?.absoluteString
            == "http://nas:8096/Items/e1/Images/Primary?tag=pe&maxWidth=640&quality=90&api_key=tok-a&ApiKey=tok-a")
    }

    @Test func episodeFallsBackToTheSeriesPoster() throws {
        #expect(service().posterURL(for: try episodeWithoutImage, maxWidth: 400)?.absoluteString
            == "http://nas:8096/Items/s1/Images/Primary?tag=ps&maxWidth=400&quality=90&api_key=tok-a&ApiKey=tok-a")
        #expect(service().episodeThumbnailURL(for: try episodeWithoutImage, maxWidth: 640)?.absoluteString
            == "http://nas:8096/Items/s1/Images/Primary?tag=ps&maxWidth=640&quality=90&api_key=tok-a&ApiKey=tok-a")
        #expect(service().seriesArtworkURL(for: try episodeWithoutImage, maxWidth: 640)?.absoluteString
            == "http://nas:8096/Items/s1/Images/Primary?tag=ps&maxWidth=640&quality=90&api_key=tok-a&ApiKey=tok-a")
    }

    @Test func backdropTakesTheFirstOfSeveral() throws {
        #expect(service().backdropURL(for: try movie, maxWidth: 1920)?.absoluteString
            == "http://nas:8096/Items/m1/Images/Backdrop?tag=b0&maxWidth=1920&quality=90&api_key=tok-a&ApiKey=tok-a")
    }

    @Test func parentBackdrop() throws {
        let episode = try episodeWithParentBackdrop
        let expected = "http://nas:8096/Items/s1/Images/Backdrop?tag=pb0&maxWidth=1920&quality=90&api_key=tok-a&ApiKey=tok-a"
        #expect(service().parentBackdropURL(for: episode, maxWidth: 1920)?.absoluteString == expected)
        #expect(service().backdropURL(for: episode, maxWidth: 1920)?.absoluteString == expected)
        #expect(service().seriesArtworkURL(for: episode, maxWidth: 1920)?.absoluteString == expected)
        #expect(service().episodeThumbnailURL(for: episode, maxWidth: 1920)?.absoluteString == expected)
    }

    @Test func taglessLogoByItemID() throws {
        #expect(service().imageURL(itemID: "m1", slot: .logo, maxWidth: 800, maxHeight: 300)?.absoluteString
            == "http://nas:8096/Items/m1/Images/Logo?maxWidth=800&maxHeight=300&quality=90&api_key=tok-a&ApiKey=tok-a")
    }

    @Test func channelLogoByHeight() throws {
        #expect(service().imageURL(itemID: "c1", slot: .primary, tag: "cl", maxHeight: 120)?.absoluteString
            == "http://nas:8096/Items/c1/Images/Primary?tag=cl&maxHeight=120&quality=90&api_key=tok-a&ApiKey=tok-a")
    }

    @Test func musicCoverFromTheAlbum() throws {
        #expect(service().musicCoverURL(for: try track, maxWidth: 600)?.absoluteString
            == "http://nas:8096/Items/al1/Images/Primary?tag=pa&maxWidth=600&quality=90&api_key=tok-a&ApiKey=tok-a")
    }

    @Test func folderBrowseArtPrefersThumb() throws {
        #expect(service().folderBrowseArtworkURL(for: try folder, maxWidth: 640)?.absoluteString
            == "http://nas:8096/Items/f1/Images/Thumb?tag=tf&maxWidth=640&quality=90&api_key=tok-a&ApiKey=tok-a")
    }

    @Test func libraryArtwork() throws {
        let library = MediaLibrary(id: "lib", name: "Movies", collectionType: "movies", artwork: ArtworkSet(
            primary: .item(id: "lib", slot: .primary, index: nil, tag: "pl"),
            thumb: .item(id: "lib", slot: .thumb, index: nil, tag: "tl")))
        #expect(service().libraryArtworkURL(for: library, maxWidth: 640)?.absoluteString
            == "http://nas:8096/Items/lib/Images/Primary?tag=pl&maxWidth=640&quality=90&api_key=tok-a&ApiKey=tok-a")
    }

    @Test func personImage() throws {
        #expect(service().personImageURL(personID: "p1", tag: "pp", maxWidth: 200)?.absoluteString
            == "http://nas:8096/Items/p1/Images/Primary?tag=pp&maxWidth=200&quality=90&api_key=tok-a&ApiKey=tok-a")
        #expect(service().personImageURL(personID: "p1", tag: nil, maxWidth: 200) == nil)
    }

    @Test func userAvatar() throws {
        #expect(service().userProfileImageURL(.user(id: "u1", tag: "ua"), maxWidth: 200)?.absoluteString
            == "http://nas:8096/Users/u1/Images/Primary?tag=ua&maxWidth=200&quality=90&api_key=tok-a&ApiKey=tok-a")
        #expect(service().userProfileImageURL(.user(id: "u1", tag: "ua"), baseURL: URL(string: "http://elsewhere:8096/")!,
                                              maxWidth: 200)?.absoluteString
            == "http://elsewhere:8096/Users/u1/Images/Primary?tag=ua&maxWidth=200&quality=90")
    }

    @Test func secondaryServerItemUsesItsOwnAddressAndToken() throws {
        #expect(service().posterURL(for: try secondaryMovie, maxWidth: 400)?.absoluteString
            == "http://other:8097/Items/m2/Images/Primary?tag=p2&maxWidth=400&quality=90&api_key=tok-b&ApiKey=tok-b")
        #expect(service().personImageURL(personID: "p1", tag: "pp", maxWidth: 200, serverID: "b")?.absoluteString
            == "http://other:8097/Items/p1/Images/Primary?tag=pp&maxWidth=200&quality=90&api_key=tok-b&ApiKey=tok-b")
    }

    @Test func departedServerFallsBackToTheActiveOne() throws {
        #expect(service().posterURL(for: try departedServerMovie, maxWidth: 400)?.absoluteString
            == "http://nas:8096/Items/m3/Images/Primary?tag=p3&maxWidth=400&quality=90&api_key=tok-a&ApiKey=tok-a")
    }

    @Test func trailingSlashBaseDoesNotDoubleTheSlash() throws {
        #expect(service(activeBase: "http://nas:8096/jf/").posterURL(for: try movie, maxWidth: 400)?.absoluteString
            == "http://nas:8096/jf/Items/m1/Images/Primary?tag=pm&maxWidth=400&quality=90&api_key=tok-a&ApiKey=tok-a")
    }

    /// Emby goes through the Jellyfin client and asks for its images at the same paths.
    @Test func embyServerGetsTheSameURLs() throws {
        #expect(service(kind: .emby).posterURL(for: try movie, maxWidth: 400)?.absoluteString
            == "http://nas:8096/Items/m1/Images/Primary?tag=pm&maxWidth=400&quality=90&api_key=tok-a&ApiKey=tok-a")
    }

    /// The series poster a download stores, which asks without a tag when the item carries none.
    @Test func downloadSeriesPosterWithoutTag() throws {
        #expect(service().imageURL(itemID: "s1", slot: .primary, tag: nil, maxWidth: 600)?.absoluteString
            == "http://nas:8096/Items/s1/Images/Primary?maxWidth=600&quality=90&api_key=tok-a&ApiKey=tok-a")
    }

    /// Only a backdrop past the first names its index, so the first keeps the path it always had.
    @Test func laterBackdropNamesItsIndex() throws {
        let second = try #require(try movie.artwork.backdrops.dropFirst().first)
        #expect(service().url(second, serverID: nil, maxWidth: 1920)?.absoluteString
            == "http://nas:8096/Items/m1/Images/Backdrop/1?tag=b1&maxWidth=1920&quality=90&api_key=tok-a&ApiKey=tok-a")
    }

    @Test func presignedURLPassesThrough() {
        let url = URL(string: "https://cdn.example/x.jpg?sig=1")!
        #expect(service().url(.url(url, expires: nil), serverID: nil, maxWidth: 400) == url)
    }
}

struct ArtworkMappingTests {
    private func item(_ json: String) throws -> JellyfinItem {
        try JSONDecoder().decode(JellyfinItem.self, from: Data(json.utf8))
    }

    @Test func jellyfinItemBuildsItsArtworkSet() throws {
        let json = #"{"Id":"e1","Name":"E","Type":"Episode","SeriesId":"s1","AlbumId":"al1","#
            + #""ImageTags":{"Primary":"p","Backdrop":"bx","Thumb":"t","Logo":"l","Banner":"bn"},"#
            + #""BackdropImageTags":["b0","b1"],"ParentBackdropImageTags":["pb0","pb1"],"#
            + #""SeriesPrimaryImageTag":"sp","AlbumPrimaryImageTag":"ap"}"#
        let set = try item(json).artwork
        #expect(set.primary == .item(id: "e1", slot: .primary, index: nil, tag: "p"))
        #expect(set.thumb == .item(id: "e1", slot: .thumb, index: nil, tag: "t"))
        #expect(set.logo == .item(id: "e1", slot: .logo, index: nil, tag: "l"))
        #expect(set.banner == .item(id: "e1", slot: .banner, index: nil, tag: "bn"))
        #expect(set.backdrops == [
            .item(id: "e1", slot: .backdrop, index: 0, tag: "b0"),
            .item(id: "e1", slot: .backdrop, index: 1, tag: "b1"),
        ])
        #expect(set.parentBackdrops == [
            .item(id: "s1", slot: .backdrop, index: 0, tag: "pb0"),
            .item(id: "s1", slot: .backdrop, index: 1, tag: "pb1"),
        ])
        #expect(set.seriesPrimary == .item(id: "s1", slot: .primary, index: nil, tag: "sp"))
        #expect(set.albumPrimary == .item(id: "al1", slot: .primary, index: nil, tag: "ap"))
        #expect(set.placeholders.isEmpty)
    }

    @Test func episodeWithoutImageFallsBackToSeries() throws {
        let episode = try item(#"{"Id":"e2","Name":"E","Type":"Episode","SeriesId":"s1","SeriesPrimaryImageTag":"ps"}"#)
        #expect(episode.artwork.primary == nil)
        #expect(episode.artwork.backdrops.isEmpty)
        #expect(episode.artwork.seriesPrimary == .item(id: "s1", slot: .primary, index: nil, tag: "ps"))
    }

    /// Parent backdrops need the series to address them, as the old URL builder did.
    @Test func parentBackdropsWithoutSeriesAreDropped() throws {
        let orphan = try item(#"{"Id":"x","Name":"X","Type":"Episode","ParentBackdropImageTags":["pb0"]}"#)
        #expect(orphan.artwork.parentBackdrops.isEmpty)
    }

    @Test func noImageTagsMeansAnEmptySet() throws {
        let bare = try item(#"{"Id":"x","Name":"X","Type":"Movie"}"#)
        #expect(bare.artwork == ArtworkSet())
    }
}

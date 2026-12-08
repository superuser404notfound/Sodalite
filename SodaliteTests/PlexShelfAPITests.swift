import Foundation
import Testing
@testable import Sodalite

/// The Top Shelf on a Plex server: the client that reads Continue Watching and On Deck with the
/// app's headers, and the cell artwork, whose URLs carry the server token in their query.
@Suite(.serialized)
struct PlexShelfAPITests {
    private nonisolated static let base = URL(string: "https://10-20-20-219.c5b5b46d.plex.direct:32400")!

    private static func plexSession(token: String = "srv-token") -> SharedSession {
        SharedSession(baseURL: base, userID: PlexTestData.accountA, accessToken: token,
                      backend: .plex, deviceID: "device-1")
    }

    private nonisolated static func fixture(_ name: String) -> String {
        String(decoding: (try? ServerProbeBackendTests.fixture(name)) ?? Data(), as: UTF8.self)
    }

    private nonisolated static func answerByPath(_ request: URLRequest) -> (Int, String) {
        switch request.url?.path {
        case "/hubs/continueWatching": (200, fixture("plex-continue-watching"))
        case "/library/onDeck": (200, fixture("plex-on-deck"))
        default: (404, "")
        }
    }

    @Test func shelfReadsContinueWatchingWithHeaders() async throws {
        PlexShelfStub.reset(Self.answerByPath)
        let api = PlexShelfAPI(session: Self.plexSession(), urlSession: PlexShelfStub.session)
        let resume = try await api.resume()
        let nextUp = try await api.nextUp()

        let sent = PlexShelfStub.requests
        #expect(sent.compactMap(\.url?.path).sorted() == ["/hubs/continueWatching", "/library/onDeck"])
        for request in sent {
            let headers = request.allHTTPHeaderFields ?? [:]
            #expect(headers["X-Plex-Token"] == "srv-token")
            #expect(headers["Accept"] == "application/json")
            #expect(headers["X-Plex-Client-Identifier"] == "device-1")
            for (name, value) in PlexClientHeaders.headers(deviceID: "device-1") {
                #expect(headers[name] == value)
            }
            // The token goes in the header, never the query.
            #expect(request.url?.query == nil)
        }

        // The hub also lists episode 6, which nobody started: that one is Next Up's.
        #expect(resume.map(\.id) == ["1"])
        let movie = try #require(resume.first)
        #expect(movie.type == .movie)
        #expect(movie.name == "Test Movie One")
        #expect(movie.userData?.playbackPositionTicks == 650_000_000)
        #expect(movie.runTimeTicks == 900_230_000)
        #expect(movie.topShelfProgress.map { abs($0 - 65000.0 / 90023.0) < 0.001 } == true)
        let played = try #require(movie.userData?.lastPlayedDate.flatMap(ISODateParser.parseMilliseconds))
        #expect(played == Date(timeIntervalSince1970: 1_796_692_768))

        // On Deck also lists the movie in progress, which is Continue Watching's.
        #expect(nextUp.map(\.id) == ["6"])
        let episode = try #require(nextUp.first)
        #expect(episode.type == .episode)
        #expect(episode.seriesName == "The Test")
        #expect(episode.seriesId == "3")
        #expect(episode.parentIndexNumber == 1)
        #expect(episode.indexNumber == 2)
        #expect(episode.topShelfTitle() == EpisodeMetadataFormatter.label(seriesName: "The Test", season: 1,
                                                                           episode: 2, title: "Trust in the Plan"))
        #expect(episode.providerIds?["Tmdb"] == "2186978")
        #expect(episode.providerIds?["Imdb"] == "tt11347742")
    }

    /// An episode's still is its own `thumb`, its backdrop the show's `art`; a movie's backdrop its `art`.
    @Test func shelfArtworkFollowsTheApp() async throws {
        PlexShelfStub.reset(Self.answerByPath)
        let api = PlexShelfAPI(session: Self.plexSession(), urlSession: PlexShelfStub.session)
        let movie = try #require(try await api.resume().first)
        let episode = try #require(try await api.nextUp().first)

        let picture = { (item: TopShelfItem, choice: TopShelfArtwork.Choice) in
            item.topShelfImageURL(baseURL: Self.base, token: "srv-token", artwork: choice).flatMap(PlexShelfLink.picturePath)
        }
        #expect(picture(episode, .still) == "/library/metadata/6/thumb/1796677111")
        #expect(picture(episode, .thumb) == "/library/metadata/3/art/1796677111")
        #expect(picture(episode, .backdrop) == "/library/metadata/3/art/1796677111")
        #expect(picture(movie, .thumb) == "/library/metadata/1/art/1796677109")

        let url = try #require(movie.topShelfImageURL(baseURL: Self.base, token: "srv-token", artwork: .thumb))
        #expect(url.host == Self.base.host)
        #expect(url.path == "/photo/:/transcode")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.first { $0.name == "X-Plex-Token" }?.value == "srv-token")
        #expect(query.first { $0.name == "width" }?.value == String(ImageWidth.topShelfSource))
    }

    /// The token rotates and rides in the query; the cell file and the app's image cache key it out.
    @MainActor
    @Test func shelfImageKeysDropToken() throws {
        let movie = TopShelfItem(id: "1", name: "Test Movie One", type: .movie, seriesName: nil, seriesId: nil,
                                 parentIndexNumber: nil, indexNumber: nil, imageTags: nil, backdropImageTags: nil,
                                 parentBackdropImageTags: nil, parentThumbImageTag: nil, parentThumbItemId: nil,
                                 runTimeTicks: 900_230_000,
                                 userData: TopShelfUserData(playedPercentage: nil, playbackPositionTicks: 650_000_000,
                                                            lastPlayedDate: nil),
                                 providerIds: nil,
                                 plexArtwork: TopShelfSiloArtwork(primary: "/library/metadata/1/thumb/1796677109",
                                                                  backdrop: "/library/metadata/1/art/1796677109"))
        let cell = { (token: String, choice: TopShelfArtwork.Choice) in
            movie.artworkCell(session: Self.plexSession(token: token), artwork: choice)
        }
        let first = try #require(cell("srv-token-one", .thumb))
        let rotated = try #require(cell("srv-token-two", .thumb))
        let name = { (cell: ResumeBarArtwork.Cell) in ResumeBarArtwork.name(for: cell, accent: 0xFF0000) }
        #expect(name(first) == name(rotated))
        #expect(!name(first).contains("srv-token"))
        #expect(!name(first).contains("Plex"))

        // Two pictures of one item get two files, though the transcoder path is the same for both.
        let backdrop = try #require(PlexShelfLink.image("/library/metadata/1/art/1796677109", on: Self.base, token: "t"))
        let posterURL = try #require(PlexShelfLink.image("/library/metadata/1/thumb/1796677109", on: Self.base, token: "t"))
        #expect(backdrop.path == posterURL.path)
        #expect(ResumeBarFile.pathDigest(backdrop) != ResumeBarFile.pathDigest(posterURL))
        #expect(ResumeBarFile.pathDigest(backdrop) == ResumeBarFile.pathDigest(first.remote))

        // The app's cache drops the token for a Plex address its resolver has registered.
        _ = PlexArtworkResolver.url(for: .url(URL(string: "/library/metadata/1/art/1796677109")!, expires: nil),
                                    base: Self.base, token: "srv-token-one", maxWidth: 300, maxHeight: nil)
        let key = ImageCache.key(for: first.remote)
        #expect(!key.absoluteString.contains("srv-token"))
        #expect(ImageCache.key(for: rotated.remote) == key)
        #expect(PlexShelfLink.carriesToken(first.remote))
    }

    /// A refused token fails the read; the feed answers the cached rows, as for any server that
    /// does not answer. The app fetches a new token from plex.tv and rewrites the slot.
    @Test func shelfRefusalFallsBackToCache() async throws {
        PlexShelfStub.reset { _ in (401, "") }
        let session = Self.plexSession()
        let cached = { (id: String) in
            TopShelfItem(id: id, name: id, type: .movie, seriesName: nil, seriesId: nil, parentIndexNumber: nil,
                         indexNumber: nil, imageTags: nil, backdropImageTags: nil, parentBackdropImageTags: nil,
                         parentThumbImageTag: nil, parentThumbItemId: nil, runTimeTicks: nil, userData: nil,
                         providerIds: nil)
        }
        let cache = TopShelfCache(serverURL: Self.base.absoluteString, userID: session.userID,
                                  resume: [cached("cached-movie")], nextUp: [cached("cached-episode")])
        let feed = await TopShelfFeed.load(sessions: ShelfSessions(active: session), hidden: nil,
                                           cache: { cache },
                                           api: { PlexShelfAPI(session: $0, urlSession: PlexShelfStub.session) })
        #expect(PlexShelfStub.requests.count == 2)
        #expect(feed.usedCache)
        #expect(feed.resume.map(\.id) == ["cached-movie"])
        #expect(feed.nextUp.map(\.id) == ["cached-episode"])
        #expect(!feed.resumeFetched && !feed.nextUpFetched)
    }

    @Test func backendPicksThePlexClient() {
        #expect(ShelfAPIs.make(for: Self.plexSession()) is PlexShelfAPI)
    }

    /// A cached Plex row keeps its picture paths, not a URL with yesterday's token in it.
    @Test func cachedPlexItemKeepsPathsWithoutToken() throws {
        PlexShelfStub.reset(Self.answerByPath)
        let item = TopShelfItem(id: "1", name: "m", type: .movie, seriesName: nil, seriesId: nil,
                                parentIndexNumber: nil, indexNumber: nil, imageTags: nil, backdropImageTags: nil,
                                parentBackdropImageTags: nil, parentThumbImageTag: nil, parentThumbItemId: nil,
                                runTimeTicks: nil, userData: nil, providerIds: nil,
                                plexArtwork: TopShelfSiloArtwork(backdrop: "/library/metadata/1/art/1"))
        let data = try JSONEncoder().encode(item)
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains("SodalitePlexArtwork"))
        #expect(!json.contains("X-Plex-Token"))
        let back = try JSONDecoder().decode(TopShelfItem.self, from: data)
        #expect(back.plexArtwork?.backdrop == "/library/metadata/1/art/1")

        // And a Jellyfin item's cache JSON names no Plex key.
        let plain = try JSONEncoder().encode(TopShelfItem(id: "j", name: "j", type: .movie, seriesName: nil, seriesId: nil,
                                                          parentIndexNumber: nil, indexNumber: nil, imageTags: nil,
                                                          backdropImageTags: nil, parentBackdropImageTags: nil,
                                                          parentThumbImageTag: nil, parentThumbItemId: nil,
                                                          runTimeTicks: nil, userData: nil, providerIds: nil))
        #expect(!String(decoding: plain, as: UTF8.self).contains("Plex"))
    }
}

/// `ShelfStub`'s twin for this suite, so the two suites never share one handler.
nonisolated final class PlexShelfStub: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> (Int, String)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler = { _ in (404, "") }
    nonisolated(unsafe) private static var sent: [URLRequest] = []

    static func reset(_ handler: @escaping Handler) {
        lock.withLock {
            self.handler = handler
            sent = []
        }
    }

    static var requests: [URLRequest] { lock.withLock { sent } }

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlexShelfStub.self]
        return URLSession(configuration: configuration)
    }()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let handler = Self.lock.withLock {
            Self.sent.append(request)
            return Self.handler
        }
        let (status, body) = handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
